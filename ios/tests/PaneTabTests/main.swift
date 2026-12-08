import Foundation

// Unit tests for CommanderPaneTabState (per-pane folder tabs) and CommanderRuntimeHooks.
func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: \(message)") }
}

// 1. Initial single-tab state cannot close last tab
var state = CommanderPaneTabState(initialPath: "/Users/test", initialTitle: "test")
require(state.tabs.count == 1, "initial count must be 1")
require(state.activeIndex == 0, "initial index must be 0")
require(!state.canCloseActiveTab, "must not allow closing last tab")
require(state.closeActiveTab() == nil, "closing last tab must return nil")
require(state.selectNextTab() == nil, "next tab with 1 tab must return nil")
require(state.selectPreviousTab() == nil, "prev tab with 1 tab must return nil")

// 2. Updating active tab tracks navigation
state.updateActiveTab(path: "/Users/test/Downloads", title: "Downloads")
require(state.activeTab.path == "/Users/test/Downloads", "active tab path should update")
require(state.activeTab.title == "Downloads", "active tab title should update")
state.updateActiveTab(path: "/", title: "")
require(state.activeTab.title == "/", "empty title should fall back to path")

// 3. Opening new tabs inserts after active and becomes active
let t2 = state.openNewTab(path: "/Users/test/Documents", title: "Documents")
require(t2 != nil && state.tabs.count == 2 && state.activeIndex == 1, "new tab should be active at index 1")
require(state.canCloseActiveTab, "closing should be allowed with 2 tabs")
let t3 = state.openNewTab()
require(t3 != nil && t3?.path == "/Users/test/Documents" && state.activeIndex == 2, "duplicate tab should inherit active path")

// 4. Selecting & cycling tabs wraps cleanly
require(state.selectTab(at: 0)?.path == "/", "select index 0")
require(state.selectTab(at: 99) == nil, "out-of-bounds select refused")
require(state.selectPreviousTab()?.path == "/Users/test/Documents" && state.activeIndex == 2, "previous wraps to last")
require(state.selectNextTab()?.path == "/" && state.activeIndex == 0, "next wraps to first")

// 5. Closing tabs adjusts activeIndex accurately
_ = state.selectTab(at: 2)
_ = state.closeTab(at: 0)
require(state.tabs.count == 2 && state.activeIndex == 1, "closing earlier tab shifts activeIndex left")
_ = state.closeActiveTab()
require(state.tabs.count == 1 && state.activeIndex == 0, "closing last-position active tab clamps activeIndex")
require(!state.canCloseActiveTab, "back to 1 tab")

// 6. Enforce maxTabs bound
for i in 1..<CommanderPaneTabState.maxTabs {
    require(state.openNewTab(path: "/tmp/\(i)", title: "T\(i)") != nil, "should open tab \(i)")
}
require(!state.canOpenNewTab, "at maxTabs limit")
require(state.openNewTab(path: "/tmp/overflow", title: "Overflow") == nil, "overflow tab refused")

// 7. Codable roundtrip of CommanderPaneTab
let encoded = try JSONEncoder().encode(state.tabs)
let decoded = try JSONDecoder().decode([CommanderPaneTab].self, from: encoded)
require(decoded == state.tabs, "tab Codable roundtrip must be lossless")

// 8. Persistence roundtrip, missing-directory pruning & corrupt-data fallback
let suiteName = "com.opencommander.tests.panetabs.\(UUID().uuidString)"
let suite = UserDefaults(suiteName: suiteName)!
defer { suite.removePersistentDomain(forName: suiteName) }

var persisted = CommanderPaneTabState(initialPath: "/valid/one", initialTitle: "One")
_ = persisted.openNewTab(path: "/gone/two", title: "Gone")
_ = persisted.openNewTab(path: "/valid/three", title: "Three")
persisted.save(to: suite, forPane: "1")

let restored = CommanderPaneTabState.load(
    from: suite,
    forPane: "1",
    fallbackPath: "/fallback",
    fallbackTitle: "Fallback",
    isValidDirectory: { $0.hasPrefix("/valid/") }
)
require(restored.tabs.count == 2, "stale tab should be pruned on restore")
require(restored.tabs.map(\.path) == ["/valid/one", "/valid/three"], "valid tabs preserved in order")
require(restored.activeIndex == 1 && restored.activeTab.path == "/valid/three", "active index remapped after pruning")

suite.set(Data("not-json".utf8), forKey: CommanderPaneTabState.storageKey(forPane: "2"))
let fallback = CommanderPaneTabState.load(from: suite, forPane: "2", fallbackPath: "/safe", fallbackTitle: "Safe")
require(fallback.tabs.count == 1 && fallback.activeTab.path == "/safe", "corrupt persisted tabs fall back safely")

// 9. CommanderRuntimeHooks stays false/nil outside MacUITests bundle
require(!CommanderRuntimeHooks.isMacUITestHost, "ordinary process is not MacUITestHost")
require(!CommanderRuntimeHooks.hasMacUITestArgument("--mac-parity-history-commit"), "ordinary process refuses UI test flag")
require(CommanderRuntimeHooks.resolveMacUITestRoot() == nil, "ordinary process returns nil UI test root")

print("PASS CommanderPaneTabState: single-tab guard, navigation sync, insert/select/cycle/close, maxTabs bound, persistence and pruning")
print("PASS CommanderRuntimeHooks: closed outside MacUITests bundle")
