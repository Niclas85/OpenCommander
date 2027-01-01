"""Run Pane's actual tree-cell branch with stalled listings and no UIKit or network."""
from pathlib import Path
import subprocess
import tempfile

pane = (Path(__file__).resolve().parents[1] / 'ios/OpenCommander/Pane.swift').read_text()


def extract(start, end):
    i = pane.index(start)
    return pane[i:pane.index(end, i)]


queue = extract('    private static let treeListingQueue:', '    // A stalled tree expansion')
factory = extract('    private static func makeFileListingQueue', '    private func cancelFileListings')
cell = extract('            let cell = tableView.dequeueReusableCell(withIdentifier: "TreeCell"', '        } else {')
assert 'readChildren(directoriesOnly: true)' in extract('    private func loadChildren(for node:', '    func tableView(')
source = """
import Foundation
struct Entry {
    func name() -> String { "Offline" }
    func isDirectoryLike() -> Bool { fatalError("Synchronous volume probe while rendering") }
}
struct Node { let entry = Entry(); let depth = 1; let expanded: Bool }
struct Index { let row: Int }
struct Theme { let primaryText = 1 }
struct Controller { let theme = Theme() }
enum Color { case clear }
enum UIFont { static func systemFont(ofSize: Int) -> Int { ofSize } }
class Cell {
    var textLabel: Cell? { self }
    var text: String?, font: Int?, textColor: Int?, backgroundColor: Color?
    var isAccessibilityElement = false
    var accessibilityIdentifier: String?, accessibilityLabel: String?
}
struct Table {
    func dequeueReusableCell(withIdentifier: String, for index: Index) -> Cell { Cell() }
}
enum Harness {
""" + queue + factory + """
    static func render(_ expanded: Bool) -> Cell {
        let tableView = Table(), flatTree = [Node(expanded: expanded)], indexPath = Index(row: 0)
        let title = "1", viewController: Controller? = Controller()
""" + cell + """
    }
    static func run() {
        precondition(Thread.isMainThread)
        let started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let local = makeFileListingQueue("local"), done = DispatchSemaphore(value: 0)
        for _ in 0..<2 {
            treeListingQueue.addOperation {
                started.signal()
                precondition(release.wait(timeout: .now()+5) == .success)
            }
        }
        for _ in 0..<2 { precondition(started.wait(timeout: .now()+2) == .success) }
        local.addOperation {
            _ = try! FileManager.default.contentsOfDirectory(atPath: FileManager.default.currentDirectoryPath)
            done.signal()
        }
        for i in 0..<1000 {
            let expanded = i % 2 == 0
            let c = render(expanded)
            precondition(c.text == (expanded ? "  ▼ Offline" : "  ▶ Offline"))
            precondition(c.accessibilityLabel == "Offline" && c.accessibilityIdentifier == "Tree-1-Offline")
        }
        precondition(done.wait(timeout: .now()+2) == .success)
        release.signal(); release.signal()
        treeListingQueue.waitUntilAllOperationsAreFinished()
        print("PASS two stalled tree workers, concurrent local read, 1000 renders without metadata probes")
    }
}
Harness.run()
"""
with tempfile.TemporaryDirectory() as tmp:
    script = Path(tmp) / 'main.swift'
    script.write_text(source)
    subprocess.run(['swift', str(script)], check=True, cwd=tmp, timeout=60)
