import Cocoa

/// Advanced tab: setup state, troubleshooting, and Uninstall at the bottom,
/// well away from anything used day to day.
final class AdvancedPane: PaneView {

    private static let groupWidth: CGFloat = SettingsWindowController.width - 40

    private let setup = GroupBox(width: AdvancedPane.groupWidth)
    private let trouble = GroupBox(width: AdvancedPane.groupWidth)
    private let removal = GroupBox(width: AdvancedPane.groupWidth)

    private var openconnectRow: NSView!
    private var openconnectDetail: NSTextField?
    private let openconnectPill = Pill("Found", tint: .systemGreen)
    private var helperRow: NSView!
    private let helperPill = Pill("Installed", tint: .systemGreen)
    private let status = UI.label("", size: 11, color: .secondaryLabelColor)
    private var openconnectVersion: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        // ----- setup -----
        openconnectRow = setup.addRow(height: 52)
        let openconnectLabels = UI.titled(openconnectRow, title: "openconnect", subtitle: " ",
                                          x: 12, width: setup.rowWidth - 24 - 90)
        stretch(openconnectLabels)
        openconnectDetail = openconnectLabels.1
        openconnectDetail?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        openconnectRow.addSubview(openconnectPill)
        openconnectPill.autoresizingMask = [.minXMargin]

        helperRow = setup.addRow(height: 52)
        let helperLabels = UI.titled(helperRow, title: "Privileged helper", subtitle: Setup.runnerPath,
                                     x: 12, width: setup.rowWidth - 24 - 90)
        stretch(helperLabels)
        helperLabels.1?.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        helperRow.addSubview(helperPill)
        helperPill.autoresizingMask = [.minXMargin]

