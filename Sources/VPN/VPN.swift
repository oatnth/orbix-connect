import Foundation

enum VPNState {
    case disconnected
    case connecting
    case connected
    case disconnecting
    case error
}

final class VPNController {
    static let shared = VPNController()
    private init() {}

    static let runnerPath = Setup.runnerPath
    /// Matches our openconnect whichever protocol it was started with.
    static let procMatch = "openconnect --protocol="

    let logPath = (("~/Library/Logs/Orbix Connect.log") as NSString).expandingTildeInPath

    private var isConnecting = false
    private var isDisconnecting = false

    /// Why the last attempt failed, or why a live tunnel went away by itself.
    /// Drives the error icon; cleared by the next connect, disconnect or dismiss.
    private(set) var failure: String?

    /// True from a successful connect until the user disconnects, so a tunnel
    /// that disappears in between can be reported instead of passing silently.
    private var expectingTunnel = false

    /// Set when the user presses Cancel while a connect is still polling.
    private var cancelRequested = false

    /// Something openconnect is waiting on that only the user can supply: a
    /// one-time code from their phone, or the pass phrase of a certificate
    /// file. The question is openconnect's own text, as the server phrased it.
    struct Prompt {
        enum Kind { case code, password, certPassphrase }
        let kind: Kind
        let question: String
    }

    /// The AppDelegate hooks this to put the question on screen. Called on the
    /// main thread; the reply (nil = the user cancelled) goes back through
    /// the closure, from any thread.
    var promptHandler: ((Prompt, Profile, @escaping (String?) -> Void) -> Void)?

    /// A verdict reached while the attempt was still running (an untrusted
    /// certificate, a repeated password prompt), which the log alone would
    /// not show once the process has been stopped.
    private var forcedDiagnosis: (kind: FailureKind, message: String)?

    /// Automatic reconnect after a tunnel dies on its own. Attempt number while
    /// a retry is pending or running, 0 otherwise. Waits grow 5 s, 15 s, 45 s.
    private(set) var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?
    private let reconnectDelays: [TimeInterval] = [5, 15, 45]

    /// Seconds until the pending retry fires, for the menu.
    private(set) var reconnectDue: Date?

    /// The AppDelegate hooks this to refresh the menu when something changes
    /// off the regular timer.
    var onStateChange: (() -> Void)?

    // MARK: - status

    /// openconnect is running. That alone does not mean the tunnel is up: it
    /// is also running while it negotiates TLS, logs in, and - with an
    /// untrusted certificate - in the second before it gives up.
    var processAlive: Bool {
        Shell.run("/usr/bin/pgrep", ["-f", VPNController.procMatch]).ok
    }

    /// The tunnel is actually up: openconnect is running and has logged the
    /// address it was given. The log is truncated at every connect, so a line
    /// from an earlier session cannot count.
    var isConnected: Bool {
        guard processAlive,
              let log = try? String(contentsOfFile: logPath, encoding: .utf8) else { return false }
        return log.contains("Configured as ") || log.contains("Connected as ")
    }

    var state: VPNState {
        if isDisconnecting { return .disconnecting }
        if isConnected { return .connected }
        if isConnecting || reconnectAttempt > 0 { return .connecting }
        return failure == nil ? .disconnected : .error
    }

    func clearFailure() { failure = nil }

    /// Called on every menu refresh. A tunnel that was up and is now gone
    /// without the user asking (session expired, network dropped, openconnect
    /// died) becomes an error rather than a quiet return to "disconnected".
    func noticeDroppedTunnel() {
        guard expectingTunnel, !isConnecting, !isDisconnecting, !isConnected,
              reconnectAttempt == 0 else { return }
        expectingTunnel = false
        let reason = lastError ?? "The VPN connection dropped"

        if AppSettings.autoReconnect, let profile = ProfileStore.active {
            Shell.notify("\(reason). Reconnecting…")
            scheduleReconnect(profile: profile, attempt: 1)
        } else {
            fail(reason)
        }
    }

