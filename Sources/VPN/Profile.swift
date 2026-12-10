import Foundation

/// One of the VPN systems openconnect can talk to. The raw value is what goes
/// to `openconnect --protocol=`. Everything the UI needs to know about a type
/// lives here, so the panes never special-case a protocol by name.
enum VPNType: String, Codable, CaseIterable {
    case anyconnect, gp, fortinet, pulse, f5, array, nc

    /// Order in the VPN type menu: openconnect's own default first, the one
    /// older Juniper system last under its own heading.
    static let menuOrder: [VPNType] = [.anyconnect, .gp, .fortinet, .pulse, .f5, .array]
    static let legacy: [VPNType] = [.nc]

    /// New profiles start on openconnect's default. Profiles saved before this
    /// field existed were all GlobalProtect; see Profile's decoder.
    static let forNewProfile: VPNType = .anyconnect

    /// Named after the client app people are usually told to install, since
    /// that is the name they have seen in the email from IT.
    var label: String {
        switch self {
        case .anyconnect: return "Cisco AnyConnect"
        case .gp:         return "GlobalProtect"
        case .fortinet:   return "FortiClient"
        case .pulse:      return "Ivanti Secure Access"
        case .f5:         return "F5 BIG-IP Edge"
        case .array:      return "Array Networks"
        case .nc:         return "Juniper Network Connect"
        }
    }

    /// The (i) popover next to the menu.
    var hint: String {
        switch self {
        case .anyconnect:
            return "Made by Cisco. Pick this if IT would normally have you install Cisco AnyConnect or Cisco Secure Client."
        case .gp:
            return "Made by Palo Alto Networks. Pick this if IT would normally have you install the GlobalProtect app."
        case .fortinet:
            return "Made by Fortinet. Pick this if IT would normally have you install FortiClient. The address often ends in :10443."
        case .pulse:
            return "Made by Ivanti, previously called Pulse Secure. Pick this if IT would have you install Ivanti Secure Access or Pulse Secure."
        case .f5:
            return "Made by F5. Pick this if IT would normally have you install BIG-IP Edge Client or F5 Access."
        case .array:
            return "Made by Array Networks. Pick this if IT would normally have you install Array MotionPro or Array VPN."
        case .nc:
            return "An older Juniper system. Only pick this if IT specifically says Network Connect; newer Juniper and Pulse systems use Ivanti Secure Access."
        }
    }

    /// What the vendor calls the optional second selector during sign-in.
    /// nil: this system has no such thing and the field is hidden.
    var groupLabel: String? {
        switch self {
        case .anyconnect: return "Group"
        case .gp:         return "Gateway"
        case .fortinet, .pulse, .nc: return "Realm"
        case .f5:         return "Domain"
        case .array:      return nil
        }
    }

    /// openconnect accepts a TLS client certificate for every system but Array.
    var supportsClientCert: Bool { self != .array }

    /// Systems whose server may ask the client for a report about the device
    /// (HIP, HostScan, Host Checker), and the script openconnect ships for it.
    /// Ivanti is deliberately absent: openconnect has no Host Checker support
    /// in its pulse mode yet.
    var deviceCheckScript: String? {
        switch self {
        case .gp:         return "hipreport.sh"
        case .anyconnect: return "csd-post.sh"
        case .nc:         return "tncc-wrapper.py"
        default:          return nil
        }
    }

    var hasDeviceCheck: Bool { deviceCheckScript != nil }

    /// Only GlobalProtect has the portal / gateway split.
    var hasGatewayOption: Bool { self == .gp }

    /// What the server calls the address, for messages.
    var serverNoun: String { self == .gp ? "portal" : "server" }

    /// Example address for the empty field. FortiGate boxes usually listen on
    /// a port of their own, which the official client shows as a separate box.
    var addressPlaceholder: String {
        self == .fortinet ? "vpn.yourcompany.com:10443" : "vpn.yourcompany.com"
    }
}

struct Profile: Codable, Equatable {
    var id: UUID
    var name: String
    var vpnType: VPNType
    /// Host name, with an optional :port or /path, no scheme. Called "Address"
    /// in the UI; the stored key keeps its old name.
    var portal: String
    var username: String
    /// Group / gateway / realm / domain, depending on the type. Optional.
    var authGroup: String
    /// Device-check script: `Profile.automaticDeviceCheck` to use the one
    /// openconnect ships (found at connect time), "" for none, or a full path.
    var hipScript: String
    /// Path to a .p12 / .pem client certificate, or "". Its pass phrase, if any,
    /// lives in the Keychain next to the password.
    var clientCert: String
    /// GlobalProtect only: the address is a gateway, so skip the portal step.
    var gatewayDirect: Bool
    /// "pin-sha256:…" for portals whose certificate no public CA vouches for.
    /// Empty means the certificate has to validate normally.
    var serverCert: String