        buttonRow(setup, title: "Check setup",
                  subtitle: "Looks for openconnect again and repairs the helper if it is missing or out of date.",
                  button: UI.button("Check…", target: self, action: #selector(checkSetup)))

        // ----- troubleshooting -----
        let logPath = (VPNController.shared.logPath as NSString).abbreviatingWithTildeInPath
        buttonRow(trouble, title: "Connection log", subtitle: logPath,
                  button: UI.button("Open in Console", target: self, action: #selector(openLog)),
                  mono: true)
        buttonRow(trouble, title: "Copy diagnostics",
                  subtitle: "Versions, setup state and the last 50 log lines, ready to paste to IT.",
                  button: UI.button("Copy", target: self, action: #selector(copyDiagnostics)))

        // ----- remove -----
        let uninstall = UI.button("Uninstall…", target: self, action: #selector(uninstallApp))
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        uninstall.attributedTitle = NSAttributedString(string: "Uninstall…", attributes: [
            .foregroundColor: NSColor.systemRed,
            .font: NSFont.systemFont(ofSize: 13),
            .paragraphStyle: centered,
        ])
        buttonRow(removal, title: "Uninstall Orbix Connect",
                  subtitle: "Removes the helper, every profile and password, and the app itself. openconnect stays.",
                  button: uninstall)

        // ----- stack them -----
        var y: CGFloat = 20
        for (title, group) in [("Setup", setup), ("Troubleshooting", trouble), ("Remove", removal)] {
            let header = UI.header(title)
            header.setFrameOrigin(NSPoint(x: 24, y: y))
            addSubview(header)
            y += header.frame.height + 6
            group.setFrameOrigin(NSPoint(x: 20, y: y))
            addSubview(group)
            y += group.frame.height + 16
        }
        status.frame = NSRect(x: 24, y: y - 6, width: AdvancedPane.groupWidth - 8, height: 16)
        addSubview(status)
        contentHeight = y + 16
    }

    private func buttonRow(_ group: GroupBox, title: String, subtitle: String,
                           button: NSButton, mono: Bool = false) {
        let row = group.addRow(height: 52)
        UI.center(button, in: row, x: group.rowWidth - 12 - button.frame.width)
        button.autoresizingMask = [.minXMargin]
        let labels = UI.titled(row, title: title, subtitle: subtitle, x: 12,
                               width: group.rowWidth - 36 - button.frame.width)
        stretch(labels)
        if mono { labels.1?.font = .monospacedSystemFont(ofSize: 11, weight: .regular) }
    }

    private func stretch(_ labels: (NSTextField, NSTextField?)) {
        labels.0.autoresizingMask = [.width]
        labels.1?.autoresizingMask = [.width]
    }

    override func layoutPane() {
        let width = bounds.width - 40
        setup.setWidth(width)
        trouble.setWidth(width)
        removal.setWidth(width)
        status.frame.size.width = width - 8
    }

    override func refresh() {
        Setup.recheckOpenconnect()
        if let path = Setup.openconnectPath {
            openconnectVersion = Self.version(of: path)
            openconnectDetail?.stringValue = path + (openconnectVersion.map { " · \($0)" } ?? "")
            openconnectPill.setTitle("Found")
            openconnectPill.tint = .systemGreen
        } else {
            openconnectVersion = nil
            openconnectDetail?.stringValue = "Not installed. In Terminal: brew install openconnect"
            openconnectPill.setTitle("Missing")
            openconnectPill.tint = .systemOrange
        }
        let installed = Setup.helperInstalled
        helperPill.setTitle(installed ? "Installed" : "Missing")
        helperPill.tint = installed ? .systemGreen : .systemOrange

        UI.center(openconnectPill, in: openconnectRow,
                  x: openconnectRow.frame.width - 12 - openconnectPill.frame.width)
        UI.center(helperPill, in: helperRow, x: helperRow.frame.width - 12 - helperPill.frame.width)
        say("")
    }

    private static func version(of path: String) -> String? {
        let output = Shell.run(path, ["--version"]).output
        guard let line = output.components(separatedBy: .newlines)
                .first(where: { $0.contains("version") }),
              let range = line.range(of: "version ") else { return nil }
        return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    private func say(_ text: String, color: NSColor = .secondaryLabelColor) {
        status.stringValue = text
        status.textColor = color
    }

    // MARK: actions

    @objc private func checkSetup() {
        Setup.recheckOpenconnect()
        let ready = Setup.ensureReady()
        refresh()
        say(ready ? "Everything is in place." : "Setup is not finished yet.",
            color: ready ? .secondaryLabelColor : .systemOrange)
    }

    @objc private func openLog() {
        let path = VPNController.shared.logPath
        guard FileManager.default.fileExists(atPath: path) else {
            say("There is no log yet. It appears after the first connect.")
            return
        }
        Shell.run("/usr/bin/open", ["-a", "Console", path])
    }

    @objc private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnostics(), forType: .string)
        say("Diagnostics copied. Paste them into your message to IT.")
    }

    @objc private func uninstallApp() {
        Setup.uninstall()
        refresh()          // only reached if the user cancelled
    }

    private func diagnostics() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        let vpn = VPNController.shared
        let active = ProfileStore.active

        var lines = [
            "Orbix Connect \(version) (\(build)), \(arch)",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "openconnect: \(Setup.openconnectPath ?? "not found")"
                + (openconnectVersion.map { " \($0)" } ?? ""),
            "Helper installed: \(Setup.helperInstalled ? "yes" : "no")",
            "State: \(vpn.state)",
            "Last failure: \(vpn.failure ?? "none")",
            "VPN types openconnect knows: "
                + Setup.supportedTypes.map { $0.rawValue }.sorted().joined(separator: ", "),
            "Profile: \(active?.name ?? "none")",
            "VPN type: \(active.map { $0.vpnType.label + " (" + $0.vpnType.rawValue + ")" } ?? "n/a")",
            "Address: \(active?.portal ?? "none")",
            "Group: \(active.map { $0.authGroup.isEmpty ? "none" : $0.authGroup } ?? "n/a")",
            "Device check: \(active.map { $0.resolvedDeviceCheckScript.isEmpty ? "off" : $0.resolvedDeviceCheckScript } ?? "n/a")",
            "Certificate file: \(active.map { $0.clientCert.isEmpty ? "none" : "yes" } ?? "n/a")",
            "Gateway direct: \(active.map { $0.gatewayDirect ? "yes" : "no" } ?? "n/a")",
            "Server certificate pinned: \(active.map { $0.serverCert.isEmpty ? "no" : "yes" } ?? "n/a")",
            "Reconnect: \(AppSettings.autoReconnect ? "on" : "off"), "
                + "connect at launch: \(AppSettings.connectAtLaunch ? "on" : "off")",
            "",
            "--- last 50 lines of \((vpn.logPath as NSString).abbreviatingWithTildeInPath) ---",
        ]
        let log = (try? String(contentsOfFile: vpn.logPath, encoding: .utf8)) ?? "(no log)"
        lines += log.components(separatedBy: .newlines).suffix(50)
        return lines.joined(separator: "\n")
    }
}
