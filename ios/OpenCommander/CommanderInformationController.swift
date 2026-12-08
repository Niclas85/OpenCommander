import UIKit

/// Read-only information must remain operable without a mouse. Do not install
/// this shortcut on the presenting file pane, where Escape clears selection.
final class CommanderInformationController: UIViewController {
    private enum KeyboardChoice { case calculate, dismiss }
    private var keyboardChoice: KeyboardChoice?
    private var keyboardControls: (calculate: UIBarButtonItem, dismiss: UIBarButtonItem, action: () -> Void)?
    var cancelContentUpdate: (() -> Void)?
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelContentUpdate?()
        cancelContentUpdate = nil
    }
    override var keyCommands: [UIKeyCommand]? {
        func key(_ input: String, modifiers: UIKeyModifierFlags = [], action: Selector) -> UIKeyCommand {
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        let escape = key(UIKeyCommand.inputEscape, action: #selector(closeInformation))
        guard keyboardControls != nil else { return [escape] }
        return [escape, key("\t", action: #selector(focusNextInformationAction)),
                key("\t", modifiers: .shift, action: #selector(focusPreviousInformationAction)),
                key("\r", action: #selector(activateInformationAction)),
                key(" ", action: #selector(activateInformationAction))]
    }

    func enableFolderSizeKeyboardActions(calculate: UIBarButtonItem, dismiss: UIBarButtonItem,
                                         action: @escaping () -> Void) {
        keyboardControls = (calculate, dismiss, action)
    }

    @objc private func focusNextInformationAction() { moveKeyboardFocus(first: .calculate) }
    @objc private func focusPreviousInformationAction() { moveKeyboardFocus(first: .dismiss) }

    private func moveKeyboardFocus(first: KeyboardChoice) {
        guard let controls = keyboardControls else { return }
        let next = keyboardChoice.map { $0 == .calculate ? KeyboardChoice.dismiss : .calculate } ?? first
        keyboardChoice = controls.calculate.isEnabled ? next : .dismiss
        for (choice, button) in [(KeyboardChoice.calculate, controls.calculate), (.dismiss, controls.dismiss)] {
            let focused = keyboardChoice == choice
            button.setTitleTextAttributes(focused ? [.underlineStyle: NSUnderlineStyle.single.rawValue] : nil, for: .normal)
            if focused { button.accessibilityTraits.insert(.selected) }
            else { button.accessibilityTraits.remove(.selected) }
        }
    }

    @objc private func activateInformationAction() {
        guard let controls = keyboardControls, let keyboardChoice else { return }
        switch keyboardChoice {
        case .calculate:
            if controls.calculate.isEnabled { controls.action() }
        case .dismiss:
            closeInformation()
        }
    }
    @objc private func closeInformation() { dismiss(animated: true) }
}
