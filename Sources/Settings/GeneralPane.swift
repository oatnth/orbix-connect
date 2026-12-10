import Cocoa

/// General tab: how the app behaves, independent of any profile.
final class GeneralPane: PaneView {

    private static let groupWidth: CGFloat = SettingsWindowController.width - 40

    private let startup = GroupBox(width: GeneralPane.groupWidth)
    private let alerts = GroupBox(width: GeneralPane.groupWidth)
    private let launchSwitch = NSSwitch()
    private let autoConnectSwitch = NSSwitch()
    private let reconnectSwitch = NSSwitch()
    private let notificationPill = Pill("Allowed", tint: .systemGreen)
    private var notificationButton: NSButton!
    private var notificationRow: NSView!
    private let status = UI.label("", size: 11, color: .secondaryLabelColor)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        switchRow(startup, symbol: "laptopcomputer", color: .systemBlue,
                  title: "Launch at login",
                  subtitle: "Opens by itself every time you turn on your Mac.",
                  toggle: launchSwitch, action: #selector(toggleLaunchAtLogin))
        switchRow(startup, symbol: "bolt.fill", color: .systemGreen,
                  title: "Connect automatically",
                  subtitle: "Connects to the active profile as soon as Orbix Connect opens.",
                  toggle: autoConnectSwitch, action: #selector(toggleAutoConnect))
        switchRow(startup, symbol: "arrow.clockwise", color: .systemOrange,
                  title: "Reconnect when the tunnel drops",
                  subtitle: "Tries again after 5, 15 and 45 seconds before giving up.",
                  toggle: reconnectSwitch, action: #selector(toggleReconnect))

        notificationRow = alerts.addRow(height: 52)
        UI.center(IconTile(symbol: "bell.badge.fill", color: .systemRed), in: notificationRow, x: 12)
        notificationButton = UI.button("Turn On…", target: self, action: #selector(openNotificationSettings))
        stretch(UI.titled(notificationRow, title: "Notifications",
                          subtitle: "Banners when the tunnel connects, drops, or fails.",
                          x: 52, width: alerts.rowWidth - 52 - 200))
        notificationRow.addSubview(notificationPill)
        notificationRow.addSubview(notificationButton)
        notificationPill.autoresizingMask = [.minXMargin]
        notificationButton.autoresizingMask = [.minXMargin]

        var y: CGFloat = 20
        startup.setFrameOrigin(NSPoint(x: 20, y: y))
        addSubview(startup)
        y += startup.frame.height + 14
        alerts.setFrameOrigin(NSPoint(x: 20, y: y))
        addSubview(alerts)
        y += alerts.frame.height + 10
        status.frame = NSRect(x: 24, y: y, width: GeneralPane.groupWidth - 8, height: 16)
        addSubview(status)
        y += 16 + 16
        contentHeight = y
    }

    private func switchRow(_ group: GroupBox, symbol: String, color: NSColor, title: String,
                           subtitle: String, toggle: NSSwitch, action: Selector) {
        let row = group.addRow(height: 52)
        UI.center(IconTile(symbol: symbol, color: color), in: row, x: 12)
        toggle.target = self
        toggle.action = action
        toggle.sizeToFit()
        UI.center(toggle, in: row, x: group.rowWidth - 12 - toggle.frame.width)
        toggle.autoresizingMask = [.minXMargin]
        stretch(UI.titled(row, title: title, subtitle: subtitle, x: 52,
                          width: group.rowWidth - 52 - 24 - toggle.frame.width))
    }

    private func stretch(_ labels: (NSTextField, NSTextField?)) {
        labels.0.autoresizingMask = [.width]
        labels.1?.autoresizingMask = [.width]
    }

    override func layoutPane() {
        let width = bounds.width - 40
        startup.setWidth(width)
        alerts.setWidth(width)
        status.frame.size.width = width - 8
    }

    override func refresh() {
        launchSwitch.state = LoginItem.isEnabled ? .on : .off
        autoConnectSwitch.state = AppSettings.connectAtLaunch ? .on : .off
        reconnectSwitch.state = AppSettings.autoReconnect ? .on : .off
        status.stringValue = ""
        Notifier.refresh()
        updateNotifications()
        // the notification center answers asynchronously
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.updateNotifications()
        }
    }

    private func updateNotifications() {
        switch Notifier.access {
        case .allowed:
            notificationPill.setTitle("Allowed")
            notificationPill.tint = .systemGreen
            notificationButton.isHidden = true
        case .denied:
            notificationPill.setTitle("Off")
            notificationPill.tint = .systemOrange
            notificationButton.isHidden = false
        case .unknown:
            notificationPill.setTitle("Not set")
            notificationPill.tint = .systemGray
            notificationButton.isHidden = false
        }
        var right = notificationRow.frame.width - 12
        if !notificationButton.isHidden {
            right -= notificationButton.frame.width
            UI.center(notificationButton, in: notificationRow, x: right)
            right -= 8
        }
        UI.center(notificationPill, in: notificationRow, x: right - notificationPill.frame.width)
    }

    private func say(_ text: String, color: NSColor = .secondaryLabelColor) {
        status.stringValue = text
        status.textColor = color
        status.toolTip = text
    }

    // MARK: actions

    @objc private func toggleLaunchAtLogin() {
        let wanted = launchSwitch.state == .on

        if let problem = LoginItem.set(wanted) {
            launchSwitch.state = wanted ? .off : .on
            say("Could not change Launch at login: \(problem)", color: .systemRed)
            return
        }

        guard wanted else {
            say("Orbix Connect will no longer open at login.")
            return
        }

        if LoginItem.needsApproval {
            say("macOS has this switched off in System Settings › General › Login Items. Turn it on there.",
                color: .labelColor)
            LoginItem.openSystemSettings()
        } else if !LoginItem.isInApplications {
            say("On. Keep Orbix Connect in your Applications folder, or this stops working when the app moves.",
                color: .labelColor)
        } else {
            say("Orbix Connect will open the next time you log in.")
        }
    }

    @objc private func toggleAutoConnect() {
        AppSettings.connectAtLaunch = autoConnectSwitch.state == .on
        say(AppSettings.connectAtLaunch
            ? "Orbix Connect will connect to the active profile each time it opens."
            : "Orbix Connect will wait for you to press Connect.")
    }

    @objc private func toggleReconnect() {
        AppSettings.autoReconnect = reconnectSwitch.state == .on
        say(AppSettings.autoReconnect
            ? "A tunnel that dies on its own will be brought back automatically."
            : "A dropped tunnel will show the error icon and wait for you.")
    }

    @objc private func openNotificationSettings() {
        Notifier.openSettings()
    }
}