    /// Retries stay quiet; only the final verdict gets a banner.
    private func fail(_ reason: String) {
        failure = reason
        if reconnectAttempt == 0 { Shell.notify(reason) }
    }

    // MARK: - reconnect

    private func scheduleReconnect(profile: Profile, attempt: Int) {
        reconnectAttempt = attempt
        let delay = reconnectDelays[min(attempt, reconnectDelays.count) - 1]
        reconnectDue = Date().addingTimeInterval(delay)
        onStateChange?()

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.reconnectAttempt == attempt else { return }
            self.reconnectDue = nil
            self.connect(profile: profile) { ok in
                guard self.reconnectAttempt == attempt else { return }   // cancelled meanwhile
                if ok {
                    self.reconnectAttempt = 0
                } else if attempt < self.reconnectDelays.count, !self.lastFailureWasSignIn {
                    self.scheduleReconnect(profile: profile, attempt: attempt + 1)
                    return
                } else if self.lastFailureWasSignIn {
                    // the password stopped working (expired, changed): stop at once
                    self.reconnectAttempt = 0
                    self.fail(self.lastError ?? "The portal did not accept the sign-in")
                } else {
                    self.reconnectAttempt = 0
                    self.fail("Could not reconnect after \(attempt) attempts — "
                              + (self.lastError ?? "see the log"))
                }
                self.onStateChange?()
            }
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Stops a pending or running reconnect. The user's Cancel / Disconnect
    /// and a manual Connect all go through here.
    func cancelReconnect() {
        reconnectWork?.cancel()
        reconnectWork = nil
        reconnectAttempt = 0
        reconnectDue = nil
    }

    /// Wake from sleep: the old tunnel is very likely dead even if openconnect
    /// is still running, so look again soon, before the 4 s timer would.
    func checkAfterWake() {
        guard expectingTunnel else { return }
        for delay in [3.0, 12.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.noticeDroppedTunnel()
                self?.onStateChange?()
            }
        }
    }

