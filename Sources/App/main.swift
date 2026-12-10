import Cocoa
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {

    private var statusItem: NSStatusItem!
    private var refreshTimer: Timer?
    private var signalSources: [DispatchSourceSignal] = []
    private var settingsWindow: SettingsWindowController?

    private let vpn = VPNController.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = buildMainMenu()

        installSignalHandlers()
        Notifier.start(delegate: self)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        rebuildMenu()

        NotificationCenter.default.addObserver(
            forName: ProfileStore.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.rebuildMenu()
            }

        refreshTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            self?.rebuildMenu()
        }

        // Off the launch call so the menu bar item is already up when the
        // setup sheet appears.
        vpn.onStateChange = { [weak self] in self?.rebuildMenu() }
        vpn.promptHandler = { [weak self] prompt, profile, reply in
            self?.askForInput(prompt, profile: profile, reply: reply)
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.vpn.checkAfterWake()
            }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let ready = Setup.ensureReady()
            self.vpn.cleanupOrphans()
            self.rebuildMenu()
            if ready, ProfileStore.profiles.isEmpty {
                self.openSettings()
            } else if ready, AppSettings.connectAtLaunch, ProfileStore.active != nil {
                // give Wi-Fi a moment after login before the first attempt
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self = self, self.vpn.state == .disconnected else { return }
                    self.doConnect()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        vpn.disconnectSync()
    }

    /// Clicking the Dock icon, or opening the app again from Finder while it
    /// runs, brings Settings forward.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    /// Shown only while Settings is open and the app is in the Dock. Accessory
    /// apps have no visible menu bar.
    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Orbix Connect",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        appMenu.addItem(settings)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Orbix Connect",
                        action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Orbix Connect", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        main.addItem(editItem)

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let windowItem = NSMenuItem()
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window

        return main
    }

    /// Accessory apps are rarely frontmost, but show the banner even when we are.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler handler:
                                    @escaping (UNNotificationPresentationOptions) -> Void) {
        handler([.banner])
    }

    // MARK: - teardown on signals

    /// SIGKILL cannot be caught; the root-side watcher in orbix-connect-runner.sh covers that case
    /// by noticing this process disappear. These handlers cover the polite signals.
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP, SIGQUIT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.vpn.disconnectSync()
                exit(0)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - status bar icons

    /// The PDFs are 18 pt artboards drawn on a 24-unit grid, so the globe only
    /// fills ~76% of them and comes out around 13 pt - visibly smaller than its
    /// neighbours, which run 16-17 pt. Drawing the artboard at 22 pt brings the
    /// globe to ~16.7 pt. It is vector, so this is a clean scale, not a blur.
    private static let iconSize = NSSize(width: 22, height: 22)
    private static let disconnectedIcon = loadIcon("VPNDisconnected")
    private static let connectedIcon    = loadIcon("VPNConnected")
    private static let errorIcon        = loadIcon("VPNError")
    private static let spinnerFrames: [NSImage] =
        (0..<12).compactMap { AppDelegate.loadIcon(String(format: "VPNConnecting%02d", $0)) }

    private var spinnerTimer: Timer?
    private var spinnerStep = 0
    private var spinnerReversed = false

    /// Menu bar icons are single-page vector PDFs, so one file stays sharp at
    /// every scale. build.sh is plain swiftc and cannot compile an asset catalog,
    /// so they ship as loose files in Contents/Resources instead.
    private static func loadIcon(_ name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "pdf"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = iconSize
        image.isTemplate = true
        return image
    }

    // MARK: - menu

    private func rebuildMenu() {
        vpn.noticeDroppedTunnel()
        let state = vpn.state
        let active = ProfileStore.active

        updateStatusIcon(for: state)

        let menu = NSMenu()

        // --- status block ---
        switch state {
        case .connected:
            let ip = vpn.currentIP ?? "-"
            menu.addItem(dimmed("Connected - \(ip)"))
            if let active = active { menu.addItem(dimmed("Profile: \(active.name) · \(active.vpnType.label)")) }
            if let exp = vpn.sessionExpiry { menu.addItem(dimmed("Expires: \(exp)")) }
            menu.addItem(.separator())
            menu.addItem(item("Disconnect", #selector(doDisconnect), key: "d"))
        case .connecting:
            if vpn.reconnectAttempt > 0 {
                if let due = vpn.reconnectDue {
                    let secs = max(0, Int(due.timeIntervalSinceNow.rounded()))
                    menu.addItem(dimmed("Reconnecting in \(secs) s  (attempt \(vpn.reconnectAttempt) of 3)"))
                } else {
                    menu.addItem(dimmed("Reconnecting...  (attempt \(vpn.reconnectAttempt) of 3)"))
                }
            } else if waitingForInput {
                menu.addItem(dimmed("Waiting for your answer..."))
            } else {
                menu.addItem(dimmed("Connecting..."))
            }
            menu.addItem(.separator())
            menu.addItem(item("Cancel", #selector(doDisconnect), key: ""))
        case .disconnecting:
            menu.addItem(dimmed("Disconnecting..."))
        case .error:
            menu.addItem(dimmed("Couldn’t connect"))
            if let why = vpn.failure { menu.addItem(dimmed(Self.shorten(why))) }
            menu.addItem(.separator())
            if let active = active {
                menu.addItem(item("Try Again \"\(active.name)\"", #selector(doConnect), key: "c"))
                // one shortcut to the fix, when the log points at one
                switch vpn.lastFailureKind {
                case .wrongType?:
                    menu.addItem(item("Change VPN Type…", #selector(openSettings), key: ""))
                case .signIn?:
                    menu.addItem(item("Change Password…", #selector(openSettings), key: ""))
                case .engineTooOld?:
                    menu.addItem(item("Update openconnect…", #selector(updateEngine), key: ""))
                default:
                    break
                }
            }
            menu.addItem(item("Dismiss", #selector(dismissError), key: ""))
        case .disconnected:
            menu.addItem(dimmed("Not connected"))
            menu.addItem(.separator())
            if let active = active {
                menu.addItem(item("Connect \"\(active.name)\"", #selector(doConnect), key: "c"))
            } else {
                menu.addItem(dimmed("No profile configured"))
            }
        }

        // --- profile switcher ---
        let profiles = ProfileStore.profiles
        if !profiles.isEmpty {
            menu.addItem(.separator())
            let holder = NSMenuItem(title: "Profile", action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            for profile in profiles {
                let entry = NSMenuItem(title: profile.name,
                                       action: #selector(selectProfile(_:)),
                                       keyEquivalent: "")
                entry.attributedTitle = Self.titleWithDetail(profile.name, profile.vpnType.label)
                entry.target = self
                entry.representedObject = profile.id.uuidString
                entry.state = (profile.id == ProfileStore.activeID) ? .on : .off
                submenu.addItem(entry)
            }
            holder.submenu = submenu
            menu.addItem(holder)
        }

        // --- rest ---
        menu.addItem(.separator())
        menu.addItem(item("Settings...", #selector(openSettings), key: ","))
        menu.addItem(item("Open log", #selector(openLog), key: ""))
        Notifier.refresh()   // picked up by the next rebuild, a few seconds later
        if Notifier.access == .denied {
            menu.addItem(dimmed("! Notifications are off for Orbix Connect"))
            menu.addItem(item("Turn On Notifications...", #selector(openNotificationSettings), key: ""))
        }

        if Setup.openconnectPath == nil {
            menu.addItem(dimmed("! openconnect is not installed"))
            menu.addItem(item("Set Up Orbix Connect...", #selector(runSetup), key: ""))
        } else if !vpn.runnerInstalled {
            menu.addItem(dimmed("! Helper is not installed"))
            menu.addItem(item("Set Up Orbix Connect...", #selector(runSetup), key: ""))
        }
        menu.addItem(.separator())
        menu.addItem(item("Quit", #selector(quit), key: "q"))

        statusItem.menu = menu
    }

    // MARK: - status icon

    private func updateStatusIcon(for state: VPNState) {
        guard let button = statusItem.button else { return }
        // "Not connected" is dimmed by the system rather than baked into the
        // file, so it matches every other inactive menu bar item on that macOS.
        button.appearsDisabled = (state == .disconnected)

        switch state {
        case .connecting:
            startSpinner(reversed: false)
            button.setAccessibilityLabel("Orbix Connect: connecting")
        case .disconnecting:
            startSpinner(reversed: true)      // unwinds the other way
            button.setAccessibilityLabel("Orbix Connect: disconnecting")
        case .connected:
            stopSpinner()
            show(Self.connectedIcon, fallbackSymbol: "lock.fill")
            button.setAccessibilityLabel("Orbix Connect: connected")
        case .error:
            stopSpinner()
            show(Self.errorIcon, fallbackSymbol: "exclamationmark.triangle")
            button.setAccessibilityLabel("Orbix Connect: connection failed")
        case .disconnected:
            stopSpinner()
            show(Self.disconnectedIcon, fallbackSymbol: "lock.open")
            button.setAccessibilityLabel("Orbix Connect: not connected")
        }
    }

    private func show(_ icon: NSImage?, fallbackSymbol: String) {
        let image = icon ?? NSImage(systemSymbolName: fallbackSymbol,
                                    accessibilityDescription: "Orbix Connect")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = image == nil ? "VPN" : ""
    }

    private func startSpinner(reversed: Bool) {
        let frames = Self.spinnerFrames
        guard !frames.isEmpty else {
            show(nil, fallbackSymbol: "arrow.triangle.2.circlepath")
            return
        }
        if spinnerTimer != nil && spinnerReversed == reversed { return }

        stopSpinner()
        spinnerReversed = reversed
        spinnerStep = 0
        statusItem.button?.image = frames[0]
        statusItem.button?.title = ""

        // 12 frames x 0.1 s = one turn every 1.2 s; slower under Reduce Motion
        let slow = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let timer = Timer(timeInterval: slow ? 0.35 : 0.1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let step = self.spinnerReversed ? frames.count - 1 : 1
            self.spinnerStep = (self.spinnerStep + step) % frames.count
            self.statusItem.button?.image = frames[self.spinnerStep]
        }
        // .common so it keeps turning while the menu is open
        RunLoop.main.add(timer, forMode: .common)
        spinnerTimer = timer
    }

    private func stopSpinner() {
        spinnerTimer?.invalidate()
        spinnerTimer = nil
    }

    private static func shorten(_ text: String, to limit: Int = 60) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    private func item(_ title: String, _ action: Selector, key: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        return entry
    }

    /// "Office   GlobalProtect": the name, then the VPN type in grey. macOS 13
    /// has no menu item subtitles, so this is the attributed-title version.
    private static func titleWithDetail(_ title: String, _ detail: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [.font: NSFont.menuFont(ofSize: 0)])
        text.append(NSAttributedString(string: "   " + detail, attributes: [
            .font: NSFont.menuFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor]))
        return text
    }

    private func dimmed(_ text: String) -> NSMenuItem {
        let entry = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        entry.attributedTitle = NSAttributedString(
            string: text,
            attributes: [.font: NSFont.menuFont(ofSize: 12),
                         .foregroundColor: NSColor.secondaryLabelColor])
        entry.isEnabled = false
        return entry
    }

    // MARK: - actions

    @objc private func doConnect() {
        guard let profile = ProfileStore.active else { openSettings(); return }
        // an openconnect that predates this VPN type: offer the update first
        if Setup.openconnectPath != nil, !Setup.supports(profile.vpnType) {
            Setup.offerUpdate(for: profile.vpnType) { [weak self] updated in
                if updated { self?.doConnect() } else { self?.rebuildMenu() }
            }
            return
        }
        startConnect(profile)
    }

    /// From the error menu: doConnect offers the update when the type is unknown.
    @objc private func updateEngine() {
        vpn.clearFailure()
        doConnect()
    }

    private func startConnect(_ profile: Profile) {
        vpn.connect(profile: profile) { [weak self] ok in
            guard let self = self else { return }
            self.rebuildMenu()
            guard !ok, self.vpn.failure != nil else { return }
            if self.vpn.lastFailureWasSignIn {
                self.explainSignInFailure(for: profile)
            } else if self.vpn.lastFailureKind == .wrongType {
                self.explainWrongType(for: profile)
            } else if self.vpn.lastFailureWasCertificate {
                if profile.serverCert.isEmpty {
                    self.offerToPinCertificate(for: profile)
                } else {
                    self.warnCertificateChanged(for: profile)
                }
            }
        }
        rebuildMenu()
    }

    /// The portal turned the credentials down. Say what to check, since the
    /// raw log ("HTTP 512", "user input required") means nothing to most people.
    private func explainSignInFailure(for profile: Profile) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        let noun = profile.vpnType.serverNoun
        let groupHint = profile.vpnType.groupLabel.map {
            profile.authGroup.isEmpty
                ? " If IT gave you a \($0.lowercased()) name, add it in the \($0) field."
                : " Check the \($0) field too."
        } ?? ""
        alert.messageText = "The \(noun) didn’t accept the sign-in for “\(profile.username)”"
        alert.informativeText = """
            Check the username and password in Settings › Profiles. Some systems want \
            the username as DOMAIN\\name or name@company.com rather than just the name.\(groupHint)

            If the same details work on the \(noun)’s web page, the account may not be \
            enabled for VPN, or this may be the wrong VPN type for the address. \
            Your IT team can tell: send them the diagnostics from Settings › Advanced.
            """
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn { openSettings() }
    }

    /// The server answered, but not like this kind of VPN. Nine times out of
    /// ten the address belongs to another vendor's system.
    private func explainWrongType(for profile: Profile) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(profile.portal) doesn’t answer like a \(profile.vpnType.label) VPN"
        alert.informativeText = """
            The address is reachable, but it isn’t talking \(profile.vpnType.label)’s language. \
            Usually that means “\(profile.name)” has the wrong VPN type.

            Check which VPN app your IT team would normally have you install, and pick \
            that type in Settings › Profiles. The (i) next to the VPN type lists them.
            """
        alert.addButton(withTitle: "Change VPN Type…")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn { openSettings() }
    }

    /// The profile has a pin and the portal now shows a different certificate.
    /// That is either a renewal or an interception, and only IT can say which,
    /// so this never swaps the pin silently.
    private func warnCertificateChanged(for profile: Profile) {
        guard let newPin = vpn.untrustedCertPin, newPin != profile.serverCert else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "\(profile.portal) is showing a different certificate"
        alert.informativeText = """
            Orbix Connect stopped because the portal’s certificate no longer matches \
            the one you trusted for “\(profile.name)”. That happens when IT renews the \
            certificate, and it is also exactly what an intercepted connection looks like.

            Trusted before:
            \(profile.serverCert)

            Showing now:
            \(newPin)

            Ask your IT team whether the certificate was changed before you trust the new one.
            """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Copy New Fingerprint")
        alert.addButton(withTitle: "Trust New Certificate")

        switch alert.runModal() {
        case .alertSecondButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(newPin, forType: .string)
        case .alertThirdButtonReturn:
            var updated = profile
            updated.serverCert = newPin
            ProfileStore.upsert(updated)
            vpn.connect(profile: updated) { [weak self] _ in self?.rebuildMenu() }
            rebuildMenu()
        default:
            break
        }
    }

    /// Portals often serve a certificate from a private CA. openconnect refuses
    /// it, and prints the pin it would accept instead. Rather than trusting that
    /// silently, show the user the fingerprint and let them decide once.
    private func offerToPinCertificate(for profile: Profile) {
        guard profile.serverCert.isEmpty, let pin = vpn.untrustedCertPin else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(profile.portal) has an untrusted certificate"
        alert.informativeText = """
            The portal presented a certificate that does not trace back to an \
            authority your Mac knows. That is ordinary for a company portal using \
            its own CA - and it is also what an intercepted connection looks like.

            Continue only if this fingerprint is the one your IT team published:

            \(pin)

            Orbix Connect will then accept this exact certificate for this profile and \
            refuse to connect if it ever changes. You can clear it later in Settings.
            """
        alert.addButton(withTitle: "Trust and Connect")
        alert.addButton(withTitle: "Copy Fingerprint")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            var updated = profile
            updated.serverCert = pin
            ProfileStore.upsert(updated)
            vpn.connect(profile: updated) { [weak self] _ in self?.rebuildMenu() }
            rebuildMenu()
        case .alertSecondButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(pin, forType: .string)
            Shell.notify("Fingerprint copied. Check it, then connect again.")
        default:
            break
        }
    }

    // MARK: - questions from the VPN

    /// True while a code or pass phrase dialog is up, for the menu.
    private var waitingForInput = false

    /// openconnect stopped to ask for something only the user has: a one-time
    /// code, or the password of the certificate file. The question is shown as
    /// the VPN phrased it, since "Enter your FortiToken code" tells people
    /// exactly which app to open.
    private func askForInput(_ prompt: VPNController.Prompt, profile: Profile,
                             reply: @escaping (String?) -> Void) {
        waitingForInput = true
        rebuildMenu()
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        let field: NSTextField
        switch prompt.kind {
        case .code:
            alert.messageText = "“\(profile.name)” needs a verification code"
            alert.informativeText = """
                Open the authenticator app on your phone, or check for a text message, \
                and type the code it shows. The code changes every time, so it isn’t saved.

                Your VPN says: “\(prompt.question)”
                """
            field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.font = .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
            field.placeholderString = "Code"
        case .password:
            alert.messageText = "“\(profile.name)” is asking for another password"
            alert.informativeText = """
                Some VPNs ask for a second password after the first one: a one-time code \
                from an authenticator app, a token, or a PIN from IT. Type what it asks for. \
                It isn’t saved.

                Your VPN says: “\(prompt.question)”
                """
            field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
            field.placeholderString = "Password or code"
        case .certPassphrase:
            alert.messageText = "Password for the certificate file"
            alert.informativeText = """
                The certificate file for “\(profile.name)” is locked with a password, \
                which IT usually sends separately. It is kept in your Keychain after this.

                Your VPN says: “\(prompt.question)”
                """
            field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 22))
            field.placeholderString = "Password"
        }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let answer = alert.runModal() == .alertFirstButtonReturn
            ? field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        waitingForInput = false
        rebuildMenu()
        reply(answer)
    }

    @objc private func dismissError() {
        vpn.clearFailure()
        rebuildMenu()
    }

    @objc private func doDisconnect() {
        vpn.disconnect { [weak self] in self?.rebuildMenu() }
        rebuildMenu()   // show the disconnecting state right away
    }

    @objc private func selectProfile(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let id = UUID(uuidString: raw) else { return }

        let switching = vpn.state == .connected || vpn.state == .connecting
        ProfileStore.activeID = id

        if switching {
            // tear the old tunnel down first, then bring the new profile up
            vpn.disconnect { [weak self] in
                guard let self = self, let profile = ProfileStore.active else { return }
                self.vpn.connect(profile: profile) { _ in self.rebuildMenu() }
            }
        }
        rebuildMenu()
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController()
        }
        settingsWindow?.reload()
        // In the Dock and ⌘-Tab while Settings is open, like any other app.
        // SettingsWindowController.windowWillClose puts it back.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func openNotificationSettings() {
        Notifier.openSettings()
    }

    @objc private func runSetup() {
        Setup.recheckOpenconnect()
        Setup.ensureReady()
        rebuildMenu()
    }

    @objc private func openLog() {
        Shell.run("/usr/bin/open", ["-a", "Console", vpn.logPath])
    }

    @objc private func quit() {
        vpn.disconnectSync()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
