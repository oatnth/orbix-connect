import Cocoa

/// Profiles tab: the list on the left, the selected profile on the right.
///
/// The form asks for as little as the official clients do: a name, which VPN
/// system it is, the address, a username and a password. A group / realm field
/// appears for the systems that have one. Everything else sits under Advanced,
/// closed by default, with "automatic" or "none" as the answer for most people.
final class ProfilesPane: PaneView, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {

    private static let pad: CGFloat = 20
    private static let listWidth: CGFloat = 200
    private static let formX: CGFloat = 240
    private static let formWidth: CGFloat = SettingsWindowController.width - 240 - 20
    private static let rowHeight: CGFloat = 36
    private static let labelWidth: CGFloat = 100
    private static let fieldX: CGFloat = 118

    // MARK: state

    private var profiles: [Profile] = []
    /// The profile the form shows. nil = nothing saved yet (first run).
    private var editingID: UUID?
    private var hasSavedPassword = false
    private var changingPassword = false
    /// The eye button: show what is being typed instead of dots.
    private var revealPassword = false
    private var pin = ""
    /// Remove was pressed; the pin goes on Save.
    private var removePin = false
    /// Device-check script as stored: automatic, "" (off) or a path.
    private var deviceCheck = Profile.automaticDeviceCheck
    private var clientCert = ""
    /// Typed when a certificate file was chosen; stored in the Keychain on Save.
    private var pendingCertPassphrase: String?
    private var gatewayDirect = false
    private var advancedOpen = false
    private var suppressSelection = false
    private var dirty = false { didSet { updateFooter() } }

    // MARK: views

    private let scroll = NSScrollView()
    private let table = NSTableView()
    private var addButton: NSButton!
    private var removeButton: NSButton!
    /// Same rounded group as the form, so both halves read as one design.
    private let listBox = GroupBox(width: ProfilesPane.listWidth)
    private let listLine = NSBox()

