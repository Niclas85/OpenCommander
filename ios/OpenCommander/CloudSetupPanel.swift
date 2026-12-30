#if targetEnvironment(macCatalyst)
import UIKit
import Security

/// New connections use their own private backend configuration. Existing accounts
/// and configurations are never overwritten by a cancelled or failed wizard.
final class CloudSetupPanel: UIViewController {
    static var addConnectionChoices: [(kind: String, name: String, title: String, customClient: Bool)] {
        let providers = [("drive", "Google Drive"), ("dropbox", "Dropbox"),
                         ("iclouddrive", "iCloud Drive"), ("onedrive", "OneDrive"), ("pcloud", "pCloud")]
        return providers.map { ($0.0, $0.1, $0.1 + " online", false) } +
            [("drive", "Google Drive", "Google Drive — " + L10n.get("cloud_oauth_expert"), true)]
    }

    static func addConnectionActions(_ choose: @escaping (String, String, Bool) -> Void,
                                     connectOneDrive: (() -> Void)?) -> [UIAction] {
        var actions = addConnectionChoices.map { entry -> UIAction in
            if entry.kind == "onedrive", let connectOneDrive {
                return UIAction(title: entry.title, image: UIImage(systemName: "cloud")) { _ in connectOneDrive() }
            }
            return UIAction(title: entry.title, image: UIImage(systemName: entry.customClient ? "key" : "cloud")) { _ in
                choose(entry.kind, entry.name, entry.customClient)
            }
        }
        if connectOneDrive != nil {
            actions.append(UIAction(title: "OneDrive (rclone)", image: UIImage(systemName: "cloud")) { _ in
                choose("onedrive", "OneDrive", false)
            })
        }
        return actions
    }

    private var profile: CloudConnection
    private let previousConnection: CloudConnection?
    private let configurationRoot: URL
    private let name = UITextField()
    private let help = UILabel(), status = UILabel(), fieldLabel = UILabel(), websiteHelp = UILabel()
    private let answer = UITextField(), choice = UIButton(type: .system)
    private let nextButton = UIButton(type: .system), sms = UIButton(type: .system), browserButton = UIButton(type: .system)
    private let copyBrowserLinkButton = UIButton(type: .system)
    private let alternateBrowserButton = UIButton(type: .system)
    private let activity = UIActivityIndicatorView(style: .medium)
    private let closeButton = UIButton(type: .system)
    private let clientID = UITextField(), clientSecret = UITextField()
    private let expert = UIButton(type: .system), clientHelp = UILabel()
    private let restart = UIButton(type: .system)
    private let existing = UIButton(type: .system)
    private let rememberICloudPassword = UISwitch()
    private let iCloudPasswordControls = UIStackView()
    private var iCloudAccount: String?
    private var hasSavedICloudPassword = false
    private enum ICloudPasswordChange {
        case save(account: String, password: String)
        case remove(account: String)
    }
    private var pendingICloudPasswordChange: ICloudPasswordChange?
    private var customClientRequested = false
    private var selectedClient: PublicCloudOAuth?
    private var question: CloudSetupQuestion?
    private var selectedValue = ""
    private var requestID: String?
    private var work: Task<Void, Never>?
    private var pending = false
    private var authorizationCompleted = false
    private var savedConnection: CloudConnection?
    private var browserURL: URL? {
        didSet {
            copyBrowserLinkButton.isHidden = browserURL == nil
            copyBrowserLinkButton.setTitle(L10n.get("cloud_share_copy_link"), for: .normal)
            alternateBrowserButton.isHidden = true
            alternateBrowserButton.menu = nil
        }
    }
    private var browserLaunchID: UUID?
    private var websiteLaunchID: UUID?
    private var smsSentAt: TimeInterval?
    private var smsTimer: Timer?
    private var providerRetryAt: TimeInterval?
    private var providerRetryTimer: Timer?
    private var startsGoogleInBrowser = false
    var completed: ((CloudConnection) throws -> CloudConnection)?
    var openSavedRequested: ((CloudConnection) -> Void)?
    var closeRequested: (() -> Void)?
    var existingConfigurationRequested: (() -> Void)?
    init(profile: CloudConnection, reconnecting: Bool = false) {
        previousConnection = reconnecting ? profile : nil
        let configurationRoot = (CommanderProfile.alternate?.directory ?? HostFileSystem.homeDirectory
            .appendingPathComponent("Library/Application Support/OpenCommander")).appendingPathComponent("CloudSetup")
        self.configurationRoot = configurationRoot
        var value = profile
        value.id = UUID().uuidString
        value.remote = "oc_" + value.id.replacingOccurrences(of: "-", with: "").lowercased()
        value.configPath = configurationRoot.appendingPathComponent(value.id).appendingPathComponent("rclone.conf").path
        if !reconnecting { value.root = "" }
        self.profile = value
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit {
        smsTimer?.invalidate()
        providerRetryTimer?.invalidate()
    }
    private static func setConfiguredTitle(_ button: UIButton, _ title: String) {
        if var config = button.configuration {
            config.title = title
            button.configuration = config
        } else {
            button.setTitle(title, for: .normal)
        }
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.32)
        view.accessibilityIdentifier = "CloudSetupPanel"

        let card = UIView()
        card.backgroundColor = .secondarySystemBackground
        card.layer.cornerRadius = 14
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor.separator.cgColor
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.25
        card.layer.shadowRadius = 22
        card.layer.shadowOffset = CGSize(width: 0, height: 10)
        card.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel(); title.text = profile.name; title.font = .boldSystemFont(ofSize: 17)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let providerSubtitle = UILabel()
        providerSubtitle.text = profile.providerDisplayName
        providerSubtitle.font = .systemFont(ofSize: 12, weight: .medium)
        providerSubtitle.textColor = .secondaryLabel
        let titleStack = UIStackView(arrangedSubviews: [title, providerSubtitle])
        titleStack.axis = .vertical
        titleStack.spacing = 2
        titleStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleRow = UIStackView()
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 10
        if let iconName = profile.providerIconName, let source = UIImage(named: iconName) {
            let iconView = UIImageView(image: source)
            iconView.contentMode = .scaleAspectFit
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.widthAnchor.constraint(equalToConstant: 28).isActive = true
            iconView.heightAnchor.constraint(equalToConstant: 28).isActive = true
            titleRow.addArrangedSubview(iconView)
        }
        titleRow.addArrangedSubview(titleStack)

        closeButton.setTitle(L10n.get("cancel"), for: .normal)
        closeButton.accessibilityIdentifier = "CloudSetupCancel"
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        closeButton.setContentHuggingPriority(.required, for: .horizontal)
        closeButton.addAction(UIAction { [weak self] _ in self?.cancelAndClose() }, for: .touchUpInside)
        let header = UIStackView(arrangedSubviews: [titleRow, closeButton])
        header.alignment = .center
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false

        let divider = UIView()
        divider.backgroundColor = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 1).isActive = true

