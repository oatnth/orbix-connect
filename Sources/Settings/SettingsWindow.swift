import Cocoa

/// Orbix Connect is an accessory app (LSUIElement) except while Settings is
/// open, so it cannot count on a menu bar for the standard ⌘X / ⌘C / ⌘V / ⌘A /
/// ⌘Z key equivalents. This window dispatches them to whatever text field is
/// first responder, and handles ⌘1–⌘3 for the Settings tabs.
final class EditingWindow: NSWindow {

    var onTabShortcut: ((Int) -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if flags == .command {
            if let digit = Int(key), (1...3).contains(digit), let onTab = onTabShortcut {
                onTab(digit - 1)
                return true
            }
            let selector: Selector?
            switch key {
            case "x": selector = Selector(("cut:"))
            case "c": selector = Selector(("copy:"))
            case "v": selector = Selector(("paste:"))
            case "a": selector = Selector(("selectAll:"))
            case "z": selector = Selector(("undo:"))
            case "w": selector = #selector(NSWindow.performClose(_:))
            default:  selector = nil
            }
            if let selector = selector, NSApp.sendAction(selector, to: nil, from: self) {
                return true
            }
        }

        if flags == [.command, .shift], key == "z",
           NSApp.sendAction(Selector(("redo:")), to: nil, from: self) {
            return true
        }

        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - building blocks shared by the panes

/// Top-left origin, so panes lay out top-down.
class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// One Settings tab. All tabs share one resizable window; `contentHeight` is
/// the least height this tab needs, and the window never gets shorter than
/// the tallest tab.
class PaneView: FlippedView {
    var contentHeight: CGFloat = 300
    func refresh() {}

    /// Lay out for the current bounds. Called on every resize.
    func layoutPane() {}

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutPane()
    }
}

/// The rounded, filled group System Settings uses, with hairlines between rows.
/// Rows can be hidden; the ones below close the gap.
final class GroupBox: NSBox {
    let body = FlippedView()
    private(set) var rowsHeight: CGFloat = 0
    private var rows: [FlippedView] = []
    /// lines[i] sits between rows[i] and rows[i + 1]
    private var lines: [NSBox] = []

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 2))
        boxType = .custom
        titlePosition = .noTitle
        cornerRadius = 9
        borderWidth = 1
        borderColor = .separatorColor
        fillColor = .controlBackgroundColor
        contentViewMargins = .zero
        contentView = body
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    var rowWidth: CGFloat { frame.width - 2 }

    func setWidth(_ width: CGFloat) {
        setFrameSize(NSSize(width: width, height: frame.height))
    }

    /// Appends a row and returns the view to fill.
    @discardableResult
    func addRow(height: CGFloat) -> FlippedView {
        if !rows.isEmpty {
            let line = NSBox(frame: NSRect(x: 12, y: 0, width: rowWidth - 24, height: 1))
            line.boxType = .separator
            line.autoresizingMask = [.width]
            body.addSubview(line)
            lines.append(line)
        }
        let row = FlippedView(frame: NSRect(x: 0, y: 0, width: rowWidth, height: height))
        row.autoresizingMask = [.width]      // rows follow the group's width
        body.addSubview(row)
        rows.append(row)
        reflow()
        return row
    }

    /// Hides or shows a row, hairline included, and closes the gap.
    func setRow(_ row: NSView, hidden: Bool) {
        guard row.isHidden != hidden else { return }
        row.isHidden = hidden
        reflow()
    }

    private func reflow() {
        var y: CGFloat = 0
        var anyShown = false
        for (index, row) in rows.enumerated() {
            let line = index > 0 ? lines[index - 1] : nil
            if row.isHidden {
                line?.isHidden = true
                continue
            }
            if let line = line {
                line.isHidden = !anyShown
                line.frame = NSRect(x: 12, y: y, width: rowWidth - 24, height: 1)
            }
            row.frame = NSRect(x: 0, y: y, width: rowWidth, height: row.frame.height)
            y += row.frame.height
            anyShown = true
        }
        rowsHeight = y
        setFrameSize(NSSize(width: frame.width, height: y + 2))
    }
}

/// Small rounded status label: "ACTIVE", "Pinned", "Installed".
final class Pill: NSView {
    private let text = NSTextField(labelWithString: "")
    var tint: NSColor = .systemGreen { didSet { recolor() } }
    var onEmphasis = false { didSet { recolor() } }

    init(_ title: String, tint: NSColor) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        text.font = .systemFont(ofSize: 10, weight: .bold)
        addSubview(text)
        self.tint = tint
        setTitle(title)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setTitle(_ title: String) {
        text.stringValue = title
        text.sizeToFit()
        setFrameSize(NSSize(width: text.frame.width + 14, height: text.frame.height + 4))
        text.setFrameOrigin(NSPoint(x: 7, y: 2))
        recolor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        recolor()
    }

    private func recolor() {
        text.textColor = onEmphasis ? .white : tint
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = onEmphasis ? NSColor.white.withAlphaComponent(0.25)
                                  : tint.withAlphaComponent(0.16)
            layer?.backgroundColor = fill.cgColor
        }
    }
}

/// Coloured rounded square with a white SF Symbol, as in System Settings.
final class IconTile: NSView {
    init(symbol: String, color: NSColor) {
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = color.cgColor
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        let image = NSImageView(frame: bounds)
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image.contentTintColor = .white
        image.imageScaling = .scaleNone
        addSubview(image)
    }

    required init?(coder: NSCoder) { fatalError("not used") }
}

