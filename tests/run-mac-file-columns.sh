#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d -t oc-columns)
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk macosx --show-sdk-path)
# Exercise the actual Catalyst controls in isolation from accounts and transfers.
cat >"$work/main.swift" <<'SWIFT'
import UIKit
extension UserDefaults {
    static let commander = UserDefaults(suiteName: UUID().uuidString)!
}
enum L10n { static func get(_ key: String) -> String { key } }
SWIFT
sed -n '/^enum CommanderFileColumn:/,/^final class CommanderTreeTableView:/{ /^final class CommanderTreeTableView:/!p; }' "$root/ios/OpenCommander/Pane.swift" >> "$work/main.swift"
cat >>"$work/main.swift" <<'SWIFT'
@main struct Tests { @MainActor static func main() {
typealias Field = CommanderFileColumn
let defaults = UserDefaults.commander
for bad in [[], [1,0], [0,1,1], [0,99]] {
    defaults.set(bad, forKey: Field.preference)
    precondition(Field.load(from: defaults) == Field.standard)
}
defaults.removeObject(forKey: Field.preference)
precondition(Field.minimumListingWidth == 292)
var sorted = -1
let left = CommanderColumnHeader(prefix: "left") { sorted = $0 }
let right = CommanderColumnHeader(prefix: "right") { _ in }
var updates = 0
for header in [left, right] { header.refreshRows = { updates += 1 } }
let dialog = CommanderColumnSettings(style: .insetGrouped)
dialog.loadViewIfNeeded()
let table = dialog.tableView!

func row(_ n: Int) -> IndexPath { IndexPath(row: n, section: 0) }
func tap(_ n: Int) { dialog.tableView(table, didSelectRowAt: row(n)) }
func save() {
    let button = dialog.navigationItem.rightBarButtonItem!
    _ = dialog.perform(button.action!)
}
func up(_ i: Int) -> UIButton {
    let cell = dialog.tableView(table, cellForRowAt: row(i))
    return (cell.accessoryView as! UIStackView).arrangedSubviews[0] as! UIButton
}
precondition(dialog.tableView(table, cellForRowAt: row(0)).accessoryView == nil)
precondition(!up(1).isEnabled)
tap(0)
tap(1)
tap(4)
tap(5)
up(3).sendActions(for: .touchUpInside)
up(2).sendActions(for: .touchUpInside)
precondition(Field.visible == Field.standard)
save()
precondition(Field.load(from: defaults) == [.name, .date, .type, .path, .owner])
precondition(updates == 2 && right.arrangedSubviews.count == 5)
(left.arrangedSubviews[1] as! UIButton).sendActions(for: .touchUpInside)
precondition(sorted == 3)
tap(2)
tap(6)
save()
precondition(Field.minimumListingWidth == 672)
left.frame = CGRect(x: 0, y: 0, width: 672, height: 32)
left.layoutIfNeeded()
precondition(left.arrangedSubviews.first!.frame.width >= 99)
for i in 1...6 { tap(i) }
save()
precondition(Field.visible == [.name])
let reopened = CommanderColumnSettings(style: .insetGrouped)
reopened.loadViewIfNeeded()
reopened.tableView(reopened.tableView, didSelectRowAt: row(1))
_ = reopened.perform(reopened.navigationItem.leftBarButtonItem!.action!)
precondition(Field.visible == [.name] && Field.load(from: defaults) == [.name])
dialog.tableView(table, didSelectRowAt: IndexPath(row: 0, section: 1))
save()
precondition(defaults.object(forKey: Field.preference) == nil)
precondition(Field.visible == Field.standard && left.arrangedSubviews.count == 4 && right.arrangedSubviews.count == 4)
print("PASS: default layout, invalid settings, fixed name, visibility, order, persistence, both headers, sorting, widths and reset")
}}
SWIFT
xcrun swiftc -parse-as-library -sdk "$sdk" -target "$(uname -m)-apple-ios16.0-macabi" \
  -F "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/include" \
  "$work/main.swift" -o "$work/columns"
"$work/columns"