    var runnerInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: VPNController.runnerPath)
    }

    private func lastMatch(_ needle: String) -> String? {
        guard let log = try? String(contentsOfFile: logPath, encoding: .utf8) else { return nil }
        var found: String?
        for line in log.components(separatedBy: .newlines) {
            if let r = line.range(of: needle) {
                found = String(line[r.upperBound...])
            }
        }
        return found
    }

    var currentIP: String? {
        guard let rest = lastMatch("Configured as ") else { return nil }
        return rest.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces)
    }

    var sessionExpiry: String? {
        lastMatch("Session authentication will expire at ")?
            .trimmingCharacters(in: .whitespaces)
    }

    /// When verification fails openconnect prints the pin it would have accepted.
    /// Empty unless the last attempt hit an untrusted certificate.
    var untrustedCertPin: String? {
        guard let log = try? String(contentsOfFile: logPath, encoding: .utf8) else { return nil }
        var pin: String?
        for line in log.components(separatedBy: .newlines) {
            guard let range = line.range(of: "pin-sha256:") else { continue }
            pin = String(line[range.lowerBound...]).trimmingCharacters(in: .whitespaces)
        }
        return pin
    }

    enum FailureKind { case signIn, certificate, unreachable, wrongType, engineTooOld, other }

    /// What kind of trouble the last attempt ran into, for the menu's offer of
    /// a fix ("Change VPN Type…", "Change Password…").
    var lastFailureKind: FailureKind? { diagnosis?.kind }

    /// What went wrong in the last attempt, in words a person can act on.
    var lastError: String? { diagnosis?.message }

    /// The portal refused the credentials. Retrying with the same password
    /// cannot help and can lock the account, so reconnect stops on this.
    var lastFailureWasSignIn: Bool { diagnosis?.kind == .signIn }

    var lastFailureWasCertificate: Bool { diagnosis?.kind == .certificate }

    private var diagnosis: (kind: FailureKind, message: String)? {
        if let forced = forcedDiagnosis { return forced }
        guard let log = try? String(contentsOfFile: logPath, encoding: .utf8) else { return nil }
        return Self.diagnose(log, type: ProfileStore.active?.vpnType ?? .gp)
    }

    /// Reads openconnect's log for the reason. Order matters: with a pinned
    /// certificate openconnect still prints "certificate verify failed" before
    /// carrying on, so that line only counts if TLS never got through.
    static func diagnose(_ log: String, type: VPNType) -> (kind: FailureKind, message: String)? {
        func has(_ text: String) -> Bool { log.localizedCaseInsensitiveContains(text) }
        let noun = type.serverNoun

        // openconnect ends almost every failed attempt with "Failed to complete
        // authentication", so that line says nothing on its own. What matters is
        // whether TLS got through: before it, it is the network or the
        // certificate; after it, it is the sign-in.
        let tlsUp = has("Connected to HTTPS")

        if !tlsUp {
            if has("Cannot resolve") || has("getaddrinfo") || has("nodename nor servname") {
                return (.unreachable, "Can’t find the \(noun) — check the address and your internet connection")
            }
            if has("certificate verify failed") || has("failed verification") || has("Error in the certificate") {
                return (.certificate, "The \(noun)’s certificate was not accepted")
            }
            if has("Can't assign requested address") || has("Can’t assign requested address") {
                return (.unreachable, "A leftover route from an earlier session was in the way — try again")
            }
            if has("Failed to connect") || has("Connection refused") || has("timed out") {
                return (.unreachable, "Couldn’t reach the \(noun) — check your internet connection")
            }
        } else if has("Unexpected 404") || has("Unexpected 400") || has("Failed to parse")
                    || has("Unknown response") || has("Unexpected response")
                    || has("Failed to obtain WebVPN cookie") || has("not a valid") {
            // the server answered, but not the way this protocol expects: it
            // is almost always some other vendor's VPN
            return (.wrongType, "This address doesn’t answer like a \(type.label) VPN — check the VPN type")
        } else if has("Failed to complete authentication") || has("User input required in non-interactive mode")
                    || has("Login failed") || has("Invalid username or password")
                    || has("authentication failed") {
            return (.signIn, "The \(noun) did not accept the sign-in — check the username and password")
        }
        let words = ["fail", "error", "unable", "denied"]
        let line = log.components(separatedBy: .newlines).reversed().first { line in
            words.contains { line.localizedCaseInsensitiveContains($0) }
        }
        return line.map { (.other, $0.trimmingCharacters(in: .whitespaces)) }
    }

    // MARK: - connect / disconnect

    func connect(profile: Profile, completion: @escaping (Bool) -> Void) {
        if reconnectWork != nil, reconnectDue != nil { cancelReconnect() }   // user beat the timer
        failure = nil
        forcedDiagnosis = nil
        guard Setup.openconnectPath != nil else {
            fail("openconnect is not installed — choose Set Up Orbix Connect…")
            completion(false)
            return
        }
        guard runnerInstalled else {
            fail("Setup is not finished — choose Set Up Orbix Connect…")
            completion(false)
            return
        }
        guard profile.isUsable else {
            fail("Profile is incomplete — check Settings")
            completion(false)
            return
        }
        guard Setup.supports(profile.vpnType) else {
            forcedDiagnosis = (.engineTooOld, "\(profile.vpnType.label) needs a newer VPN engine")
            fail("\(profile.vpnType.label) needs a newer VPN engine on this Mac")
            completion(false)
            return
        }
        guard let password = ProfileStore.password(for: profile) else {
            fail("No password saved for “\(profile.name)”")
            completion(false)
            return
        }
        let deviceCheck = profile.resolvedDeviceCheckScript
        if !deviceCheck.isEmpty, !FileManager.default.isReadableFile(atPath: deviceCheck) {
            fail("The device-check script is missing: \(deviceCheck)")
            completion(false)
            return
        }
        if !profile.clientCert.isEmpty, !FileManager.default.isReadableFile(atPath: profile.clientCert) {
            fail("The certificate file is missing: \((profile.clientCert as NSString).lastPathComponent)")
            completion(false)
            return
        }

        isConnecting = true
        cancelRequested = false
        DispatchQueue.global(qos: .userInitiated).async {
            _ = FileManager.default.createFile(atPath: self.logPath, contents: nil)

            let args = ["-n", VPNController.runnerPath, "start",
                        String(ProcessInfo.processInfo.processIdentifier),
                        profile.vpnType.rawValue,
                        Profile.clean(profile.portal),
                        Profile.clean(profile.username),
                        deviceCheck,
                        self.logPath,
                        profile.serverCert,
                        Profile.clean(profile.authGroup),
                        profile.gatewayDirect && profile.vpnType.hasGatewayOption ? "1" : "0",
                        Profile.clean(profile.clientCert)]

            let result = Shell.run("/usr/bin/sudo", args, stdin: password)
            if !result.ok {
                DispatchQueue.main.async {
                    self.isConnecting = false
                    let why = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.fail(why.isEmpty ? "Helper refused to start (check sudoers)" : "Helper refused: \(why)")
                    completion(false)
                }
                return
            }

            // Wait for the tunnel itself, not just the process. If openconnect
            // exits (bad password, unreachable server) stop waiting at once.
            // If it stops to ask something, answer it - from the Keychain or
            // from the user - and keep waiting.
            var connected = false
            var exited = false
            var deadline = Date().addingTimeInterval(30)
            var answeredUpTo = 0          // log length when the last answer went in
            var candidate: String?        // a prompt seen once; it counts when seen twice
            while Date() < deadline {
                Thread.sleep(forTimeInterval: 1.0)
                if self.cancelRequested { break }
                if self.isConnected { connected = true; break }
                if !self.processAlive { exited = true; break }

                guard let prompt = self.pendingPrompt(after: answeredUpTo) else { candidate = nil; continue }
                guard prompt.text == candidate else { candidate = prompt.text; continue }
                candidate = nil

                switch Self.classify(prompt.text) {
                case .untrustedCertificate:
                    // the pin is already in the log; the usual certificate flow takes over
                    self.disconnectSync()
                    self.forcedDiagnosis = (.certificate,
                        "The \(profile.vpnType.serverNoun)’s certificate was not accepted")
                    exited = true
                case .passwordAgain:
                    // A second "Password:" after a refusal in the log is a wrong
                    // password: stop, rather than lock the account. Without a
                    // refusal it is a second factor the server calls a password.
                    let log = (try? String(contentsOfFile: self.logPath, encoding: .utf8)) ?? ""
                    if Self.diagnose(log, type: profile.vpnType)?.kind == .signIn {
                        self.disconnectSync()
                        self.forcedDiagnosis = (.signIn,
                            "The \(profile.vpnType.serverNoun) did not accept the sign-in — check the username and password")
                        exited = true
                    } else if let typed = self.askUser(Prompt(kind: .password, question: prompt.text),
                                                       profile: profile) {
                        self.answer(typed)
                    } else {
                        self.cancelRequested = true
                        self.disconnectSync()
                    }
                case .certPassphrase:
                    if let saved = ProfileStore.certPassphrase(for: profile) {
                        self.answer(saved)
                    } else if let typed = self.askUser(Prompt(kind: .certPassphrase, question: prompt.text),
                                                       profile: profile) {
                        ProfileStore.setCertPassphrase(typed, for: profile)
                        self.answer(typed)
                    } else {
                        self.cancelRequested = true
                        self.disconnectSync()
                    }
                case .question:
                    if let typed = self.askUser(Prompt(kind: .code, question: prompt.text), profile: profile) {
                        self.answer(typed)
                    } else {
                        self.cancelRequested = true
                        self.disconnectSync()
                    }
                }
                if exited || self.cancelRequested { break }
                answeredUpTo = prompt.end
                deadline = Date().addingTimeInterval(45)
            }
            // still negotiating after the deadline: don't leave a half-open session behind
            let timedOut = !connected && !exited && !self.cancelRequested
            if timedOut { self.disconnectSync() }

            DispatchQueue.main.async {
                self.isConnecting = false
                if self.cancelRequested {
                    self.cancelRequested = false
                    completion(false)          // the user asked; not a failure
                    return
                }
                if connected {
                    self.expectingTunnel = true
                    Shell.notify("Connected to \(profile.name)")
                } else {
                    self.fail(self.lastError ?? (timedOut
                        ? "No tunnel after 30 seconds — see the log"
                        : "openconnect stopped — see the log"))
                }
                completion(connected)
            }
        }
    }

    // MARK: - questions from openconnect

    /// The last line of the log when it has no line break yet: openconnect
    /// printed a question and is waiting on stdin. Only text written after
    /// `after` counts, so an answered question is not read twice.
    private func pendingPrompt(after: Int) -> (text: String, end: Int)? {
        guard let data = FileManager.default.contents(atPath: logPath),
              data.count > after, data.last != UInt8(ascii: "\n") else { return nil }
        let tail = data.lastIndex(of: UInt8(ascii: "\n")).map { data[($0 + 1)...] } ?? data[...]
        let text = String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (text, data.count)
    }

    enum PromptKind { case untrustedCertificate, passwordAgain, certPassphrase, question }

    /// What openconnect is asking for. The first password went in through the
    /// pipe without a prompt, so a bare "Password:" means it was refused.
    /// "Second Password:" or "Token code:" is something else and goes to the user.
    static func classify(_ prompt: String) -> PromptKind {
        let lower = prompt.lowercased()
        if lower.contains("'yes' to accept") || lower.contains("accept it anyway")
            || (lower.contains("certificate") && lower.contains("(yes/no)")) {
            return .untrustedCertificate
        }
        if lower.contains("pass phrase") || lower.contains("passphrase") || lower.contains("pkcs") {
            return .certPassphrase
        }
        if lower.hasPrefix("password") { return .passwordAgain }
        return .question
    }

    private func answer(_ reply: String) {
        Shell.run("/usr/bin/sudo", ["-n", VPNController.runnerPath, "answer"], stdin: reply)
    }

    /// Puts the question to the user on the main thread and waits here, on
    /// the connect thread, for the reply.
    private func askUser(_ prompt: Prompt, profile: Profile) -> String? {
        guard let handler = promptHandler else { return nil }
        let done = DispatchSemaphore(value: 0)
        var reply: String?
        DispatchQueue.main.async {
            self.onStateChange?()
            handler(prompt, profile) { text in
                reply = text
                done.signal()
            }
        }
        done.wait()
        return reply
    }

    func disconnect(completion: (() -> Void)? = nil) {
        cancelReconnect()
        isDisconnecting = true
        expectingTunnel = false
        failure = nil
        if isConnecting { cancelRequested = true }
        DispatchQueue.global(qos: .userInitiated).async {
            self.disconnectSync()
            DispatchQueue.main.async {
                self.isDisconnecting = false
                Shell.notify("Disconnected")
                completion?()
            }
        }
    }

    /// Blocking teardown. Safe to call from applicationWillTerminate or a signal handler.
    func disconnectSync() {
        expectingTunnel = false
        guard runnerInstalled else { return }
        Shell.run("/usr/bin/sudo", ["-n", VPNController.runnerPath, "stop"])
    }

    /// Called at launch: any live tunnel belongs to a previous run, so tear it down.
    func cleanupOrphans() {
        guard runnerInstalled, processAlive else { return }
        disconnectSync()
        Shell.notify("Cleaned up a leftover session from a previous run")
    }
}