enum UI {
    static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.sizeToFit()
        return field
    }

    static func header(_ text: String) -> NSTextField {
        label(text.uppercased(), size: 11, weight: .semibold, color: .secondaryLabelColor)
    }

    static func button(_ title: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.sizeToFit()
        return button
    }

    /// Puts `view` in `row` at x, centred vertically, keeping its height.
    static func center(_ view: NSView, in row: NSView, x: CGFloat, width: CGFloat? = nil) {
        let h = view.frame.height
        view.frame = NSRect(x: x, y: ((row.frame.height - h) / 2).rounded(),
                            width: width ?? view.frame.width, height: h)
        if view.superview !== row { row.addSubview(view) }
    }

    /// Title, or title over a smaller grey subtitle, centred in the row.
    @discardableResult
    static func titled(_ row: NSView, title: String, subtitle: String?,
                       x: CGFloat, width: CGFloat) -> (NSTextField, NSTextField?) {
        let top = label(title)
        guard let subtitle = subtitle else {
            center(top, in: row, x: x, width: width)
            return (top, nil)
        }
        let bottom = label(subtitle, size: 11, color: .secondaryLabelColor)
        let mid = row.frame.height / 2
        top.frame = NSRect(x: x, y: mid - top.frame.height + 1, width: width, height: top.frame.height)
        bottom.frame = NSRect(x: x, y: mid + 1, width: width, height: bottom.frame.height)
        row.addSubview(top)
        row.addSubview(bottom)
        return (top, bottom)
    }
}

// MARK: - the window

/// Settings as a standard macOS preferences window: a toolbar of tabs, each
/// tab its own pane. One window size for every tab; the user can drag it
/// bigger, and the size is remembered between launches.
final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {

    static let width: CGFloat = 680

    enum Tab: String, CaseIterable {
        case profiles, general, advanced

        var title: String {
            switch self {
            case .profiles: return "Profiles"
            case .general:  return "General"
            case .advanced: return "Advanced"
            }
        }

        var symbol: String {
            switch self {
            case .profiles: return "globe"
            case .general:  return "gearshape"
            case .advanced: return "wrench.and.screwdriver"
            }
        }

        var identifier: NSToolbarItem.Identifier { NSToolbarItem.Identifier(rawValue) }
    }

    private let profilesPane = ProfilesPane(
        frame: NSRect(x: 0, y: 0, width: SettingsWindowController.width, height: 300))
    private let generalPane = GeneralPane(
        frame: NSRect(x: 0, y: 0, width: SettingsWindowController.width, height: 300))
    private let advancedPane = AdvancedPane(
        frame: NSRect(x: 0, y: 0, width: SettingsWindowController.width, height: 300))

    convenience init() {
        let window = EditingWindow(
            contentRect: NSRect(x: 0, y: 0, width: SettingsWindowController.width, height: 300),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false)
        self.init(window: window)
        window.delegate = self
        window.isReleasedWhenClosed = false

        let toolbar = NSToolbar(identifier: NSToolbar.Identifier("OrbixConnectSettings"))
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .preference

        window.onTabShortcut = { [weak self] index in
            guard index < Tab.allCases.count else { return }
            self?.selectTab(Tab.allCases[index])
        }

        // the menu bar can change the active profile while this window is open
        NotificationCenter.default.addObserver(
            forName: ProfileStore.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.profilesPane.reloadRows()
            }

        // never shorter than the tallest tab, so every tab fits at any size
        let panes: [PaneView] = [profilesPane, generalPane, advancedPane]
        let tallest = panes.map { $0.contentHeight }.max() ?? 480
        window.contentMinSize = NSSize(width: 640, height: tallest)
        window.setContentSize(NSSize(width: 720, height: max(tallest, 480)))

        selectTab(.profiles)
        if !window.setFrameUsingName(Self.autosaveName) { window.center() }
        window.setFrameAutosaveName(Self.autosaveName)

        // a size saved by an older build may be smaller than today's tallest tab
        let content = window.contentRect(forFrameRect: window.frame).size
        if content.width < 640 || content.height < tallest {
            window.setContentSize(NSSize(width: max(640, content.width), height: max(tallest, content.height)))
        }
    }

    private static let autosaveName = "OrbixConnectSettings"

    /// Called by the AppDelegate every time Settings is opened.
    func reload() {
        profilesPane.reloadFromStore()
        generalPane.refresh()
        advancedPane.refresh()
    }

    func selectTab(_ tab: Tab) {
        guard let window = window else { return }
        window.toolbar?.selectedItemIdentifier = tab.identifier
        window.title = tab.title
        let shown = pane(for: tab)
        if tab != .profiles { shown.refresh() }
        if window.contentView !== shown { window.contentView = shown }   // takes the window's size
        shown.layoutPane()
    }

    private func pane(for tab: Tab) -> PaneView {
        switch tab {
        case .profiles: return profilesPane
        case .general:  return generalPane
        case .advanced: return advancedPane
        }
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        profilesPane.confirmLeavingEdits()
    }

    /// Back to menu bar only: the Dock icon goes away with the window.
    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: NSToolbarDelegate

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Tab.allCases.map { $0.identifier }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Tab.allCases.map { $0.identifier }
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Tab.allCases.map { $0.identifier }
    }

    func toolbar(_ toolbar: NSToolbar,
                 itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = Tab(rawValue: itemIdentifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(toolbarItemClicked(_:))
        return item
    }

    @objc private func toolbarItemClicked(_ sender: NSToolbarItem) {
        if let tab = Tab(rawValue: sender.itemIdentifier.rawValue) { selectTab(tab) }
    }
}