        name.text = profile.name; name.borderStyle = .roundedRect; name.accessibilityIdentifier = "CloudSetupName"
        name.accessibilityLabel = L10n.get("remote_name")
        help.numberOfLines = 0; help.font = .systemFont(ofSize: 13)
        help.text = L10n.get(profile.kind == "iclouddrive" ? "cloud_setup_icloud_help" : "cloud_setup_oauth_help")
        status.numberOfLines = 0; status.font = .systemFont(ofSize: 12); status.accessibilityIdentifier = "CloudSetupStatus"
        fieldLabel.numberOfLines = 0; fieldLabel.font = .boldSystemFont(ofSize: 14)
        fieldLabel.accessibilityIdentifier = "CloudSetupFieldLabel"
        answer.borderStyle = .roundedRect; answer.autocorrectionType = .no; answer.autocapitalizationType = .none
        answer.accessibilityIdentifier = "CloudSetupAnswer"; answer.returnKeyType = .next
        answer.addAction(UIAction { [weak self] _ in self?.submit() }, for: .primaryActionTriggered)

        var choiceConfig = UIButton.Configuration.gray()
        choiceConfig.cornerStyle = .medium
        choiceConfig.image = UIImage(systemName: "chevron.up.chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        choiceConfig.imagePlacement = .trailing
        choiceConfig.imagePadding = 6
        choice.configuration = choiceConfig
        choice.accessibilityIdentifier = "CloudSetupChoice"; choice.showsMenuAsPrimaryAction = true

        var nextConfig = UIButton.Configuration.filled()
        nextConfig.cornerStyle = .medium
        nextConfig.title = L10n.get("cloud_setup_begin")
        nextButton.configuration = nextConfig
        nextButton.accessibilityIdentifier = "CloudSetupNext"
        nextButton.addAction(UIAction { [weak self] _ in self?.submit() }, for: .touchUpInside)

        var smsConfig = UIButton.Configuration.tinted()
        smsConfig.cornerStyle = .medium
        sms.configuration = smsConfig
        sms.accessibilityIdentifier = "CloudSetupSMS"
        sms.contentHorizontalAlignment = .leading
        sms.addAction(UIAction { [weak self] _ in self?.requestSMS() }, for: .touchUpInside)

        var browserConfig = UIButton.Configuration.tinted()
        browserConfig.cornerStyle = .medium
        browserConfig.image = UIImage(systemName: "safari")
        browserConfig.imagePadding = 6
        browserConfig.title = L10n.get(profile.kind == "iclouddrive" ? "cloud_setup_icloud_browser" : "cloud_setup_browser")
        browserButton.configuration = browserConfig
        browserButton.accessibilityIdentifier = "CloudSetupBrowser"
        browserButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.profile.kind == "iclouddrive" {
                if let url = self.profile.website { self.openSeparateWebsite(url) }
            } else if let url = self.browserURL {
                self.openAuthorizationBrowser(url)
            }
        }, for: .touchUpInside)
        copyBrowserLinkButton.isHidden = true
        copyBrowserLinkButton.contentHorizontalAlignment = .leading
        copyBrowserLinkButton.accessibilityIdentifier = "CloudSetupCopyBrowserLink"
        copyBrowserLinkButton.addAction(UIAction { [weak self] _ in
            guard let self, self.pending, let url = self.browserURL else { return }
            // The link belongs to this pending attempt. Keep it off Universal
            // Clipboard and limit how long its state remains available to paste.
            UIPasteboard.general.setItems([["public.utf8-plain-text": Data(url.absoluteString.utf8)]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
            let copied = L10n.get("transfer_copied_feedback")
            self.copyBrowserLinkButton.setTitle(copied, for: .normal)
            UIAccessibility.post(notification: .announcement, argument: copied)
        }, for: .touchUpInside)
        alternateBrowserButton.isHidden = true
        alternateBrowserButton.contentHorizontalAlignment = .leading
        alternateBrowserButton.accessibilityIdentifier = "CloudSetupAlternateBrowser"
        alternateBrowserButton.setTitle(L10n.get("open_with"), for: .normal)
        alternateBrowserButton.showsMenuAsPrimaryAction = true
        // Apple's website is a separate sign-in surface. Keep it below the
        // actual connection controls so it cannot look like the next setup step.
        websiteHelp.numberOfLines = 0; websiteHelp.font = .systemFont(ofSize: 12)
        websiteHelp.textColor = .secondaryLabel
        websiteHelp.text = L10n.get("cloud_setup_website_separate")
        websiteHelp.accessibilityIdentifier = "CloudSetupWebsiteHelp"
        let website = UIStackView(arrangedSubviews: [websiteHelp, browserButton])
        website.axis = .vertical; website.spacing = 6; website.alignment = .leading
        website.isHidden = profile.kind != "iclouddrive"
        let buttons = UIStackView(arrangedSubviews: profile.kind == "iclouddrive" ?
            [activity, nextButton] : [activity, nextButton, browserButton])
        buttons.spacing = 10
        buttons.alignment = .center
        existing.setTitle(L10n.get("cloud_setup_existing"), for: .normal)
        existing.accessibilityIdentifier = "CloudSetupExisting"
        existing.contentHorizontalAlignment = .leading
        existing.addAction(UIAction { [weak self] _ in self?.existingConfigurationRequested?() }, for: .touchUpInside)
        expert.setTitle(L10n.get("cloud_oauth_expert"), for: .normal); expert.isHidden = ["iclouddrive", "pcloud"].contains(profile.kind)
        expert.accessibilityIdentifier = "CloudSetupExpert"
        expert.contentHorizontalAlignment = .leading
        clientID.borderStyle = .roundedRect; clientID.placeholder = L10n.get("cloud_oauth_client_id")
        clientID.accessibilityLabel = clientID.placeholder; clientID.accessibilityIdentifier = "CloudSetupClientID"
        clientSecret.borderStyle = .roundedRect; clientSecret.placeholder = L10n.get("cloud_oauth_desktop_secret")
        clientSecret.accessibilityLabel = clientSecret.placeholder; clientSecret.accessibilityIdentifier = "CloudSetupClientSecret"
        clientSecret.isSecureTextEntry = true
        for field in [clientID, clientSecret] { field.autocorrectionType = .no; field.autocapitalizationType = .none; field.isHidden = true }
        clientHelp.numberOfLines = 0; clientHelp.font = .systemFont(ofSize: 12); clientHelp.isHidden = true
        clientHelp.text = L10n.get("cloud_oauth_expert_help")
        expert.addAction(UIAction { [weak self] _ in
            guard let self, !self.pending, self.question == nil, !self.authorizationCompleted else { return }
            self.setCustomClientRequested(!self.customClientRequested)
        }, for: .touchUpInside)
        restart.setTitle(L10n.get("cloud_setup_restart"), for: .normal)
        restart.accessibilityIdentifier = "CloudSetupRestart"
        restart.contentHorizontalAlignment = .leading
        restart.addAction(UIAction { [weak self] _ in
            guard let self, !self.pending, !self.waitingForProvider else { return }
            self.resetConnection(); self.displayQuestion(); self.setPending(false); self.status.text = nil
        }, for: .touchUpInside)
        let rememberPasswordText = UILabel()
        rememberPasswordText.text = L10n.get("remote_password_keychain")
        rememberPasswordText.numberOfLines = 0
        rememberPasswordText.isAccessibilityElement = false
        rememberICloudPassword.accessibilityLabel = rememberPasswordText.text
        rememberICloudPassword.accessibilityIdentifier = "CloudSetupRememberICloudPassword"
        iCloudPasswordControls.alignment = .center
        iCloudPasswordControls.spacing = 10
        iCloudPasswordControls.addArrangedSubview(rememberPasswordText)
        iCloudPasswordControls.addArrangedSubview(rememberICloudPassword)
        let content = UIStackView(arrangedSubviews: [name, help, expert, clientID, clientSecret, clientHelp, status, fieldLabel,
                                                    answer, choice, iCloudPasswordControls, buttons, sms, alternateBrowserButton, copyBrowserLinkButton,
                                                    restart, existing, website])
        content.axis = .vertical; content.spacing = 12; content.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        card.addSubview(header); card.addSubview(divider); card.addSubview(scroll); scroll.addSubview(content)
        let preferredWidth = card.widthAnchor.constraint(equalToConstant: 540)
        preferredWidth.priority = .defaultHigh
        let preferredHeight = card.heightAnchor.constraint(equalToConstant: 520)
        preferredHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            card.leadingAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            card.trailingAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            card.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            card.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -24),
            preferredWidth, preferredHeight,
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            divider.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20), scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 14), scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)])
        displayQuestion()
    }
    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelAndClose))
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }
    override var canBecomeFirstResponder: Bool { true }
    @objc private func cancelAndClose() { closeRequested?() }

    func beginGoogleBrowserSignIn() {
        guard profile.kind == "drive", !startsGoogleInBrowser else { return }
        startsGoogleInBrowser = true
        submit()
    }

    func prepareCustomGoogleSignIn() {
        guard profile.kind == "drive", !pending else { return }
        loadViewIfNeeded()
        setCustomClientRequested(true)
        clientID.becomeFirstResponder()
    }

    func cancel() {
        work?.cancel()
        browserLaunchID = nil
        websiteLaunchID = nil
        if let requestID { self.requestID = nil; DesktopBridge.shared?.cancelCloudOperation(requestID) }
        answer.text = nil; clientID.text = nil; clientSecret.text = nil
        iCloudAccount = nil; pendingICloudPasswordChange = nil
        selectedClient = nil; browserURL = nil; smsTimer?.invalidate(); smsTimer = nil
        providerRetryTimer?.invalidate(); providerRetryTimer = nil; providerRetryAt = nil
        if savedConnection == nil {
            let attempt = profile, root = configurationRoot, activeWork = work
            Task {
                await activeWork?.value
                CloudSetupConfiguration.discard(attempt, in: root)
            }
        }
    }
    private func setCustomClientRequested(_ requested: Bool) {
        customClientRequested = requested
        clientID.isHidden = !requested
        clientSecret.isHidden = !requested || profile.kind != "drive"
        clientHelp.isHidden = !requested
        if !requested {
            clientID.text = nil; clientSecret.text = nil; selectedClient = nil
        }
    }
    private func resetConnection() {
        authorizationCompleted = false
        iCloudAccount = nil; pendingICloudPasswordChange = nil
        browserLaunchID = nil
        question = nil; browserURL = nil; selectedClient = nil; selectedValue = ""
        answer.text = nil; smsSentAt = nil; smsTimer?.invalidate(); smsTimer = nil
        CloudSetupConfiguration.discard(profile, in: configurationRoot)
        profile.id = UUID().uuidString
        profile.remote = "oc_" + profile.id.replacingOccurrences(of: "-", with: "").lowercased()
        profile.configPath = configurationRoot.appendingPathComponent(profile.id).appendingPathComponent("rclone.conf").path
    }
    private func displayQuestion() {
        let option = question?.Option
        let driveSelection = question?.oneDriveSelection(kind: profile.kind, personalTitle: L10n.get("cloud_setup_onedrive_personal"))
        let selectsICloudPhone = question?.isICloudPhoneSelection(kind: profile.kind) == true
        restart.isHidden = !authorizationCompleted && question == nil && browserURL == nil
        fieldLabel.isHidden = option == nil; answer.isHidden = option == nil || !(option?.Examples ?? []).isEmpty
        choice.isHidden = (option?.Examples ?? []).isEmpty
        let isICloud = profile.kind == "iclouddrive"
        let contentType: UITextContentType?
        let keyboardType: UIKeyboardType
        switch (isICloud, option?.Name) {
        case (true, "apple_id"):
            contentType = .username
            keyboardType = .emailAddress
        case (true, "password"):
            contentType = .password
            keyboardType = .default
        case (true, "config_2fa"), (true, "config_2fa_sms"):
            contentType = .oneTimeCode
            keyboardType = .numberPad
        default:
            contentType = nil
            keyboardType = .default
        }
        answer.textContentType = contentType
        answer.keyboardType = keyboardType
        answer.isSecureTextEntry = question?.isSensitiveAnswer == true
        answer.text = nil // Never reuse a password, device code or another question's answer.
        iCloudPasswordControls.isHidden = !(isICloud && option?.Name == "password")
        if !iCloudPasswordControls.isHidden, let account = iCloudAccount {
            let saved = try? ICloudSetupKeychain.password(account: account)
            hasSavedICloudPassword = saved != nil
            rememberICloudPassword.isOn = hasSavedICloudPassword
            answer.text = saved
        }
        if let option {
            let key: String
            switch option.Name {
            case "apple_id": key = "cloud_setup_apple_id"
            case "password": key = "cloud_setup_password"
            case "config_2fa", "config_2fa_sms": key = "cloud_setup_code"
            case "config_2fa_phone": key = "cloud_setup_phone"
            case "config_driveid": key = "cloud_setup_drive"
            default: key = "cloud_setup_option"
            }
            fieldLabel.text = L10n.get(key)
            answer.accessibilityLabel = fieldLabel.text
            let choices: [CloudSetupQuestion.Field.Choice] = profile.kind == "drive" && option.Name == "config_shared_client_id" ? [
                .init(Value: "true", Help: L10n.get("cloud_google_shared_choice")),
                .init(Value: "false", Help: L10n.get("cloud_google_custom_choice"))
            ] : driveSelection?.choices ?? option.Examples ?? []
            selectedValue = driveSelection.map { $0.suggestedValue ?? "" } ??
                question?.initialChoiceValue(kind: profile.kind, choices: choices) ?? ""
            let selected = choices.first { $0.Value == selectedValue && !selectedValue.isEmpty }
            if !choices.isEmpty { answer.isHidden = true; choice.isHidden = false }
            Self.setConfiguredTitle(choice, selected.map { $0.Help?.isEmpty == false ? $0.Help! : $0.Value } ??
                L10n.get(selectsICloudPhone ? "cloud_setup_phone" : "cloud_setup_drive"))
            choice.menu = UIMenu(children: choices.map { example in
                UIAction(title: example.Help?.isEmpty == false ? example.Help! : example.Value) { [weak self] _ in
                    self?.selectedValue = example.Value
                    if let choice = self?.choice { Self.setConfiguredTitle(choice, example.Help ?? example.Value) }
                }
            })
        }
        Self.setConfiguredTitle(nextButton, L10n.get(authorizationCompleted ? "cloud_test_save" : option == nil ? "cloud_setup_begin" : "cloud_setup_continue"))
        if profile.kind == "drive" && option?.Name == "config_shared_client_id" {
            help.text = L10n.get("cloud_google_signin_choice")
        } else if driveSelection != nil {
            help.text = L10n.get("cloud_setup_onedrive_select_help")
        } else if supportsSMS {
            help.text = nil
        } else { help.text = L10n.get(profile.kind == "iclouddrive" ? "cloud_setup_icloud_help" : "cloud_setup_oauth_help") }
        browserButton.isHidden = profile.kind != "iclouddrive" && browserURL == nil
        updateSMS()
    }
    private var supportsSMS: Bool {
        question?.supportsICloudSMS(kind: profile.kind) == true
    }
    private var smsRetrySeconds: Int {
        guard let smsSentAt else { return 0 }
        return max(0, Int(ceil(30 - (ProcessInfo.processInfo.systemUptime - smsSentAt))))
    }
    private func updateSMS() {
        sms.isHidden = !supportsSMS
        let label = L10n.get(question?.Option?.Name == "config_2fa_sms" ? "cloud_setup_sms_again" : "cloud_setup_sms")
        let remaining = smsRetrySeconds
        Self.setConfiguredTitle(sms, remaining == 0 ? label : "\(label) (\(remaining) s)")
        sms.isEnabled = supportsSMS && !pending && !waitingForProvider && remaining == 0
    }
    private func requestSMS() {
        guard supportsSMS, !pending, sms.isEnabled else { return }
        answer.text = nil
        startSMSCooldown()
        start(state: "2fa_do", answer: "sms", password: false)
    }
    private func startSMSCooldown() {
        smsSentAt = ProcessInfo.processInfo.systemUptime
        smsTimer?.invalidate()
        smsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }; self.updateSMS()
            if self.smsRetrySeconds == 0 { timer.invalidate() }
        }
    }
    private func submit() {
        guard !pending, !waitingForProvider else { return }
        if let savedConnection {
            openSavedRequested?(savedConnection)
            return
        }
        let selectedName = name.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !selectedName.isEmpty else { status.text = L10n.get("cloud_invalid"); return }
        profile.name = selectedName
        var value = choice.isHidden ? answer.text ?? "" : selectedValue
        if profile.kind == "drive", question?.Option?.Name == "config_shared_client_id", value == "false" {
            resetConnection(); setCustomClientRequested(true); setPending(false)
            displayQuestion(); status.text = L10n.get("cloud_oauth_client_invalid"); clientID.becomeFirstResponder()
            return
        }
        if let option = question?.Option {
            if let question, question.isICloudPhoneSelection(kind: profile.kind),
               !question.acceptsICloudPhoneSelection(value) {
                status.text = L10n.get("cloud_setup_phone"); return
            }
            if profile.kind == "onedrive", option.Name == "config_driveid" {
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard OneDriveStorageResolver.validID(value) else {
                    status.text = L10n.get("cloud_setup_onedrive_select_help"); return
                }
            }
            if profile.kind == "iclouddrive", option.Name == "apple_id" || option.Name.hasPrefix("config_2fa") {
                value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if ["config_2fa", "config_2fa_sms"].contains(option.Name) && value.lowercased() == "sms" {
                status.text = L10n.get("cloud_setup_use_sms_button"); return
            }
            if value.isEmpty && (option.Required == true || ["apple_id", "password", "config_2fa", "config_2fa_sms"].contains(option.Name)) {
                status.text = L10n.get("cloud_setup_field_required"); return
            }
            if profile.kind == "iclouddrive", option.Name == "apple_id" {
                iCloudAccount = value
            } else if profile.kind == "iclouddrive", option.Name == "password", let account = iCloudAccount {
                if rememberICloudPassword.isOn {
                    pendingICloudPasswordChange = .save(account: account, password: value)
                } else {
                    pendingICloudPasswordChange = hasSavedICloudPassword ? .remove(account: account) : nil
                }
            }
        }
        start(state: question?.State, answer: question == nil ? nil : value,
              password: question?.obscuresPassword(kind: profile.kind) == true)
        answer.text = nil
    }
    private var waitingForProvider: Bool {
        providerRetryAt.map { ProcessInfo.processInfo.systemUptime < $0 } ?? false
    }
    private func updateProviderRetryTimer() {
        providerRetryTimer?.invalidate()
        providerRetryTimer = nil
        guard let providerRetryAt else { return }
        let remaining = providerRetryAt - ProcessInfo.processInfo.systemUptime
        if remaining <= 0 {
            self.providerRetryAt = nil
            setPending(pending)
        } else {
            providerRetryTimer = Timer.scheduledTimer(withTimeInterval: min(remaining, 3600), repeats: false) { [weak self] _ in
                self?.updateProviderRetryTimer()
            }
        }
    }
    private func setPending(_ value: Bool) {
        pending = value; name.isEnabled = !value && savedConnection == nil; answer.isEnabled = !value; choice.isEnabled = !value
        if startsGoogleInBrowser {
            name.isHidden = value
            help.isHidden = value
            nextButton.isHidden = value
            existing.isHidden = value
            expert.isHidden = value || authorizationCompleted
            if value { restart.isHidden = true }
        }
        let canSubmit = !value && !waitingForProvider
        nextButton.isEnabled = canSubmit
        rememberICloudPassword.isEnabled = canSubmit
        let canChooseClient = !value && question == nil && !authorizationCompleted
        expert.isEnabled = canChooseClient; clientID.isEnabled = canChooseClient; clientSecret.isEnabled = canChooseClient
        restart.isEnabled = canSubmit
        value ? activity.startAnimating() : activity.stopAnimating(); updateSMS()
    }
    private func step(state: String?, answer: String?, password: Bool) async throws -> CloudSetupQuestion {
        guard let bridge = DesktopBridge.shared else { throw CloudConnection.failure("cloud_backend_unavailable") }
        let id = UUID().uuidString; requestID = id
        defer {
            if requestID == id {
                requestID = nil; browserURL = nil
                browserButton.isHidden = profile.kind != "iclouddrive"
            }
        }
        let connection = try JSONEncoder().encode(profile)
        let oauthClient = state == nil ? try selectedClient?.encoded() : nil
        let data: Data = try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                bridge.cloudSetup(id, connection: connection, state: state, answer: answer, password: password,
                    oauthClient: oauthClient, browser: { [weak self] url in
                    guard let self, self.requestID == id, self.pending else { return }
                    self.browserURL = url; self.browserButton.isHidden = false
                    self.openAuthorizationBrowser(url)
                }, completion: { data, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: data ?? Data()) }
                })
            }
        }, onCancel: { bridge.cancelCloudOperation(id) })
        try Task.checkCancellation()
        return try CloudSetupQuestion.decode(data, kind: profile.kind)
    }
    private func openAuthorizationBrowser(_ url: URL, application: URL? = nil) {
        guard pending, let attempt = requestID, browserURL == url else { return }
        guard let bridge = DesktopBridge.shared else {
            status.text = L10n.get("cloud_setup_browser_failed")
            status.textColor = .systemRed
            return
        }
        let launch = UUID()
        browserLaunchID = launch
        if alternateBrowserButton.menu == nil {
            let choices = bridge.alternateWebApplications(for: url).map { candidate in
                UIAction(title: candidate.deletingPathExtension().lastPathComponent) { [weak self] _ in
                    guard let self, self.requestID == attempt else { return }
                    self.openAuthorizationBrowser(url, application: candidate)
                }
            }
            alternateBrowserButton.menu = UIMenu(children: choices)
            alternateBrowserButton.isHidden = choices.isEmpty
        }
        bridge.openFile(url, application: application) { [weak self] opened, _ in
            guard let self, self.browserLaunchID == launch, self.viewIfLoaded?.window != nil,
                  self.requestID == attempt, self.browserURL == url else { return }
            self.browserLaunchID = nil
            self.status.text = L10n.get(opened ? "cloud_setup_browser_wait" : "cloud_setup_browser_failed")
            if opened && self.profile.kind == "drive" {
                let client = self.selectedClient == nil ? "rclone" : "Google Drive"
                self.status.text = [client, L10n.get("cloud_setup_browser_wait"), L10n.get("cloud_google_unverified")].joined(separator: "\n")
            }
            self.status.textColor = opened ? .secondaryLabel : .systemRed
        }
    }
    private func openSeparateWebsite(_ url: URL) {
        let launch = UUID()
        websiteLaunchID = launch
        guard let bridge = DesktopBridge.shared else {
            updateWebsiteHelp(opened: false)
            return
        }
        bridge.openFile(url, application: nil) { [weak self] opened, _ in
            guard let self, self.websiteLaunchID == launch, self.viewIfLoaded?.window != nil else { return }
            self.updateWebsiteHelp(opened: opened)
        }
    }
    private func updateWebsiteHelp(opened: Bool) {
        websiteLaunchID = nil
        websiteHelp.text = L10n.get(opened ? "cloud_setup_website_separate" : "cloud_setup_browser_failed")
        websiteHelp.textColor = opened ? .secondaryLabel : .systemRed
        if !opened { UIAccessibility.post(notification: .announcement, argument: websiteHelp.text) }
    }
    private func start(state: String?, answer: String?, password: Bool) {
        guard !pending, !waitingForProvider else { return }
        browserLaunchID = nil
        setPending(true); status.textColor = .secondaryLabel; status.text = L10n.get("cloud_connecting")
        work = Task { [weak self] in
            guard let self else { return }
            defer { self.work = nil; self.setPending(false) }
            do {
                if self.authorizationCompleted {
                    try await self.verifyAndSave()
                    return
                }
                if state == nil {
                    self.selectedClient = try PublicCloudOAuth.setupClient(kind: self.profile.kind,
                        useCustomClient: self.customClientRequested, clientID: self.clientID.text ?? "",
                        clientSecret: self.clientSecret.text ?? "", reconnecting: self.previousConnection)
                }
                var nextQuestion = try await self.step(state: state, answer: answer, password: password)
                var steps = 0
                var canChooseSharedClient = self.startsGoogleInBrowser && !self.customClientRequested
                while let automatic = self.automaticAnswer(nextQuestion, canChooseSharedClient: canChooseSharedClient) {
                    if nextQuestion.Option?.Name == "config_shared_client_id" { canChooseSharedClient = false }
                    steps += 1; guard steps <= 128 else { throw CloudConnection.failure("cloud_login_incomplete") }
                    nextQuestion = try await self.step(state: nextQuestion.State, answer: automatic, password: false)
                }
                try Task.checkCancellation()
                if nextQuestion.complete {
                    self.authorizationCompleted = true
                    self.question = nil; self.browserURL = nil
                    try await self.verifyAndSave(retryGoogleQuota: self.startsGoogleInBrowser)
                } else {
                    if nextQuestion.startsICloudSMSCooldown(kind: self.profile.kind, replacing: self.question) {
                        self.startSMSCooldown()
                    }
                    self.question = nextQuestion
                    self.displayQuestion()
                    let retry = nextQuestion.hasRetryQuestion(kind: self.profile.kind)
                    self.status.text = L10n.get(retry ? "cloud_setup_answer_rejected" : "cloud_setup_answer")
                    self.status.textColor = retry ? .systemRed : .secondaryLabel
                    if retry { UIAccessibility.post(notification: .announcement, argument: self.status.text) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let cancelled = error is CancellationError
                let failure = error as NSError
                let message = cancelled ? L10n.get("history_error_cancelled") :
                    failure.domain == "OpenCommander.Cloud" ? L10n.get(failure.localizedDescription) : L10n.get("cloud_login_incomplete")
                // Retry is another NEW private connection. Partial setup never
                // gets reused as an existing account or overwritten.
                // A listing/quota failure after OAuth is not a failed login.
                // Keep the private authorized profile for a read-only retry.
                let requiresNewLogin = CloudSetupQuestion.requiresNewLogin(kind: self.profile.kind, error: failure)
                if !self.authorizationCompleted || requiresNewLogin { self.resetConnection() }
                if !cancelled, CloudProviderErrors.hasProviderCooldown(failure),
                   let delay = CloudProviderErrors.cooldown(failure, minimum: 0), delay > 0 {
                    self.providerRetryAt = ProcessInfo.processInfo.systemUptime + delay
                    self.updateProviderRetryTimer()
                }
                self.displayQuestion()
                self.status.text = message
                self.status.textColor = cancelled ? .secondaryLabel : .systemRed
                if !cancelled, self.view.window != nil {
                    UIAccessibility.post(notification: .announcement, argument: message)
                }
                if !self.startsGoogleInBrowser, !cancelled, self.view.window != nil, self.presentedViewController == nil {
                    let title = self.authorizationCompleted ? "cloud_test_save" : "cloud_login_failed_title"
                    let alert = UIAlertController(title: L10n.get(title), message: message, preferredStyle: .alert)
                    alert.view.accessibilityIdentifier = "CloudSetupFailureAlert"
                    alert.addAction(UIAlertAction(title: L10n.get("ok"), style: .default))
                    self.present(alert, animated: true)
                }
            }
        }
    }
    private func verifyAndSave(retryGoogleQuota: Bool = false) async throws {
        let client = CloudFileClient.browserClient(profile)
        try await CloudSetupQuestion.verifyFirstListing(retryGoogleQuota: retryGoogleQuota, read: {
            _ = try await client.children(of: nil)
        }, waitForQuota: { seconds in
            status.text = L10n.get("cloud_google_quota_auto_retry")
            if view.window != nil { UIAccessibility.post(notification: .announcement, argument: status.text) }
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            status.text = L10n.get("cloud_connecting")
        })
        try Task.checkCancellation()
        guard let completed else { throw CloudConnection.failure("cloud_invalid") }
        let saved = try completed(profile)
        savedConnection = saved
        var keychainFailed = false
        defer { pendingICloudPasswordChange = nil }
        do {
            switch pendingICloudPasswordChange {
            case let .save(account, password): try ICloudSetupKeychain.write(password, account: account)
            case let .remove(account): try ICloudSetupKeychain.write(nil, account: account)
            case nil: break
            }
        } catch { keychainFailed = true }
        if startsGoogleInBrowser {
            closeRequested?()
            return
        }
        name.text = saved.name
        displayQuestion()
        setCustomClientRequested(false)
        expert.isHidden = true
        existing.isHidden = true
        restart.isHidden = true
        closeButton.setTitle(L10n.get("settings_done"), for: .normal)
        Self.setConfiguredTitle(nextButton, L10n.get("location_open_sync_provider", saved.name))
        help.text = nil
        status.text = keychainFailed
            ? L10n.get("cloud_connected") + "\n" + L10n.get("remote_keychain_failed")
            : L10n.get("cloud_connected")
        becomeFirstResponder()
    }
    private func automaticAnswer(_ question: CloudSetupQuestion, canChooseSharedClient: Bool) -> String? {
        if selectedClient?.pkce == true && question.Option?.Name == "config_refresh_token" { return "false" }
        return question.automaticAnswer(kind: profile.kind, preferGoogleBrowser: canChooseSharedClient)
    }
}

private enum ICloudSetupKeychain {
    private static func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: CommanderProfile.alternate.map { $0.namespace + ".ICloudSetup" } ?? "OpenCommander.ICloudSetup",
         kSecAttrAccount as String: account.lowercased(),
         kSecUseDataProtectionKeychain as String: true]
    }

    static func password(account: String) throws -> String? {
        var request = query(account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw CloudConnection.failure("remote_keychain_failed")
        }
        return password
    }

    static func write(_ password: String?, account: String) throws {
        let request = query(account: account)
        guard let password else {
            let status = SecItemDelete(request as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw CloudConnection.failure("remote_keychain_failed")
            }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(request.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CloudConnection.failure("remote_keychain_failed") }
    }
}
#endif
