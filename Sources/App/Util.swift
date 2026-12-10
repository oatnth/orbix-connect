import Cocoa
import UserNotifications

struct ShellResult {
    let status: Int32
    let output: String
    var ok: Bool { status == 0 }
}

enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String], stdin: String? = nil) -> ShellResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        var inPipe: Pipe?
        if stdin != nil {
            inPipe = Pipe()
            proc.standardInput = inPipe
        }

        do {
            try proc.run()
        } catch {
            return ShellResult(status: -1, output: "cannot launch \(path)")
        }

        if let text = stdin, let pipe = inPipe {
            pipe.fileHandleForWriting.write(Data((text + "\n").utf8))
            pipe.fileHandleForWriting.closeFile()
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return ShellResult(status: proc.terminationStatus,
                           output: String(data: data, encoding: .utf8) ?? "")
    }

    static func notify(_ message: String) {
        Notifier.post(message)
    }
}

/// Notifications have to come from the app itself, so the banner carries the
/// app icon on every Mac. There is deliberately no osascript fallback: that
/// path posts as Script Editor (its icon, and a click opens Script Editor),
/// which is exactly why banners used to look different from one Mac to the
/// next. If notifications are off, the menu says so and links to the setting.
enum Notifier {

    enum Access { case unknown, allowed, denied }

    /// Last answer read from System Settings. The user can change it at any
    /// time, so `refresh()` runs with every menu rebuild.
    private(set) static var access: Access = .unknown

    private static var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    static func start(delegate: UNUserNotificationCenterDelegate) {
        guard let center = center else { access = .denied; return }
        center.delegate = delegate
        center.requestAuthorization(options: [.alert]) { _, _ in refresh() }
    }

    static func refresh() {
        guard let center = center else { access = .denied; return }
        center.getNotificationSettings { settings in
            let value: Access
            switch settings.authorizationStatus {
            case .authorized, .provisional: value = .allowed
            case .denied:                   value = .denied
            default:                        value = .unknown
            }
            DispatchQueue.main.async { access = value }
        }
    }

    static func post(_ message: String) {
        guard let center = center else { return }
        let content = UNMutableNotificationContent()
        content.title = "Orbix Connect"
        content.body = message
        center.add(UNNotificationRequest(identifier: UUID().uuidString,
                                         content: content,
                                         trigger: nil))
    }

    /// Opens System Settings > Notifications, on the app's own page where the
    /// running macOS supports that.
    static func openSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications",
        ]
        for text in candidates {
            if let url = URL(string: text), NSWorkspace.shared.open(url) { return }
        }
    }
}

