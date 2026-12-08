#if targetEnvironment(macCatalyst)
import UIKit

final class SettingsLanguagePickerController: UITableViewController {
    let choices = ViewController.languageChoices
    var selected: ((String) -> Void)?
    var closed: (() -> Void)?
    private var row: Int
    init(code: String) {
        row = ViewController.languageChoices.firstIndex { $0.1 == code } ?? 0
        super.init(style: .plain)
        title = L10n.get("language")
        preferredContentSize = CGSize(width: 300, height: 400)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "SettingsLanguageChoices"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: L10n.get("cancel"), style: .plain, target: self, action: #selector(close))
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated); becomeFirstResponder(); focusRow()
    }
    override var keyCommands: [UIKeyCommand]? {
        [(UIKeyCommand.inputEscape, #selector(close)), (UIKeyCommand.inputUpArrow, #selector(previousLanguage)),
         (UIKeyCommand.inputDownArrow, #selector(nextLanguage)), ("\r", #selector(choose)), (" ", #selector(choose))].map { input, action in
            let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
            command.wantsPriorityOverSystemBehavior = true; return command
        }
    }
    private func focusRow() { tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .middle) }
    @objc private func previousLanguage() { row = (row + choices.count - 1) % choices.count; focusRow() }
    @objc private func nextLanguage() { row = (row + 1) % choices.count; focusRow() }
    @objc private func choose() {
        let code = choices[row].1, callback = selected, completion = closed
        dismiss(animated: true) { callback?(code); completion?() }
    }
    @objc private func close() { let completion = closed; dismiss(animated: true) { completion?() } }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { choices.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = choices[indexPath.row].0
        cell.accessibilityIdentifier = "LanguageChoice-" + choices[indexPath.row].1
        cell.accessoryType = choices[indexPath.row].1 == (UserDefaults.commander.string(forKey: "language") ?? "") ? .checkmark : .none
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) { row = indexPath.row; choose() }
}
#endif
