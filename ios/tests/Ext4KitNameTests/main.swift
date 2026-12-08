import Darwin
import Foundation
import FSKit

let variants = ["Case.txt", "case.txt", "Grüsse\u{e9} 日本語.txt", "Grüssee\u{301} 日本語.txt"]
let root = Ext4Item.makeRoot(mountPath: "/ext4kit/")
let other = Ext4Item.makeRoot(mountPath: "/second/")
func item(_ name: String, inode: UInt32, parent: Ext4Item) -> Ext4Item {
    Ext4Item(inodeNumber: inode, itemType: .file, fileID: FSItem.Identifier(rawValue: UInt64(inode))!,
             name: name, parent: parent)
}
func check(_ result: Bool, _ expectation: String) {
    guard result else {
        FileHandle.standardError.write(Data(("FAIL " + expectation + "\n").utf8))
        exit(1)
    }
    print("PASS " + expectation)
}
let children = variants.enumerated().map { item($0.element, inode: UInt32(58 + $0.offset), parent: root) }
for name in variants {
    let bytes = Data(name.utf8)
    let fsName = FSFileName(data: bytes)
    check(fsName.data == bytes, "FSKit byte-preserving name")
    check(fsName.string.map { $0.utf8.elementsEqual(bytes) } == true, "FSKit string round-trip")
}
for child in children { root.cacheChild(child) }
for child in children {
    check(root.cachedChild(named: child.name) === child, "cache resolves inode \(child.inodeNumber)")
}
let composed = children[2]
let decomposed = children[3]
root.uncacheChild(named: composed.name, ifIdentical: decomposed)
check(root.cachedChild(named: composed.name) === composed, "stale reclaim leaves current exact entry")
root.uncacheChild(named: composed.name, ifIdentical: composed)
check(root.cachedChild(named: composed.name) == nil, "reclaim clears the exact entry")
check(root.cachedChild(named: decomposed.name) === decomposed, "reclaim keeps other normalization")
decomposed.move(to: other, newName: composed.name)
check(root.cachedChild(named: variants[3]) == nil, "move evicts old byte key")
check(other.cachedChild(named: variants[2]) === decomposed, "move creates new byte key")
check(other.cachedChild(named: variants[3]) == nil, "equivalent spelling is not an alias")
check(decomposed.absolutePath.utf8.elementsEqual(("/second/" + variants[2]).utf8), "move uses exact destination path")
