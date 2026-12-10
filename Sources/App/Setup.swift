import Cocoa

/// First-run setup. openconnect needs root to build the tunnel, so the app
/// installs a small root-owned helper plus a sudoers rule naming only that one
/// file. This used to be install.sh; doing it here means a user can drag the
/// app in, open it, and go — macOS asks for their login password once.
enum Setup {

    static let runnerPath  = "/usr/local/libexec/orbix-connect-runner.sh"
    static let sudoersPath = "/etc/sudoers.d/orbix-connect"

    // MARK: - openconnect

    private static let searchPaths = [
        "/opt/homebrew/bin/openconnect",   // Homebrew, Apple silicon
        "/usr/local/bin/openconnect",      // Homebrew, Intel
        "/opt/local/bin/openconnect",      // MacPorts
        "/usr/bin/openconnect",
    ]

    /// Cached because rebuildMenu() asks for this every few seconds.
    private static var cached: String??

    static var openconnectPath: String? {
        if let cached = cached { return cached }
        let found = searchPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
        cached = found
        return found
    }

    static func recheckOpenconnect() { cached = nil; cachedTypes = nil }

    // MARK: - which VPN types this openconnect knows

    private static var cachedTypes: Set<VPNType>?

    /// Asks `openconnect --help` once. Older builds (before 8.x / 9.x) lack
    /// some of the protocols, and a type the binary does not know fails at
    /// connect time with a message nobody can act on, so the app checks first.
    /// Empty when openconnect is missing; everything when the help text could
    /// not be read, so a quirk here never blocks a connect.
    static var supportedTypes: Set<VPNType> {
        if let cached = cachedTypes { return cached }
        guard let path = openconnectPath else { return [] }
        let help = Shell.run(path, ["--help"]).output
        var found = Set<VPNType>()
        guard help.contains("--protocol") else {
            found = Set(VPNType.allCases)
            cachedTypes = found
            return found
        }
        // The help lists each protocol as its own word, e.g. "  gp  ...".
        for type in VPNType.allCases {
            let pattern = "(^|[^A-Za-z0-9_-])" + type.rawValue + "([^A-Za-z0-9_-]|$)"
            if help.range(of: pattern, options: .regularExpression) != nil {
                found.insert(type)
            }
        }
        if found.isEmpty { found = Set(VPNType.allCases) }
        cachedTypes = found
        return found
    }

    static func supports(_ type: VPNType) -> Bool { supportedTypes.contains(type) }

    // MARK: - updating openconnect

    private static var brewPath: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// The installed openconnect does not know this VPN type. Offer to update
    /// it through Homebrew right here, so nobody has to open Terminal.
    static func offerUpdate(for type: VPNType, completion: @escaping (Bool) -> Void) {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(type.label) needs a newer VPN engine"
        guard let brew = brewPath else {
            alert.informativeText = """
                The copy of openconnect on this Mac is too old for \(type.label). \
                Install a newer one, then try again. If you use Homebrew, open Terminal and run:

                    brew upgrade openconnect
                """
            alert.addButton(withTitle: "Copy Command")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("brew upgrade openconnect", forType: .string)
            }
            completion(false)
            return
        }
        alert.informativeText = """
            The copy of openconnect on this Mac is too old for \(type.label). \
            Orbix Connect can update it for you with Homebrew. This takes about a minute \
            and needs an internet connection.
            """
        alert.addButton(withTitle: "Update Now")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { completion(false); return }

