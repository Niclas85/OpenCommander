import Foundation

@main struct DuplicateSearchTests {
    @MainActor static func main() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        func make(_ name: String, _ value: String) throws -> DuplicateSearch.File {
            let url = root.appendingPathComponent(name)
            try Data(value.utf8).write(to: url)
            return try DuplicateSearch.local(url, reveal: {})!
        }
        var a = try make("a.txt", "abcd"), b = try make("umbenannt.png", "abcd")
        let c = try make("c", "wxyz"), empty = try make("empty", ""), zero = try make("null", "")
        let hard = root.appendingPathComponent("hard")
        try manager.linkItem(atPath: a.path, toPath: hard.path)
        a = try DuplicateSearch.local(URL(fileURLWithPath: a.path), reveal: {})!
        let alias = try DuplicateSearch.local(hard, reveal: {})!
        let link = root.appendingPathComponent("link")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: a.path)
        let skipped = try DuplicateSearch.local(link, reveal: {})
        precondition(skipped == nil)
        var reads = [String]()
        func remote(_ name: String, _ size: Int64?, _ local: DuplicateSearch.File?) -> DuplicateSearch.File {
            .init(key: .online("fixture", name), name: name, path: "Cloud:/" + name, size: size, digest: {
                reads.append(name)
                guard let local else { throw CocoaError(.fileReadNoPermission) }
                return try await DuplicateSearch.downloaded(URL(fileURLWithPath: local.path), size: size)
            }, reveal: {})
        }
        let cloud = remote("copy", 4, a)
        let listing = DuplicateSearch.Listing(files: [a,b,c,empty,zero,a,alias,cloud,cloud,
            remote("only", 5000, nil), remote("offline", 4, nil)])
        let all = try await DuplicateSearch.find(listing) { _,_ in }
        precondition(all.groups.map(\.count).sorted() == [2,3])
        precondition(all.warnings.count == 1 && reads == ["copy", "offline"])
        let single = try await DuplicateSearch.find(listing, reference: cloud) { _,_ in }
        precondition(single.groups.count == 1 && single.groups.first?.count == 3)
        precondition(reads == ["copy","offline","copy","offline"])
        let same = try await DuplicateSearch.find(.init(files: [a,alias,a]), reference: a) { _,_ in }
        precondition(same.groups.isEmpty)
        let unknown = try await DuplicateSearch.find(.init(files: [remote("unknown",nil,b),a])) { _,_ in }
        precondition(unknown.groups.first?.count == 2)
        try Data("abcd".utf8).write(to: URL(fileURLWithPath: c.path), options: .atomic)
        let changed = try await DuplicateSearch.find(.init(files: [a,c])) { _,_ in }
        precondition(changed.groups.isEmpty && changed.warnings.count == 1)
        let task = Task { try await DuplicateSearch.find(listing) { _,_ in } }
        task.cancel()
        do { _ = try await task.value; fatalError("Cancellation ignored") } catch is CancellationError {}
        print("PASS duplicate groups, selected file, overlaps, links, equal size, empty, cloud reads, failures, changes, cancellation")
    }
}
