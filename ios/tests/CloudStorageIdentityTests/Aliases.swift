import Foundation

func testStorageAliases() throws {
    let home = "dropbox:" + String(repeating: "a", count: 64)
    let shared = "dropbox:" + String(repeating: "b", count: 64)
    let nested = "dropbox:" + String(repeating: "c", count: 64)
    let root = CloudStorageRoot(configurationIdentity: "owned-pin", namespace: home, components: ["Team", "Alice"], aliases: [
        .init(namespace: shared, components: [], relative: ["Shared"]),
        .init(namespace: nested, components: [], relative: ["Shared", "Nested"]),
        .init(namespace: shared, components: [], relative: ["SHARED"])
    ])
    let file = try root.scopes(relative: "Shared/Proof.txt")
    require(file.count == 2 && file.contains(.init(namespace: shared, components: ["Proof.txt"])) &&
            file.contains(.init(namespace: home, components: ["Team", "Alice", "Shared", "Proof.txt"])), "Mounted alias was dropped or unrelated nested scope included")
    let other = try root.scopes(relative: "Other/Proof.txt")
    require(other == [.init(namespace: home, components: ["Team", "Alice", "Other", "Proof.txt"])], "Independent sibling was overreserved")
    let within = try root.scopes(relative: "shared/Nested/Proof.txt")
    require(within.count == 3 && within.contains(.init(namespace: shared, components: ["Nested", "Proof.txt"])) &&
            within.contains(.init(namespace: nested, components: ["Proof.txt"])), "Nested mount did not preserve all physical scopes")
    print("PASS shared/nested mount aliases retain every physical scope while independent siblings stay separate")

    let ancestor = try root.scopes(relative: "")
    let unknown = try root.scopes(relative: nil)
    require(ancestor.count == 3 && ancestor.contains(.init(namespace: shared, components: [])) && ancestor.contains(.init(namespace: nested, components: [])), "Ancestor request omitted mounted subtrees")
    require(unknown.count == 3 && unknown.allSatisfy { $0.components.isEmpty }, "Unknown path dropped a storage namespace")
    let boundary = try root.scopes(relative: "Shared")
    require(boundary.count == 3 && boundary.contains(.init(namespace: nested, components: [])), "Exact mount root lost nested namespace")
    print("PASS ancestor, exact-mount and opaque legacy paths reserve all reachable mounted namespaces")

    let direct = CloudStorageRoot(configurationIdentity: "other-pin", namespace: shared, components: ["Sub"], aliases: [
        .init(namespace: home, components: ["Team", "Alice", "Shared", "Sub"], relative: [])
    ])
    let directFile = try direct.scopes(relative: "Proof.txt")
    let throughHome = try root.scopes(relative: "Shared/Sub/Proof.txt")
    require(directFile == throughHome, "Direct namespace and mounted alias did not converge")
    var reordered = root; reordered.aliases = Array(root.aliases!.reversed())
    let reorderedScopes = try reordered.scopes(relative: "Shared/Proof.txt")
    require(reorderedScopes == file, "Catalog ordering changed effective claims")
    let decoded = try JSONDecoder().decode(CloudStorageRoot.self, from: JSONEncoder().encode(root))
    require(decoded == root, "Alias proof did not persist")
    let legacy = try JSONDecoder().decode(CloudStorageRoot.self, from: Data(("{\"configurationIdentity\":\"pin\",\"namespace\":\"" + home + "\",\"components\":[]}").utf8))
    let legacyScopes = try legacy.scopes(relative: "x")
    require(legacy.aliases == nil && legacyScopes.count == 1, "Legacy root proof not compatible")
    print("PASS direct/mounted namespace aliases converge, ordering is stable and old/new proof formats reopen")

    let merged = CloudStorageRoot(configurationIdentity: "pin", namespace: shared, components: [], aliases: [
        .init(namespace: shared, components: ["Child"], relative: ["Child"]),
        .init(namespace: shared, components: [], relative: [])
    ])
    let mergedScopes = try merged.scopes(relative: "")
    require(mergedScopes == [.init(namespace: shared, components: [])], "Redundant subtree claims not coalesced")
    for invalid in [CloudStorageRoot.Alias(namespace: "gdrive:" + String(repeating: "a", count: 64), components: [], relative: []),
                    .init(namespace: home, components: [".."], relative: []),
                    .init(namespace: home, components: [], relative: ["bad/path"])] {
        var value = root; value.aliases = [invalid]
        rejects { _ = try value.scopes(relative: "x") }
    }
    var huge = root; huge.aliases = Array(repeating: root.aliases![0], count: 4097)
    rejects { _ = try huge.scopes(relative: nil) }
    huge.aliases = (0..<1024).map { .init(namespace: "dropbox:" + String(format: "%064x", $0 + 1), components: [], relative: []) }
    rejects { _ = try huge.scopes(relative: nil) }
    huge.aliases = Array(repeating: root.aliases![0], count: 4096)
    let coalesced = try huge.scopes(relative: nil)
    require(coalesced.count == 2, "Duplicate aliases exhausted effective claim budget")
    var deep = root; deep.aliases = [.init(namespace: shared, components: Array(repeating: "x", count: 100), relative: [])]
    rejects { _ = try deep.scopes(relative: "one-more") }
    for invalid in ["../x", "/x", "x//y", "x/"] { rejects { _ = try root.scopes(relative: invalid) } }
    print("PASS malformed/cross-provider/oversized alias proofs and path-depth overflow refuse; broad claims coalesce safely")
}