    static let automaticDeviceCheck = "auto"

    init(id: UUID = UUID(),
         name: String = "New profile",
         vpnType: VPNType = VPNType.forNewProfile,
         portal: String = "",
         username: String = "",
         authGroup: String = "",
         hipScript: String? = nil,
         clientCert: String = "",
         gatewayDirect: Bool = false,
         serverCert: String = "") {
        self.id = id
        self.name = name
        self.vpnType = vpnType
        self.portal = portal
        self.username = username
        self.authGroup = authGroup
        self.hipScript = hipScript ?? (vpnType.hasDeviceCheck ? Profile.automaticDeviceCheck : "")
        self.clientCert = clientCert
        self.gatewayDirect = gatewayDirect
        self.serverCert = serverCert
    }

    /// Written by hand so profiles saved by earlier builds still load.
    /// Those had no `vpnType`: every one of them was GlobalProtect, and an
    /// empty HIP script there meant "none", which now becomes automatic.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        // Cleaned on the way in: earlier builds kept a newline pasted into a
        // field, and "alice\n" is a different user to the portal.
        name = Profile.clean(try values.decode(String.self, forKey: .name))
        portal = Profile.clean(try values.decode(String.self, forKey: .portal))
        username = Profile.clean(try values.decode(String.self, forKey: .username))
        serverCert = Profile.clean(try values.decodeIfPresent(String.self, forKey: .serverCert) ?? "")
        authGroup = Profile.clean(try values.decodeIfPresent(String.self, forKey: .authGroup) ?? "")
        clientCert = Profile.clean(try values.decodeIfPresent(String.self, forKey: .clientCert) ?? "")
        gatewayDirect = try values.decodeIfPresent(Bool.self, forKey: .gatewayDirect) ?? false

        let rawType = try values.decodeIfPresent(String.self, forKey: .vpnType)
        let isOldProfile = rawType == nil
        vpnType = rawType.flatMap(VPNType.init(rawValue:)) ?? .gp

        let hip = Profile.clean(try values.decodeIfPresent(String.self, forKey: .hipScript) ?? "")
        if isOldProfile && hip.isEmpty {
            hipScript = Profile.automaticDeviceCheck
        } else {
            hipScript = hip
        }
        if !vpnType.supportsClientCert { clientCert = "" }
        if !vpnType.hasGatewayOption { gatewayDirect = false }
        if !vpnType.hasDeviceCheck { hipScript = "" }
    }

    /// Spaces and line breaks at either end never belong in these fields.
    static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A line break is never part of a password; one pasted in with it is.
    static func cleanPassword(_ text: String) -> String {
        text.filter { !$0.isNewline }
    }

    var isUsable: Bool {
        !portal.trimmingCharacters(in: .whitespaces).isEmpty &&
        !username.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var usesAutomaticDeviceCheck: Bool { hipScript == Profile.automaticDeviceCheck }

    /// The script to hand openconnect, or "" for none. Automatic means the
    /// one openconnect installed, wherever Homebrew or MacPorts put it.
    var resolvedDeviceCheckScript: String {
        guard vpnType.hasDeviceCheck else { return "" }
        guard usesAutomaticDeviceCheck else { return hipScript }
        return Profile.findDeviceCheckScript(for: vpnType) ?? ""
    }

    static func findDeviceCheckScript(for type: VPNType) -> String? {
        guard let script = type.deviceCheckScript else { return nil }
        let places = ["/opt/homebrew/libexec/openconnect", "/usr/local/libexec/openconnect",
                      "/opt/local/libexec/openconnect", "/usr/libexec/openconnect",
                      "/opt/homebrew/etc/openconnect", "/usr/local/etc/openconnect"]
        return places.map { "\($0)/\(script)" }
            .first { FileManager.default.isReadableFile(atPath: $0) }
    }
}

/// App-wide switches. Same UserDefaults domain as the profiles, so Uninstall
/// wipes them too. Everything here is off until the user turns it on, except
/// reconnect, which only ever acts on a tunnel the user asked for.
enum AppSettings {
    private static let defaults = UserDefaults.standard

    static var connectAtLaunch: Bool {
        get { defaults.bool(forKey: "connectAtLaunch") }
        set { defaults.set(newValue, forKey: "connectAtLaunch") }
    }

    static var autoReconnect: Bool {
        get { defaults.object(forKey: "autoReconnect") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "autoReconnect") }
    }
}

enum ProfileStore {
    static let didChange = Notification.Name("ProfileStoreDidChange")

    private static let defaults = UserDefaults.standard
    private static let profilesKey = "profiles"
    private static let activeKey = "activeProfileID"
    private static let keychainService = "Orbix Connect"