    private let connection = GroupBox(width: ProfilesPane.formWidth)
    private let nameField = NSTextField()
    private var typeRow: NSView!
    private let typePopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 100, height: 25), pullsDown: false)
    private var infoButton: NSButton!
    private var typePopover: NSPopover?
    private let portalField = NSTextField()
    private var groupRow: NSView!
    private var groupLabel: NSTextField!
    private let groupField = NSTextField()
    private let userField = NSTextField()
    private let passwordField = NSSecureTextField()
    /// Plain twin of passwordField, shown while the eye is on. The two swap
    /// places and hand their text over, so nothing is typed twice.
    private let passwordPlain = NSTextField()
    private var revealButton: NSButton!
    private let passwordSaved = UI.label("••••••••   Saved in Keychain", color: .secondaryLabelColor)
    private var passwordButton: NSButton!
    private var passwordRow: NSView!
    private let codeHint = NSTextField(wrappingLabelWithString:
        "If your VPN asks for a verification code, Orbix Connect asks you for it when you connect. Nothing to set up.")

    private let disclosure = NSButton()
    private var advancedTitle: NSButton!
    private let advancedNote = UI.label("— only if IT told you to change something here", size: 12,
                                        color: .tertiaryLabelColor)
    private let advanced = GroupBox(width: ProfilesPane.formWidth)
    private var checkRow: NSView!
    private let checkPopup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 160, height: 25), pullsDown: false)
    private let checkNone = UI.label("", size: 12, color: .secondaryLabelColor)
    private var certFileRow: NSView!
    private let certFileValue = UI.label("", size: 12, color: .secondaryLabelColor)
    private var certChooseButton: NSButton!
    private var certRemoveButton: NSButton!
    private var gatewayRow: NSView!
    private var gatewayBox: NSButton!
    private var serverRow: NSView!
    private let certPill = Pill("Pinned", tint: .systemGreen)
    private let certValue = UI.label("", size: 11, color: .secondaryLabelColor)
    private var certRemove: NSButton!
    private let certNone = UI.label("Verified automatically", size: 12, color: .secondaryLabelColor)

    private let status = UI.label("", size: 11, color: .secondaryLabelColor)
    private var makeActiveButton: NSButton!
    private var revertButton: NSButton!
    private var saveButton: NSButton!

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: build

    private func build() {
        // ----- list -----
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("profile"))
        column.width = Self.listWidth - 4
        table.addTableColumn(column)
        table.headerView = nil
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 40
        // .plain + our own rounded row view: the column is exactly as wide as the
        // list. (.inset pads the rows on top of the column width, which pushed
        // the ACTIVE badge past the edge.)
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.allowsEmptySelection = false   // clicking blank space keeps the profile shown
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(makeClickedRowActive)
        let menu = NSMenu()
        menu.addItem(withTitle: "Make Active", action: #selector(makeClickedRowActive),
                     keyEquivalent: "").target = self
        table.menu = menu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        listBox.body.addSubview(scroll)

        listLine.boxType = .separator
        listBox.body.addSubview(listLine)
        addButton = iconButton("plus", #selector(addProfile), "Add a profile")
        removeButton = iconButton("minus", #selector(removeProfile), "Delete the selected profile")
        addSubview(listBox)

        // ----- connection -----
        textRow("Name", nameField, placeholder: "Work VPN")

        typeRow = connection.addRow(height: Self.rowHeight)
        UI.titled(typeRow, title: "VPN type", subtitle: nil, x: 12, width: Self.labelWidth)
        for type in VPNType.menuOrder { addTypeItem(type) }
        if !VPNType.legacy.isEmpty {
            typePopup.menu?.addItem(.separator())
            let header = NSMenuItem(title: "Older systems", action: nil, keyEquivalent: "")
            header.isEnabled = false
            typePopup.menu?.addItem(header)
            for type in VPNType.legacy { addTypeItem(type) }
        }
        typePopup.autoenablesItems = false     // keeps the "Older systems" heading grey
        typePopup.target = self
        typePopup.action = #selector(typeChanged)
        typePopup.font = .systemFont(ofSize: 13)
        infoButton = NSButton(image: NSImage(systemSymbolName: "info.circle",
                                             accessibilityDescription: "Which VPN type do I have?")
                                ?? NSImage(), target: self, action: #selector(showTypeInfo))
        infoButton.isBordered = false
        infoButton.imagePosition = .imageOnly
        infoButton.contentTintColor = .secondaryLabelColor
        infoButton.toolTip = "Which VPN type do I have?"
        infoButton.frame.size = NSSize(width: 24, height: 22)
        let infoX = connection.rowWidth - 12 - infoButton.frame.width
        UI.center(infoButton, in: typeRow, x: infoX)
        infoButton.autoresizingMask = [.minXMargin]
        UI.center(typePopup, in: typeRow, x: Self.fieldX - 3, width: infoX - 4 - Self.fieldX + 3)
        typePopup.autoresizingMask = [.width]

        textRow("Address", portalField, placeholder: "vpn.yourcompany.com")

        groupRow = connection.addRow(height: Self.rowHeight)
        groupLabel = UI.titled(groupRow, title: "Group", subtitle: nil, x: 12, width: Self.labelWidth).0
        styleField(groupField)
        groupField.placeholderString = "Only if IT gave you one"
        UI.center(groupField, in: groupRow, x: Self.fieldX, width: connection.rowWidth - Self.fieldX - 12)
        groupField.autoresizingMask = [.width]

        textRow("Username", userField, placeholder: "username")

        passwordRow = connection.addRow(height: Self.rowHeight)
        UI.titled(passwordRow, title: "Password", subtitle: nil, x: 12, width: Self.labelWidth)
        styleField(passwordField)
        passwordField.placeholderString = "Required"
        passwordRow.addSubview(passwordField)
        styleField(passwordPlain)
        passwordPlain.placeholderString = "Required"
        passwordPlain.isHidden = true
        passwordRow.addSubview(passwordPlain)

        revealButton = NSButton(image: Self.eyeImage(shown: false), target: self,
                                action: #selector(toggleReveal))
        revealButton.isBordered = false
        revealButton.imagePosition = .imageOnly
        revealButton.contentTintColor = .secondaryLabelColor
        revealButton.toolTip = "Show password"
        revealButton.frame.size = NSSize(width: 24, height: 22)
        passwordRow.addSubview(revealButton)
        passwordRow.addSubview(passwordSaved)
        passwordButton = UI.button("Change…", target: self, action: #selector(togglePasswordChange))
        passwordRow.addSubview(passwordButton)
        addSubview(connection)

        codeHint.font = .systemFont(ofSize: 11)
        codeHint.textColor = .secondaryLabelColor
        codeHint.isSelectable = false
        addSubview(codeHint)

        // ----- advanced -----
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.title = ""
        disclosure.target = self
        disclosure.action = #selector(toggleAdvanced)
        disclosure.sizeToFit()
        addSubview(disclosure)

        advancedTitle = NSButton(title: "Advanced", target: self, action: #selector(toggleAdvancedFromTitle))
        advancedTitle.isBordered = false
        advancedTitle.font = .systemFont(ofSize: 12, weight: .semibold)
        advancedTitle.contentTintColor = .secondaryLabelColor
        advancedTitle.sizeToFit()
        addSubview(advancedTitle)
        addSubview(advancedNote)

        checkRow = advanced.addRow(height: Self.rowHeight)
        UI.titled(checkRow, title: "Device check", subtitle: nil, x: 12, width: Self.labelWidth)
        checkPopup.target = self
        checkPopup.action = #selector(deviceCheckChanged)
        checkPopup.font = .systemFont(ofSize: 13)
        UI.center(checkPopup, in: checkRow, x: Self.fieldX - 3, width: advanced.rowWidth - 12 - Self.fieldX + 3)
        checkPopup.autoresizingMask = [.width]
        checkRow.addSubview(checkNone)

        certFileRow = advanced.addRow(height: Self.rowHeight)
        UI.titled(certFileRow, title: "Certificate file", subtitle: nil, x: 12, width: Self.labelWidth)
        certChooseButton = UI.button("Choose…", target: self, action: #selector(chooseClientCert))
        certRemoveButton = UI.button("Remove", target: self, action: #selector(removeClientCert))
        certFileRow.addSubview(certFileValue)
        certFileRow.addSubview(certChooseButton)
        certFileRow.addSubview(certRemoveButton)

        gatewayRow = advanced.addRow(height: Self.rowHeight)
        UI.titled(gatewayRow, title: "Gateway", subtitle: nil, x: 12, width: Self.labelWidth)
        gatewayBox = NSButton(checkboxWithTitle: "The address above is a gateway, not a portal",
                              target: self, action: #selector(gatewayChanged))
        gatewayBox.font = .systemFont(ofSize: 12)
        gatewayBox.sizeToFit()
        UI.center(gatewayBox, in: gatewayRow, x: Self.fieldX)

        serverRow = advanced.addRow(height: Self.rowHeight)
        UI.titled(serverRow, title: "Server identity", subtitle: nil, x: 12, width: Self.labelWidth)
        certValue.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        certRemove = UI.button("Remove", target: self, action: #selector(removePinPressed))
        serverRow.addSubview(certPill)
        serverRow.addSubview(certValue)
        serverRow.addSubview(certRemove)
        serverRow.addSubview(certNone)
        addSubview(advanced)

        // ----- footer -----
        addSubview(status)
        makeActiveButton = UI.button("Make Active", target: self, action: #selector(makeSelectedActive))
        revertButton = UI.button("Revert", target: self, action: #selector(revert))
        saveButton = UI.button("Save", target: self, action: #selector(save))
        saveButton.keyEquivalent = "\r"
        addSubview(makeActiveButton)
        addSubview(revertButton)
        addSubview(saveButton)

        updateFooter()
        applyType()
        layoutPane()
    }

    private func addTypeItem(_ type: VPNType) {
        let item = NSMenuItem(title: type.label, action: nil, keyEquivalent: "")
        item.representedObject = type.rawValue
        typePopup.menu?.addItem(item)
    }

    /// Borderless + / − at the foot of the list, as in System Settings.
    private func iconButton(_ symbol: String, _ action: Selector, _ tip: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .medium))
        let button = NSButton(image: image ?? NSImage(), target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = tip
        button.frame.size = NSSize(width: 26, height: 22)
        listBox.body.addSubview(button)
        return button
    }

    private func textRow(_ title: String, _ field: NSTextField, placeholder: String) {
        let row = connection.addRow(height: Self.rowHeight)
        UI.titled(row, title: title, subtitle: nil, x: 12, width: Self.labelWidth)
        styleField(field)
        field.placeholderString = placeholder
        UI.center(field, in: row, x: Self.fieldX, width: connection.rowWidth - Self.fieldX - 12)
        field.autoresizingMask = [.width]
    }

    private func styleField(_ field: NSTextField) {
        field.frame.size.height = 22
        field.alignment = .left
        field.font = .systemFont(ofSize: 13)
        field.delegate = self
        // a pasted line break otherwise lands inside the value
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
    }

    // MARK: the VPN type and what it brings

    private var selectedType: VPNType {
        guard let raw = typePopup.selectedItem?.representedObject as? String,
              let type = VPNType(rawValue: raw) else { return VPNType.forNewProfile }
        return type
    }

    private func select(type: VPNType) {
        if let index = typePopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == type.rawValue }) {
            typePopup.selectItem(at: index)
        }
    }

    /// Shows or hides the rows this type uses and refreshes their text.
    private func applyType() {
        let type = selectedType

        if let label = type.groupLabel {
            groupLabel.stringValue = label
            connection.setRow(groupRow, hidden: false)
        } else {
            connection.setRow(groupRow, hidden: true)
        }

        portalField.placeholderString = type.addressPlaceholder
        advanced.setRow(gatewayRow, hidden: !type.hasGatewayOption)
        layoutDeviceCheckRow()
        layoutCertFileRow()
        layoutServerRow()
    }

    // MARK: layout

    override func layoutPane() {
        let pad = Self.pad, x = Self.formX
        let formWidth = max(300, bounds.width - x - pad)
        var y = pad

        connection.frame = NSRect(x: x, y: y, width: formWidth, height: connection.frame.height)
        y += connection.frame.height + 8

        codeHint.preferredMaxLayoutWidth = formWidth - 4
        let hintHeight = codeHint.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: formWidth - 4, height: 200)).height ?? 28
        codeHint.frame = NSRect(x: x + 2, y: y, width: formWidth - 4, height: hintHeight)
        y += hintHeight + 10

        disclosure.setFrameOrigin(NSPoint(x: x - 2, y: y + (20 - disclosure.frame.height) / 2))
        advancedTitle.setFrameOrigin(NSPoint(x: x + disclosure.frame.width,
                                             y: y + (20 - advancedTitle.frame.height) / 2))
        advancedNote.frame = NSRect(x: advancedTitle.frame.maxX + 4,
                                    y: y + (20 - advancedNote.frame.height) / 2,
                                    width: max(0, x + formWidth - advancedTitle.frame.maxX - 4),
                                    height: advancedNote.frame.height)
        y += 20

        let advancedBlock = 8 + advanced.frame.height
        advanced.isHidden = !advancedOpen
        advanced.frame = NSRect(x: x, y: y + 8, width: formWidth, height: advanced.frame.height)
        if advancedOpen { y += advancedBlock }

        let footer: CGFloat = 28
        // the least height this tab needs, with Advanced open
        contentHeight = pad + connection.frame.height + 8 + hintHeight + 10 + 20 + advancedBlock + 16 + footer + pad

        // buttons sit on the bottom edge, however tall the window is dragged
        let footerY = max(y + 16, bounds.height - pad - footer)
        var right = x + formWidth
        for button in [saveButton!, revertButton!, makeActiveButton!] where !button.isHidden {
            right -= button.frame.width
            button.setFrameOrigin(NSPoint(x: right, y: footerY + (footer - button.frame.height) / 2))
            right -= 8
        }
        status.frame = NSRect(x: x, y: footerY + (footer - status.frame.height) / 2,
                              width: max(60, right - x - 4), height: status.frame.height)

        // the list group runs down the left side to the bottom margin,
        // with + / − in its own footer strip
        let boxHeight = max(160, bounds.height - pad - pad)
        listBox.frame = NSRect(x: pad, y: pad, width: Self.listWidth, height: boxHeight)
        let inner = NSSize(width: Self.listWidth - 2, height: boxHeight - 2)
        let foot: CGFloat = 30
        scroll.frame = NSRect(x: 0, y: 4, width: inner.width, height: inner.height - foot - 4)
        listLine.frame = NSRect(x: 0, y: inner.height - foot, width: inner.width, height: 1)
        addButton.setFrameOrigin(NSPoint(x: 8, y: inner.height - foot + (foot - 22) / 2))
        removeButton.setFrameOrigin(NSPoint(x: 34, y: inner.height - foot + (foot - 22) / 2))
        table.tableColumns.first?.width = scroll.contentSize.width
        table.sizeLastColumnToFit()

        layoutPasswordRow()
        layoutDeviceCheckRow()
        layoutCertFileRow()
        layoutServerRow()
    }

    /// Saved password: "•••••••• Saved in Keychain" + Change…  Otherwise a field.
    private func layoutPasswordRow() {
        guard let row = passwordRow else { return }
        let rowWidth = row.frame.width
        let editing = !hasSavedPassword || changingPassword

        passwordField.isHidden = !editing || revealPassword
        passwordPlain.isHidden = !editing || !revealPassword
        revealButton.isHidden = !editing
        revealButton.image = Self.eyeImage(shown: revealPassword)
        revealButton.toolTip = revealPassword ? "Hide password" : "Show password"
        passwordSaved.isHidden = editing
        passwordButton.isHidden = !hasSavedPassword
        passwordButton.title = changingPassword ? "Cancel" : "Change…"
        passwordButton.sizeToFit()

        let buttonX = rowWidth - 12 - passwordButton.frame.width
        UI.center(passwordButton, in: row, x: buttonX)
        let end = hasSavedPassword ? buttonX - 8 : rowWidth - 12
        if editing {
            let eyeX = end - revealButton.frame.width
            UI.center(revealButton, in: row, x: eyeX)
            let fieldWidth = eyeX - 4 - Self.fieldX
            UI.center(passwordField, in: row, x: Self.fieldX, width: fieldWidth)
            UI.center(passwordPlain, in: row, x: Self.fieldX, width: fieldWidth)
        } else {
            passwordSaved.sizeToFit()
            let width = passwordSaved.frame.width
            UI.center(passwordSaved, in: row, x: end - width, width: width)
        }
    }

    /// Automatic / Off / a chosen script, or a note that this type has none.
    private func layoutDeviceCheckRow() {
        guard let row = checkRow else { return }
        let type = selectedType
        let rowWidth = row.frame.width

        guard type.hasDeviceCheck else {
            checkPopup.isHidden = true
            checkNone.isHidden = false
            checkNone.stringValue = type == .pulse ? "Not available for \(type.label) yet"
                                                    : "Not needed for \(type.label)"
            checkNone.sizeToFit()
            let width = min(checkNone.frame.width, rowWidth - 12 - Self.fieldX)
            UI.center(checkNone, in: row, x: rowWidth - 12 - width, width: width)
            return
        }
        checkNone.isHidden = true
        checkPopup.isHidden = false

        let script = type.deviceCheckScript ?? "script"
        let found = Profile.findDeviceCheckScript(for: type)
        checkPopup.removeAllItems()
        checkPopup.addItem(withTitle: "Automatic")
        checkPopup.lastItem?.tag = 0
        checkPopup.lastItem?.toolTip = found.map { "Uses \(script) from openconnect at \($0)" }
            ?? "Uses \(script) from openconnect when it is there; \(type.label) still works without it"
        checkPopup.addItem(withTitle: "Off")
        checkPopup.lastItem?.tag = 1
        if !deviceCheck.isEmpty && deviceCheck != Profile.automaticDeviceCheck {
            checkPopup.addItem(withTitle: (deviceCheck as NSString).lastPathComponent)
            checkPopup.lastItem?.tag = 2
            checkPopup.lastItem?.toolTip = deviceCheck
        }
        checkPopup.menu?.addItem(.separator())
        checkPopup.addItem(withTitle: "Choose Script…")
        checkPopup.lastItem?.tag = 3

        let tag = deviceCheck == Profile.automaticDeviceCheck ? 0 : (deviceCheck.isEmpty ? 1 : 2)
        _ = checkPopup.selectItem(withTag: tag)
        UI.center(checkPopup, in: row, x: Self.fieldX - 3, width: rowWidth - 12 - Self.fieldX + 3)
    }

    private func layoutCertFileRow() {
        guard let row = certFileRow else { return }
        let type = selectedType
        let rowWidth = row.frame.width

        certChooseButton.isHidden = !type.supportsClientCert || !clientCert.isEmpty
        certRemoveButton.isHidden = !type.supportsClientCert || clientCert.isEmpty

        let text: String
        var color = NSColor.secondaryLabelColor
        var end = rowWidth - 12
        if !type.supportsClientCert {
            text = "Not supported for \(type.label)"
        } else if clientCert.isEmpty {
            text = "None — most people don’t need one"
            UI.center(certChooseButton, in: row, x: rowWidth - 12 - certChooseButton.frame.width)
            end = certChooseButton.frame.minX - 8
        } else {
            text = (clientCert as NSString).lastPathComponent
            color = .labelColor
            UI.center(certRemoveButton, in: row, x: rowWidth - 12 - certRemoveButton.frame.width)
            end = certRemoveButton.frame.minX - 8
        }
        certFileValue.stringValue = text
        certFileValue.textColor = color
        certFileValue.toolTip = clientCert.isEmpty ? nil : clientCert
        certFileValue.sizeToFit()
        let width = min(certFileValue.frame.width, end - Self.fieldX)
        UI.center(certFileValue, in: row, x: end - width, width: width)

        gatewayBox.state = gatewayDirect ? .on : .off
    }

    private func layoutServerRow() {
        guard let row = serverRow else { return }
        let rowWidth = row.frame.width
        let pinned = !pin.isEmpty && !removePin

        certPill.isHidden = !pinned
        certValue.isHidden = !pinned
        certRemove.isHidden = !pinned
        certNone.isHidden = pinned

        if pinned {
            let removeX = rowWidth - 12 - certRemove.frame.width
            UI.center(certRemove, in: row, x: removeX)
            certValue.stringValue = Self.shortPin(pin)
            certValue.toolTip = pin
            certValue.sizeToFit()
            let valueX = removeX - 8 - certValue.frame.width
            UI.center(certValue, in: row, x: valueX)
            UI.center(certPill, in: row, x: valueX - 8 - certPill.frame.width)
        } else {
            certNone.stringValue = removePin ? "Pin removed when you save" : "Verified automatically"
            certNone.toolTip = removePin ? nil
                : "Checked against your Mac’s trusted certificate authorities. A \(selectedType.serverNoun) "
                  + "with a company-issued certificate is pinned here the first time you accept it."
            certNone.sizeToFit()
            let width = min(certNone.frame.width, rowWidth - 12 - Self.fieldX)
            UI.center(certNone, in: row, x: rowWidth - 12 - width, width: width)
        }
    }

    private static func shortPin(_ pin: String) -> String {
        let prefix = "pin-sha256:"
        let body = pin.hasPrefix(prefix) ? String(pin.dropFirst(prefix.count)) : pin
        guard body.count > 16 else { return body }
        return String(body.prefix(6)) + "…" + String(body.suffix(8))
    }

    private func updateFooter() {
        saveButton?.isEnabled = dirty
        revertButton?.isEnabled = dirty && editingID != nil
        removeButton?.isEnabled = editingID != nil
        let wasHidden = makeActiveButton?.isHidden
        makeActiveButton?.isHidden = editingID == nil || editingID == ProfileStore.activeID
        if wasHidden != nil, wasHidden != makeActiveButton?.isHidden { layoutPane() }
    }

    private func say(_ text: String, color: NSColor = .secondaryLabelColor) {
        status.stringValue = text
        status.textColor = color
        status.toolTip = text
    }

    // MARK: data

    /// Re-reads the store and shows the active profile. Leaves unsaved edits alone.
    func reloadFromStore() {
        guard !dirty else { reloadRows(); return }
        let store = ProfileStore.profiles
        selectProfile(id: ProfileStore.activeID ?? store.first?.id)
        if store.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.window?.makeFirstResponder(self.nameField)
            }
        }
    }

    /// Refreshes the rows (names, Active badge) without touching the form.
    func reloadRows() {
        profiles = ProfileStore.profiles
        suppressSelection = true
        table.reloadData()
        if let id = editingID, let index = profiles.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        suppressSelection = false
        updateFooter()
    }

    private func selectProfile(id: UUID?) {
        profiles = ProfileStore.profiles
        suppressSelection = true
        table.reloadData()
        var shown: Profile?
        if let id = id, let index = profiles.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
            shown = profiles[index]
        } else {
            table.deselectAll(nil)
        }
        suppressSelection = false
        load(shown)
    }

    private func load(_ profile: Profile?) {
        editingID = profile?.id
        let type = profile?.vpnType ?? VPNType.forNewProfile
        select(type: type)
        nameField.stringValue = profile?.name ?? ""
        portalField.stringValue = profile?.portal ?? ""
        groupField.stringValue = profile?.authGroup ?? ""
        userField.stringValue = profile?.username ?? ""
        deviceCheck = profile?.hipScript ?? (type.hasDeviceCheck ? Profile.automaticDeviceCheck : "")
        clientCert = profile?.clientCert ?? ""
        pendingCertPassphrase = nil
        gatewayDirect = profile?.gatewayDirect ?? false
        passwordField.stringValue = ""
        passwordPlain.stringValue = ""
        revealPassword = false
        pin = profile?.serverCert ?? ""
        removePin = false
        changingPassword = false
        hasSavedPassword = profile.map { ProfileStore.hasPassword(for: $0) } ?? false
        applyType()
        dirty = false

        if profile == nil {
            say(profiles.isEmpty ? "Fill in the fields and press Save to create your first profile." : "")
        } else if !hasSavedPassword {
            say("No password saved for this profile yet.")
        } else if !Setup.supports(type) {
            say("\(type.label) needs a newer VPN engine — you’ll be offered an update when you connect.",
                color: .systemOrange)
        } else {
            say("")
        }
        layoutPane()
    }

    /// Asks before unsaved edits are thrown away. Returns false to stay put.
    func confirmLeavingEdits() -> Bool {
        guard dirty else { return true }
        let name = nameField.stringValue.isEmpty ? "this profile" : nameField.stringValue
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(name)”?"
        alert.informativeText = "Your changes are lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don’t Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !dirty          // still dirty means Save refused the input
        case .alertSecondButtonReturn:
            dirty = false
            return true
        default:
            return false
        }
    }

    // MARK: actions

    @objc private func save() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let portal = portalField.stringValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
        guard !name.isEmpty || !portal.isEmpty else {
            say("Enter a profile name or an address.", color: .systemRed)
            window?.makeFirstResponder(nameField)
            return
        }

        let type = selectedType
        var profile = profiles.first(where: { $0.id == editingID }) ?? Profile(name: name, vpnType: type)
        profile.name = name.isEmpty ? portal : name
        profile.vpnType = type
        profile.portal = portal
        profile.username = userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.authGroup = type.groupLabel == nil ? ""
            : groupField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.hipScript = type.hasDeviceCheck ? deviceCheck : ""
        profile.clientCert = type.supportsClientCert ? clientCert : ""
        profile.gatewayDirect = type.hasGatewayOption && gatewayDirect
        if removePin { profile.serverCert = "" }

        ProfileStore.upsert(profile)
        if ProfileStore.activeID == nil { ProfileStore.activeID = profile.id }
        let typed = currentPassword
        if !typed.isEmpty { ProfileStore.setPassword(typed, for: profile) }
        if profile.clientCert.isEmpty {
            ProfileStore.deleteCertPassphrase(for: profile)
        } else if let passphrase = pendingCertPassphrase {
            ProfileStore.setCertPassphrase(passphrase, for: profile)
        }

        dirty = false
        selectProfile(id: profile.id)
        say("Saved.")
    }

    @objc private func revert() {
        dirty = false
        selectProfile(id: editingID)
    }

    @objc private func addProfile() {
        guard confirmLeavingEdits() else { return }
        let profile = Profile(name: "New profile")
        ProfileStore.upsert(profile)
        if ProfileStore.activeID == nil { ProfileStore.activeID = profile.id }
        selectProfile(id: profile.id)
        window?.makeFirstResponder(nameField)
        nameField.currentEditor()?.selectAll(nil)
    }

    @objc private func removeProfile() {
        guard let id = editingID, let profile = profiles.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(profile.name)”?"
        alert.informativeText = "Its saved password is removed from the Keychain too."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        dirty = false
        ProfileStore.remove(id: id)
        selectProfile(id: ProfileStore.activeID ?? ProfileStore.profiles.first?.id)
    }

    @objc private func makeSelectedActive() { makeActive(editingID) }

    @objc private func makeClickedRowActive() {
        let row = table.clickedRow
        guard row >= 0, row < profiles.count else { return }
        makeActive(profiles[row].id)
    }

    private func makeActive(_ id: UUID?) {
        guard let id = id, let profile = profiles.first(where: { $0.id == id }) else { return }
        ProfileStore.activeID = id
        reloadRows()
        say("“\(profile.name)” is used the next time you connect.")
    }

    /// Another VPN type: show its fields, and drop settings it cannot use.
    /// Those are named in the status line so nothing disappears silently.
    @objc private func typeChanged() {
        let type = selectedType
        var dropped: [String] = []

        if !type.supportsClientCert, !clientCert.isEmpty {
            clientCert = ""
            pendingCertPassphrase = nil
            dropped.append("the certificate file")
        }
        if type.hasDeviceCheck {
            if !deviceCheck.isEmpty, deviceCheck != Profile.automaticDeviceCheck {
                dropped.append("the device-check script")
            }
            deviceCheck = Profile.automaticDeviceCheck
        } else {
            deviceCheck = ""
        }
        if !type.hasGatewayOption { gatewayDirect = false }

        dirty = true
        applyType()
        layoutPane()
        if !dropped.isEmpty {
            say("Removed \(dropped.joined(separator: " and ")) — \(type.label) doesn’t use it.",
                color: .systemOrange)
        } else if !Setup.supports(type) {
            say("\(type.label) needs a newer VPN engine — you’ll be offered an update when you connect.",
                color: .systemOrange)
        } else {
            say("Takes effect the next time you connect.")
        }
    }

    /// The (i) next to the VPN type: which one is mine?
    @objc private func showTypeInfo() {
        if let open = typePopover, open.isShown { open.close(); typePopover = nil; return }
        let type = selectedType
        let width: CGFloat = 260
        let inner = width - 28

        func wrapped(_ text: String, size: CGFloat, color: NSColor) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = .systemFont(ofSize: size)
            field.textColor = color
            field.isSelectable = false
            field.preferredMaxLayoutWidth = inner
            let height = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: 400)).height ?? 20
            field.frame = NSRect(x: 14, y: 0, width: inner, height: height)
            return field
        }

        let content = FlippedView()
        let title = UI.label(type.label, size: 13, weight: .semibold)
        let hint = wrapped(type.hint, size: 12, color: .labelColor)
        let foot = wrapped("Not sure? Ask your IT team which VPN app they would normally have you install.",
                           size: 11, color: .secondaryLabelColor)
        let line = NSBox()
        line.boxType = .separator

        var y: CGFloat = 12
        title.frame = NSRect(x: 14, y: y, width: inner, height: title.frame.height)
        y += title.frame.height + 4
        hint.frame.origin.y = y
        y += hint.frame.height + 10
        line.frame = NSRect(x: 14, y: y, width: inner, height: 1)
        y += 8
        foot.frame.origin.y = y
        y += foot.frame.height + 12
        for view in [title, hint, line, foot] { content.addSubview(view) }
        content.frame = NSRect(x: 0, y: 0, width: width, height: y)

        let controller = NSViewController()
        controller.view = content
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = content.frame.size
        popover.behavior = .transient
        popover.show(relativeTo: infoButton.bounds, of: infoButton, preferredEdge: .maxY)
        typePopover = popover
    }

    @objc private func togglePasswordChange() {
        changingPassword.toggle()
        if !changingPassword {
            passwordField.stringValue = ""
            passwordPlain.stringValue = ""
            revealPassword = false
        }
        layoutPasswordRow()
        if changingPassword { window?.makeFirstResponder(revealPassword ? passwordPlain : passwordField) }
    }

    @objc private func toggleAdvanced() {
        advancedOpen = disclosure.state == .on
        layoutPane()
    }

    @objc private func toggleAdvancedFromTitle() {
        disclosure.state = disclosure.state == .on ? .off : .on
        toggleAdvanced()
    }

    @objc private func deviceCheckChanged() {
        switch checkPopup.selectedTag() {
        case 0:
            deviceCheck = Profile.automaticDeviceCheck
            dirty = true
        case 1:
            deviceCheck = ""
            dirty = true
        case 3:
            chooseDeviceCheckScript()
        default:
            break
        }
        layoutDeviceCheckRow()
    }

    private func chooseDeviceCheckScript() {
        guard let window = window else { return }
        let type = selectedType
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the device-check script your \(type.serverNoun) needs"
            + (type.deviceCheckScript.map { " (usually \($0))." } ?? ".")
        let places = ["/opt/homebrew/libexec/openconnect", "/usr/local/libexec/openconnect",
                      "/opt/homebrew/etc", "/usr/local/etc"]
        if let place = places.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            panel.directoryURL = URL(fileURLWithPath: place)
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self = self else { return }
            if response == .OK, let url = panel.url {
                self.deviceCheck = url.path
                self.dirty = true
            }
            self.layoutDeviceCheckRow()
        }
    }

    @objc private func chooseClientCert() {
        guard let window = window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the certificate file IT gave you (usually .p12 or .pfx; .pem also works)."
        panel.allowedFileTypes = ["p12", "pfx", "pem", "crt", "cer", "key"]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self = self else { return }
            self.clientCert = url.path
            self.dirty = true
            self.layoutCertFileRow()
            self.askCertPassphrase(fileName: url.lastPathComponent)
        }
    }

    /// Most .p12 files are locked with a password IT sends separately. Ask
    /// once here, so connecting never stops to ask for it.
    private func askCertPassphrase(fileName: String) {
        let alert = NSAlert()
        alert.messageText = "Password for “\(fileName)”"
        alert.informativeText = "Certificate files usually come with a password from IT. "
            + "Leave this empty if yours has none. It is kept in your Keychain."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
        field.placeholderString = "Password"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Ask Me When Connecting")
        if alert.runModal() == .alertFirstButtonReturn {
            pendingCertPassphrase = field.stringValue
        } else {
            pendingCertPassphrase = nil
        }
    }

    @objc private func removeClientCert() {
        clientCert = ""
        pendingCertPassphrase = nil
        dirty = true
        layoutCertFileRow()
    }

    @objc private func gatewayChanged() {
        gatewayDirect = gatewayBox.state == .on
        dirty = true
    }

    @objc private func removePinPressed() {
        removePin = true
        dirty = true
        layoutServerRow()
        say("The pinned certificate is removed when you save.")
    }

    private var currentPassword: String {
        revealPassword ? passwordPlain.stringValue : passwordField.stringValue
    }

    private static func eyeImage(shown: Bool) -> NSImage {
        let name = shown ? "eye.slash" : "eye"
        return NSImage(systemSymbolName: name, accessibilityDescription: shown ? "Hide password" : "Show password")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
            ?? NSImage()
    }

    @objc private func toggleReveal() {
        let text = currentPassword
        revealPassword.toggle()
        passwordField.stringValue = text
        passwordPlain.stringValue = text
        layoutPasswordRow()
        // keep typing where you were, cursor at the end
        let field: NSTextField = revealPassword ? passwordPlain : passwordField
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        dirty = true
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { profiles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("ProfileCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? ProfileCell ?? {
            let fresh = ProfileCell()
            fresh.identifier = id
            return fresh
        }()
        let profile = profiles[row]
        cell.configure(name: profile.name,
                       detail: profile.vpnType.label + " · "
                           + (profile.portal.isEmpty ? "No address yet" : profile.portal),
                       active: profile.id == ProfileStore.activeID)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        RoundedRowView()
    }

    func selectionShouldChange(in tableView: NSTableView) -> Bool {
        suppressSelection || confirmLeavingEdits()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection else { return }
        let row = table.selectedRow
        load(row >= 0 && row < profiles.count ? profiles[row] : nil)
    }
}