        Shell.notify("Updating openconnect… this takes about a minute.")
        DispatchQueue.global(qos: .userInitiated).async {
            let update = Shell.run(brew, ["update", "--quiet"])
            let upgrade = Shell.run(brew, ["upgrade", "openconnect"])
            let ok = upgrade.ok || upgrade.output.contains("already installed")
            DispatchQueue.main.async {
                recheckOpenconnect()
                if ok && supports(type) {
                    Shell.notify("openconnect is up to date.")
                    completion(true)
                } else {
                    report("The update did not finish.",
                           "Homebrew said:\n\n" + String((update.output + upgrade.output).suffix(600))
                           + "\n\nYou can run `brew upgrade openconnect` in Terminal instead.")
                    completion(false)
                }
            }
        }
    }

    // MARK: - helper

    static var helperInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: runnerPath)
    }

    private static var bundledRunner: String? {
        Bundle.main.path(forResource: "orbix-connect-runner", ofType: "sh")
    }

    /// The installed helper may be older than the one this build ships with.
    private static var helperUpToDate: Bool {
        guard let source = bundledRunner,
              let shipped = FileManager.default.contents(atPath: source),
              let installed = FileManager.default.contents(atPath: runnerPath) else { return false }
        return shipped == installed
    }

    // MARK: - entry point

    /// Called at launch and from the menu. Returns true when the app can connect.
    @discardableResult
    static func ensureReady() -> Bool {
        guard openconnectPath != nil else {
            explainMissingOpenconnect()
            return false
        }
        if helperInstalled && helperUpToDate { return true }
        return installHelper(isUpdate: helperInstalled)
    }

    // MARK: - openconnect missing

    private static func explainMissingOpenconnect() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "openconnect is not installed"
        alert.informativeText = """
            Orbix Connect needs openconnect to talk to your VPN. \
            The easiest way to get it is with Homebrew — open Terminal and run:

                brew install openconnect

            If you don't have Homebrew yet, install it first from brew.sh.

            When it finishes, quit Orbix Connect and open it again. \
            Setup will pick up from there.
            """
        alert.addButton(withTitle: "Copy Install Command")
        alert.addButton(withTitle: "Open brew.sh")
        alert.addButton(withTitle: "Quit Orbix Connect")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("brew install openconnect", forType: .string)
            Shell.notify("Command copied. Run it in Terminal, then quit and reopen Orbix Connect.")
        case .alertSecondButtonReturn:
            if let url = URL(string: "https://brew.sh") { NSWorkspace.shared.open(url) }
        default:
            NSApp.terminate(nil)
        }
    }

    // MARK: - helper install

    private static func installHelper(isUpdate: Bool) -> Bool {
        guard let source = bundledRunner else {
            report("The helper script is missing from the app bundle.",
                   "Rebuild the app with ./build.sh and try again.")
            return false
        }

        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.messageText = isUpdate ? "Update the Orbix Connect helper" : "Finish setting up Orbix Connect"
        alert.informativeText = """
            openconnect has to run as root to create the tunnel. Orbix Connect installs a \
            small root-owned helper at

                \(runnerPath)

            and a sudoers rule that names only that one file, so nothing else gains \
            passwordless root. The tunnel is torn down whenever the app exits.

            macOS will ask for your login password next.
            """
        alert.addButton(withTitle: isUpdate ? "Update" : "Install")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        let rule = "\(NSUserName()) ALL=(root) NOPASSWD: \(runnerPath)"
        let script = [
            "/bin/mkdir -p /usr/local/libexec",
            "/bin/cp '\(source)' '\(runnerPath)'",
            "/usr/sbin/chown root:wheel '\(runnerPath)'",
            "/bin/chmod 755 '\(runnerPath)'",
            "/usr/bin/printf '%s\\n' '\(rule)' > '\(sudoersPath)'",
            "/usr/sbin/chown root:wheel '\(sudoersPath)'",
            "/bin/chmod 440 '\(sudoersPath)'",
            "/usr/sbin/visudo -c -f '\(sudoersPath)' > /dev/null "
                + "|| { /bin/rm -f '\(sudoersPath)'; exit 1; }",
        ].joined(separator: " && ")

        if let failure = runAsRoot(script) {
            if failure != cancelled {
                report("Setup did not finish.", failure)
            }
            return false
        }

        guard helperInstalled else {
            report("Setup did not finish.", "The helper is still missing at \(runnerPath).")
            return false
        }

        guard Shell.run("/usr/bin/sudo", ["-n", runnerPath, "status"]).ok else {
            report("The helper is installed but sudo still wants a password.",
                   "Check \(sudoersPath) — the rule has to name \(runnerPath) exactly.")
            return false
        }

        Shell.notify(isUpdate ? "Helper updated." : "Orbix Connect is ready. Add a profile to connect.")
        return true
    }

    // MARK: - uninstall

    /// Undoes everything the app has ever put on the machine. openconnect is
    /// deliberately left alone: Homebrew put it there, Homebrew can take it away.
    static func uninstall() {
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Remove Orbix Connect and everything it set up?"
        alert.informativeText = """
            Any live tunnel is torn down first. Then this deletes:

            • the helper at \(runnerPath)
            • the sudoers rule at \(sudoersPath)
            • every saved profile, and its password in your Keychain
            • the log at \((VPNController.shared.logPath as NSString).abbreviatingWithTildeInPath)
            • the Launch at login entry, if you turned it on

            openconnect stays. It came from Homebrew, so use
            `brew uninstall openconnect` if you want that gone too.

            This cannot be undone. macOS asks for your password once.
            """

        let trashBox = NSButton(checkboxWithTitle: "Also move Orbix Connect.app to the Trash",
                                target: nil, action: nil)
        trashBox.state = .on
        trashBox.sizeToFit()
        alert.accessoryView = trashBox

        // Cancel first, so Return does not wipe anything by accident.
        alert.addButton(withTitle: "Cancel")
        let remove = alert.addButton(withTitle: "Remove Everything")
        remove.hasDestructiveAction = true

        guard alert.runModal() == .alertSecondButtonReturn else { return }

        VPNController.shared.disconnectSync()
        LoginItem.set(false)

        // things this user owns - no privileges needed
        for profile in ProfileStore.profiles {
            ProfileStore.deletePassword(for: profile)
        }
        if let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            UserDefaults.standard.synchronize()
            Shell.run("/usr/bin/defaults", ["delete", domain])
        }
        try? FileManager.default.removeItem(atPath: VPNController.shared.logPath)

        // root-owned leftovers, one prompt. ";" not "&&" so one miss does not
        // stop the rest.
        let script = [
            "/bin/rm -f '\(runnerPath)'",
            "/bin/rm -f '\(sudoersPath)'",
            "/bin/rm -f /var/run/orbix-connect.oc.pid",
            "/usr/bin/true",
        ].joined(separator: "; ")

        if let failure = runAsRoot(script), failure != cancelled {
            report("Some files could not be removed.",
                   failure + "\n\nEverything else was cleaned up.")
        }

        guard trashBox.state == .on else {
            report("Orbix Connect has been reset.",
                   "The app is still where you left it - open it again and it will "
                   + "set itself up from scratch. Quitting now.")
            NSApp.terminate(nil)
            return
        }

        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, error in
            DispatchQueue.main.async {
                if let error = error {
                    report("The app could not be moved to the Trash.",
                           error.localizedDescription + "\n\nDrag it there yourself. "
                           + "Everything else was removed.")
                }
                NSApp.terminate(nil)
            }
        }
    }

    private static let cancelled = "cancelled"

    /// Runs one shell command as root through the standard macOS auth dialog.
    /// Returns nil on success, otherwise a message worth showing.
    private static func runAsRoot(_ command: String) -> String? {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        guard let script = NSAppleScript(
            source: "do shell script \"\(escaped)\" with administrator privileges") else {
            return "Could not build the setup script."
        }

        var error: NSDictionary?
        script.executeAndReturnError(&error)
        guard let error = error else { return nil }

        let code = error[NSAppleScript.errorNumber] as? Int ?? 0
        if code == -128 { return cancelled }   // the user pressed Cancel
        return (error[NSAppleScript.errorMessage] as? String) ?? "Setup failed (error \(code))."
    }

    private static func report(_ message: String, _ detail: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