    // MARK: - profiles

    static var profiles: [Profile] {
        get {
            guard let data = defaults.data(forKey: profilesKey),
                  let list = try? JSONDecoder().decode([Profile].self, from: data)
            else { return [] }
            return list
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: profilesKey)
            }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static var activeID: UUID? {
        get {
            guard let s = defaults.string(forKey: activeKey) else { return nil }
            return UUID(uuidString: s)
        }
        set {
            defaults.set(newValue?.uuidString, forKey: activeKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static var active: Profile? {
        let list = profiles
        if let id = activeID, let match = list.first(where: { $0.id == id }) {
            return match
        }
        return list.first
    }

    static func upsert(_ profile: Profile) {
        var list = profiles
        if let idx = list.firstIndex(where: { $0.id == profile.id }) {
            list[idx] = profile
        } else {
            list.append(profile)
        }
        profiles = list
    }

    static func remove(id: UUID) {
        var list = profiles
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        deletePassword(for: list[idx])
        deleteCertPassphrase(for: list[idx])
        list.remove(at: idx)
        profiles = list
        if activeID == id { activeID = list.first?.id }
    }

    // MARK: - keychain

    static func password(for profile: Profile) -> String? {
        readPassword(service: keychainService, profile)
    }

    private static func readPassword(service: String, _ profile: Profile) -> String? {
        let r = Shell.run("/usr/bin/security",
            ["find-generic-password", "-s", service,
             "-a", profile.id.uuidString, "-w"])
        guard r.ok else { return nil }
        // `security -w` ends with one newline. Strip only that: spaces at
        // either end can be part of a real password.
        var text = r.output
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        return Profile.cleanPassword(decodeIfHex(text))
    }

    /// `security -w` prints the password as hex instead of text when it holds
    /// anything outside printable ASCII (Thai letters, accented letters, emoji).
    /// Sending that hex to the portal is a wrong password, so turn it back.
    private static func decodeIfHex(_ text: String) -> String {
        let digits = Array(text.utf8)
        let isHex = digits.count >= 2 && digits.count % 2 == 0 && digits.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0)
        }
        guard isHex else { return text }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(digits.count / 2)
        var index = 0
        while index < digits.count {
            let pair = String(decoding: digits[index..<index + 2], as: UTF8.self)
            guard let byte = UInt8(pair, radix: 16) else { return text }
            bytes.append(byte)
            index += 2
        }
        // security only switches to hex when some byte is not printable ASCII;
        // a real password that merely looks like hex decodes to garbage, so it stays.
        guard bytes.contains(where: { $0 < 0x20 || $0 > 0x7e }),
              let decoded = String(bytes: bytes, encoding: .utf8) else { return text }
        return decoded
    }

    static func setPassword(_ raw: String, for profile: Profile) {
        let pw = Profile.cleanPassword(raw)
        deletePassword(for: profile)
        guard !pw.isEmpty else { return }
        Shell.run("/usr/bin/security",
            ["add-generic-password", "-s", keychainService,
             "-a", profile.id.uuidString, "-w", pw,
             "-D", "Orbix Connect password", "-U"])
    }

    static func deletePassword(for profile: Profile) {
        Shell.run("/usr/bin/security",
            ["delete-generic-password", "-s", keychainService,
             "-a", profile.id.uuidString])
    }

    static func hasPassword(for profile: Profile) -> Bool {
        password(for: profile) != nil
    }

    // MARK: - certificate pass phrase

    /// The pass phrase of the profile's client certificate file, stored as a
    /// second Keychain entry under "<id>-cert". nil when there is none.
    private static func certAccount(_ profile: Profile) -> String { profile.id.uuidString + "-cert" }

    static func certPassphrase(for profile: Profile) -> String? {
        let r = Shell.run("/usr/bin/security",
            ["find-generic-password", "-s", keychainService,
             "-a", certAccount(profile), "-w"])
        guard r.ok else { return nil }
        var text = r.output
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty else { return nil }
        return Profile.cleanPassword(decodeIfHex(text))
    }

    static func setCertPassphrase(_ raw: String, for profile: Profile) {
        let pw = Profile.cleanPassword(raw)
        deleteCertPassphrase(for: profile)
        guard !pw.isEmpty else { return }
        Shell.run("/usr/bin/security",
            ["add-generic-password", "-s", keychainService,
             "-a", certAccount(profile), "-w", pw,
             "-D", "Orbix Connect certificate pass phrase", "-U"])
    }

    static func deleteCertPassphrase(for profile: Profile) {
        Shell.run("/usr/bin/security",
            ["delete-generic-password", "-s", keychainService,
             "-a", certAccount(profile)])
    }
}