/// Two-line row: name over "type · address", with an ACTIVE badge on the right.
final class ProfileCell: NSTableCellView {
    private let title = UI.label("", size: 13, weight: .medium)
    private let detail = UI.label("", size: 11, color: .secondaryLabelColor)
    private let badge = Pill("ACTIVE", tint: .systemGreen)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(title)
        addSubview(detail)
        addSubview(badge)
        textField = title
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, detail text: String, active: Bool) {
        title.stringValue = name
        detail.stringValue = text
        badge.isHidden = !active
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        let inset = RoundedRowView.inset + 8
        badge.setFrameOrigin(NSPoint(x: bounds.width - inset - badge.frame.width,
                                     y: ((h - badge.frame.height) / 2).rounded()))
        let right = badge.isHidden ? bounds.width - inset : badge.frame.minX - 6
        title.frame = NSRect(x: inset, y: h / 2 - 1, width: max(0, right - inset),
                             height: title.frame.height)
        detail.frame = NSRect(x: inset, y: h / 2 - detail.frame.height + 1,
                              width: max(0, right - inset), height: detail.frame.height)
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let emphasized = backgroundStyle == .emphasized
            title.textColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
            detail.textColor = emphasized
                ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.8)
                : .secondaryLabelColor
            badge.onEmphasis = emphasized
        }
    }
}

/// Rounded selection, inset from the list's edges, as in System Settings.
final class RoundedRowView: NSTableRowView {
    static let inset: CGFloat = 6

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let shape = bounds.insetBy(dx: Self.inset, dy: 2)
        (isEmphasized ? NSColor.selectedContentBackgroundColor
                      : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: shape, xRadius: 6, yRadius: 6).fill()
    }
}
