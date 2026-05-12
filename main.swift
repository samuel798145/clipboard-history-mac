import Cocoa
import Carbon
import Carbon.HIToolbox
import CryptoKit

// MARK: - Debug log
// 调试时把下面那行 `_ = msg()` 换成 `NSLog("[CLIP] %@", msg())` 即可打开日志。
fileprivate func logd(_ msg: @autoclosure () -> String) {
    _ = msg
}

// MARK: - Config
let HISTORY_LIMIT = 100
let CLIPBOARD_POLL_INTERVAL: TimeInterval = 0.5
let PREVIEW_MAX_LEN = 240
let DEFAULT_HOTKEY_KEYCODE: UInt32 = UInt32(kVK_ANSI_V)
let DEFAULT_HOTKEY_MODIFIERS: UInt32 = UInt32(cmdKey | shiftKey)

// MARK: - History Item
struct HistoryItem: Codable, Equatable {
    enum Kind: String, Codable { case text, image }
    var kind: Kind
    var text: String?
    var imageFile: String?
    var imageHash: String?
    var imageWidth: Int?
    var imageHeight: Int?

    static func text(_ s: String) -> HistoryItem {
        HistoryItem(kind: .text, text: s, imageFile: nil, imageHash: nil, imageWidth: nil, imageHeight: nil)
    }
    static func image(file: String, hash: String, w: Int, h: Int) -> HistoryItem {
        HistoryItem(kind: .image, text: nil, imageFile: file, imageHash: hash, imageWidth: w, imageHeight: h)
    }

    func isSame(as other: HistoryItem) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .text: return text == other.text
        case .image: return imageHash == other.imageHash
        }
    }
}

// MARK: - History Storage
final class HistoryStore {
    private(set) var items: [HistoryItem] = []
    private let baseDir: URL
    private let imagesDir: URL
    private let jsonURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        baseDir = support.appendingPathComponent("ClipboardHistory")
        imagesDir = baseDir.appendingPathComponent("images")
        jsonURL = baseDir.appendingPathComponent("history.json")
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        load()
        gcOrphanedImages()
    }

    func imageURL(for item: HistoryItem) -> URL? {
        guard let f = item.imageFile else { return nil }
        return imagesDir.appendingPathComponent(f)
    }

    func add(text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let it = HistoryItem.text(text)
        if let idx = items.firstIndex(where: { $0.isSame(as: it) }) {
            items.remove(at: idx)
        }
        items.insert(it, at: 0)
        evictOverLimit()
        save()
    }

    func add(imageData pngData: Data, width: Int, height: Int) {
        let hash = sha256Hex(pngData)
        if let idx = items.firstIndex(where: { $0.kind == .image && $0.imageHash == hash }) {
            let existing = items.remove(at: idx)
            items.insert(existing, at: 0)
            save()
            return
        }
        let filename = "\(hash).png"
        let fileURL = imagesDir.appendingPathComponent(filename)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? pngData.write(to: fileURL, options: .atomic)
        }
        let it = HistoryItem.image(file: filename, hash: hash, w: width, h: height)
        items.insert(it, at: 0)
        evictOverLimit()
        save()
    }

    func clear() {
        items.removeAll()
        save()
        if let files = try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func evictOverLimit() {
        while items.count > HISTORY_LIMIT {
            let evicted = items.removeLast()
            if let f = evicted.imageFile,
               !items.contains(where: { $0.imageFile == f }) {
                try? FileManager.default.removeItem(at: imagesDir.appendingPathComponent(f))
            }
        }
    }

    private func gcOrphanedImages() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil) else { return }
        let referenced = Set(items.compactMap { $0.imageFile })
        for f in files where !referenced.contains(f.lastPathComponent) {
            try? FileManager.default.removeItem(at: f)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: jsonURL),
              let arr = try? JSONDecoder().decode([HistoryItem].self, from: data) else { return }
        items = arr
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: jsonURL, options: .atomic)
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Clipboard Monitor
final class ClipboardMonitor {
    var onNewText: ((String) -> Void)?
    var onNewImage: ((Data, Int, Int) -> Void)?
    var ignoreChangeCount: Int = -1

    private var lastChangeCount: Int
    private var timer: Timer?

    init() { lastChangeCount = NSPasteboard.general.changeCount }

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: CLIPBOARD_POLL_INTERVAL, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        let pb = NSPasteboard.general
        let cc = pb.changeCount
        guard cc != lastChangeCount else { return }
        lastChangeCount = cc
        if cc == ignoreChangeCount {
            ignoreChangeCount = -1
            return
        }

        let types = pb.types ?? []
        let hasImage = types.contains(.png) || types.contains(.tiff)
        if hasImage {
            var pngData: Data?
            var w = 0, h = 0
            if let raw = pb.data(forType: .png), let rep = NSBitmapImageRep(data: raw) {
                pngData = raw
                w = rep.pixelsWide
                h = rep.pixelsHigh
            } else if let tiff = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) {
                pngData = rep.representation(using: .png, properties: [:])
                w = rep.pixelsWide
                h = rep.pixelsHigh
            }
            if let png = pngData, w > 0, h > 0 {
                onNewImage?(png, w, h)
                return
            }
        }

        if let str = pb.string(forType: .string), !str.isEmpty {
            onNewText?(str)
        }
    }
}

// MARK: - Settings (persisted)
enum Settings {
    private static let kKeyCode = "hotKeyKeyCode"
    private static let kModifiers = "hotKeyModifiers"

    static var keyCode: UInt32 {
        get {
            if let v = UserDefaults.standard.object(forKey: kKeyCode) as? Int { return UInt32(v) }
            return DEFAULT_HOTKEY_KEYCODE
        }
        set { UserDefaults.standard.set(Int(newValue), forKey: kKeyCode) }
    }

    static var modifiers: UInt32 {
        get {
            if let v = UserDefaults.standard.object(forKey: kModifiers) as? Int { return UInt32(v) }
            return DEFAULT_HOTKEY_MODIFIERS
        }
        set { UserDefaults.standard.set(Int(newValue), forKey: kModifiers) }
    }

    static func resetToDefault() {
        UserDefaults.standard.removeObject(forKey: kKeyCode)
        UserDefaults.standard.removeObject(forKey: kModifiers)
    }
}

// MARK: - Hot Key
final class HotKey {
    var onPress: (() -> Void)?
    private(set) var keyCode: UInt32 = DEFAULT_HOTKEY_KEYCODE
    private(set) var modifiers: UInt32 = DEFAULT_HOTKEY_MODIFIERS
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func installHandler() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { (_, _, ud) -> OSStatus in
            guard let ud = ud else { return noErr }
            let me = Unmanaged<HotKey>.fromOpaque(ud).takeUnretainedValue()
            DispatchQueue.main.async { me.onPress?() }
            return noErr
        }, 1, &spec, selfPtr, &handler)
    }

    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32) -> Bool {
        unregister()
        let id = EventHotKeyID(signature: 0x434C4842, id: 1)
        let status = RegisterEventHotKey(keyCode, modifiers, id,
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            self.keyCode = keyCode
            self.modifiers = modifiers
            return true
        }
        ref = nil
        return false
    }

    func unregister() {
        if let r = ref {
            UnregisterEventHotKey(r)
            ref = nil
        }
    }
}

// MARK: - Hot key formatting
func formatHotKey(keyCode: UInt32, modifiers: UInt32) -> String {
    var s = ""
    if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
    if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
    if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
    if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
    s += keyName(for: keyCode)
    return s
}

func keyName(for keyCode: UInt32) -> String {
    let map: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D",
        kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H",
        kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P",
        kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7",
        kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
        kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4",
        kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=",
    ]
    return map[Int(keyCode)] ?? "?"
}

// MARK: - Hot Key Recorder
final class HotKeyRecorderField: NSView {
    var keyCode: UInt32 = DEFAULT_HOTKEY_KEYCODE { didSet { refresh() } }
    var modifiers: UInt32 = DEFAULT_HOTKEY_MODIFIERS { didSet { refresh() } }
    var onChange: ((UInt32, UInt32) -> Void)?

    private var recording = false
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

        label.alignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        recording = true
        refresh()
        return true
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        refresh()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        if Int(event.keyCode) == kVK_Escape {
            window?.makeFirstResponder(nil)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift)   { mods |= UInt32(shiftKey) }
        if flags.contains(.option)  { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if mods == 0 {
            NSSound.beep()
            return
        }
        keyCode = UInt32(event.keyCode)
        modifiers = mods
        onChange?(keyCode, modifiers)
        window?.makeFirstResponder(nil)
    }

    private func refresh() {
        if recording {
            label.stringValue = "请按下快捷键..."
            label.textColor = .secondaryLabelColor
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = 2
        } else {
            label.stringValue = formatHotKey(keyCode: keyCode, modifiers: modifiers)
            label.textColor = .labelColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.borderWidth = 1
        }
    }
}

// MARK: - Settings Window
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    var onHotKeyChange: ((UInt32, UInt32) -> Void)?

    private var window: NSWindow!
    private var recorder: HotKeyRecorderField!
    private var statusLabel: NSTextField!

    private override init() {
        super.init()
        buildWindow()
    }

    private func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 180),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "偏好设置"
        window.isReleasedWhenClosed = false
        window.delegate = self

        guard let content = window.contentView else { return }

        let titleLabel = NSTextField(labelWithString: "唤起快捷键")
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(titleLabel)

        recorder = HotKeyRecorderField(frame: .zero)
        recorder.translatesAutoresizingMaskIntoConstraints = false
        recorder.onChange = { [weak self] kc, mods in
            guard let self else { return }
            Settings.keyCode = kc
            Settings.modifiers = mods
            self.applyAndReport(kc: kc, mods: mods)
        }
        content.addSubview(recorder)

        let resetBtn = NSButton(title: "恢复默认", target: self, action: #selector(reset))
        resetBtn.bezelStyle = .rounded
        resetBtn.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(resetBtn)

        let hint = NSTextField(labelWithString: "点击右侧框，按下你想要的组合键（须含 ⌘/⌃/⌥/⇧ 中至少一个）")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2
        hint.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hint)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .systemRed
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 28),

            recorder.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 16),
            recorder.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            recorder.widthAnchor.constraint(equalToConstant: 140),
            recorder.heightAnchor.constraint(equalToConstant: 30),

            resetBtn.leadingAnchor.constraint(equalTo: recorder.trailingAnchor, constant: 12),
            resetBtn.centerYAnchor.constraint(equalTo: recorder.centerYAnchor),

            hint.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            hint.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            hint.topAnchor.constraint(equalTo: recorder.bottomAnchor, constant: 16),

            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            statusLabel.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
        ])
    }

    @objc private func reset() {
        Settings.resetToDefault()
        recorder.keyCode = DEFAULT_HOTKEY_KEYCODE
        recorder.modifiers = DEFAULT_HOTKEY_MODIFIERS
        applyAndReport(kc: DEFAULT_HOTKEY_KEYCODE, mods: DEFAULT_HOTKEY_MODIFIERS)
    }

    private func applyAndReport(kc: UInt32, mods: UInt32) {
        statusLabel.stringValue = ""
        if let ok = onHotKeyChange.map({ _ in true }) {
            _ = ok
        }
        // Delegate to AppDelegate, which will call back via setStatus(...)
        onHotKeyChange?(kc, mods)
    }

    func setStatus(success: Bool) {
        if success {
            statusLabel.textColor = .systemGreen
            statusLabel.stringValue = "快捷键已更新"
        } else {
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = "注册失败：该组合可能被系统占用，请换一个"
        }
    }

    func show() {
        recorder.keyCode = Settings.keyCode
        recorder.modifiers = Settings.modifiers
        statusLabel.stringValue = ""
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Panel that can become key
final class HistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - mouseDown 转发：让 NSControl 子类（label / image view）不再静默吞掉点击
final class PassthroughTextField: NSTextField {
    override func mouseDown(with event: NSEvent) {
        nextResponder?.mouseDown(with: event)
    }
}

final class PassthroughImageView: NSImageView {
    override func mouseDown(with event: NSEvent) {
        nextResponder?.mouseDown(with: event)
    }
}

// MARK: - Card-style row view (white fill, gray border, blue border when selected)
final class CardRowView: NSTableRowView {
    override var isSelected: Bool {
        didSet { if oldValue != isSelected { needsDisplay = true } }
    }

    override func drawBackground(in dirtyRect: NSRect) {
        let cardRect = bounds.insetBy(dx: 8, dy: 3)
        let path = NSBezierPath(roundedRect: cardRect, xRadius: 8, yRadius: 8)
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            path.fill()
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 1.5
        } else {
            NSColor.controlBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
        }
        path.stroke()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        // selection rendered in drawBackground via isSelected; suppress default fill
    }

    override func drawSeparator(in dirtyRect: NSRect) {
        // no inter-row separator line
    }

    // 让整个 row 对 hit-test 透明，clicks 透传到 NSTableView 的 mouseDown（我们的自定义实现）。
    // 否则 cell 里的 NSTextField/NSImageView 会吞掉 mouseDown，导致"点了没反应"。
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    // 兜底：若 hit-test 仍把事件派到 row（例如 NSTableView 内部派发），转发到 table。
    override func mouseDown(with event: NSEvent) {
        nextResponder?.mouseDown(with: event)
    }
}

// MARK: - Table that handles Enter / Escape
final class KeyTableView: NSTableView {
    var onEnter: (() -> Void)?
    var onEscape: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            onEnter?()
        case kVK_Escape:
            onEscape?()
        default:
            super.keyDown(with: event)
        }
    }
}

// MARK: - Cell View
final class HistoryItemCellView: NSView {
    private let thumb = PassthroughImageView()
    private let mainLabel = PassthroughTextField(labelWithString: "")
    private let subLabel = PassthroughTextField(labelWithString: "")
    private var labelToThumb: NSLayoutConstraint!
    private var labelToSelf: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.imageAlignment = .alignCenter
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 3
        thumb.layer?.masksToBounds = true
        thumb.layer?.borderColor = NSColor.separatorColor.cgColor
        thumb.layer?.borderWidth = 0.5

        mainLabel.font = .systemFont(ofSize: 13)
        mainLabel.lineBreakMode = .byTruncatingTail
        mainLabel.maximumNumberOfLines = 1
        mainLabel.drawsBackground = false
        mainLabel.isBordered = false
        mainLabel.isEditable = false

        subLabel.font = .systemFont(ofSize: 10)
        subLabel.textColor = .secondaryLabelColor
        subLabel.drawsBackground = false
        subLabel.isBordered = false
        subLabel.isEditable = false

        [thumb, mainLabel, subLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }

        labelToThumb = mainLabel.leadingAnchor.constraint(equalTo: thumb.trailingAnchor, constant: 8)
        labelToSelf = mainLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20)

        NSLayoutConstraint.activate([
            thumb.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            thumb.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 28),
            thumb.heightAnchor.constraint(equalToConstant: 22),

            mainLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            mainLabel.trailingAnchor.constraint(lessThanOrEqualTo: subLabel.leadingAnchor, constant: -8),

            subLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            subLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    // 与 CardRowView 配套：透传 hit-test，确保 NSTextField/NSImageView 不会吞 mouseDown。
    override func hitTest(_ point: NSPoint) -> NSView? { return nil }

    // 兜底：若仍被派发到 cell，转发到 row（再转发到 table）。
    override func mouseDown(with event: NSEvent) {
        nextResponder?.mouseDown(with: event)
    }

    func configure(item: HistoryItem, imageURL: URL?) {
        switch item.kind {
        case .text:
            thumb.isHidden = true
            thumb.image = nil
            labelToThumb.isActive = false
            labelToSelf.isActive = true
            var t = item.text ?? ""
            if t.count > PREVIEW_MAX_LEN {
                t = String(t.prefix(PREVIEW_MAX_LEN)) + "..."
            }
            t = t.replacingOccurrences(of: "\n", with: " ⏎ ")
                 .replacingOccurrences(of: "\t", with: "    ")
            mainLabel.stringValue = t
            mainLabel.textColor = .labelColor
            subLabel.stringValue = ""
        case .image:
            thumb.isHidden = false
            labelToSelf.isActive = false
            labelToThumb.isActive = true
            if let url = imageURL {
                thumb.image = NSImage(contentsOf: url)
            } else {
                thumb.image = nil
            }
            mainLabel.stringValue = "图片"
            mainLabel.textColor = .labelColor
            let w = item.imageWidth ?? 0
            let h = item.imageHeight ?? 0
            subLabel.stringValue = "\(w)×\(h)"
        }
    }
}

// MARK: - History Window Controller
final class HistoryWindowController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    var onSelect: ((HistoryItem) -> Void)?
    var onCancel: (() -> Void)?
    var onClear: (() -> Void)?
    var imageURLProvider: ((HistoryItem) -> URL?)?

    let window: HistoryPanel
    private let tableView = KeyTableView()
    private var items: [HistoryItem] = []
    private var ignoreResignOnce = false
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var pendingPick: DispatchWorkItem?
    private let pickFlashDelay: TimeInterval = 0.08
    private var lastLocalLeftDownAt: TimeInterval = 0

    override init() {
        window = HistoryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.hasShadow = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hidesOnDeactivate = false
        window.isMovable = false

        super.init()
        window.delegate = self
        buildUI()
    }

    private func buildUI() {
        guard let content = window.contentView else { return }
        content.wantsLayer = true

        let bg = NSView(frame: content.bounds)
        bg.autoresizingMask = [.width, .height]
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        bg.layer?.cornerRadius = 10
        bg.layer?.masksToBounds = true
        content.addSubview(bg)

        let border = NSView(frame: content.bounds)
        border.autoresizingMask = [.width, .height]
        border.wantsLayer = true
        border.layer?.cornerRadius = 10
        border.layer?.borderWidth = 0.5
        border.layer?.borderColor = NSColor.separatorColor.cgColor
        content.addSubview(border)

        let title = NSTextField(labelWithString: "剪贴板历史")
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .secondaryLabelColor
        title.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(title)

        let hint = NSTextField(labelWithString: "↑↓ 选择   ↩ 确认   esc 关闭")
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .tertiaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hint)

        let clearBtn = NSButton()
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        clearBtn.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "清除历史")?
            .withSymbolConfiguration(cfg)
        clearBtn.imagePosition = .imageOnly
        clearBtn.isBordered = false
        clearBtn.contentTintColor = .systemRed
        clearBtn.toolTip = "清空所有历史"
        clearBtn.target = self
        clearBtn.action = #selector(onClearTapped(_:))
        clearBtn.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(clearBtn)

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay

        tableView.headerView = nil
        tableView.rowHeight = 50
        tableView.gridStyleMask = []
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.backgroundColor = .clear
        tableView.style = .plain

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        col.width = 400
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onEnter = { [weak self] in self?.pickSelected() }
        tableView.onEscape = { [weak self] in self?.onCancel?() }

        scroll.documentView = tableView
        content.addSubview(scroll)

        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),

            clearBtn.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            clearBtn.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            clearBtn.widthAnchor.constraint(equalToConstant: 20),
            clearBtn.heightAnchor.constraint(equalToConstant: 20),

            hint.trailingAnchor.constraint(equalTo: clearBtn.leadingAnchor, constant: -10),
            hint.centerYAnchor.constraint(equalTo: title.centerYAnchor),

            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
        ])
    }

    func show(items: [HistoryItem], anchorRect: NSRect) {
        ignoreResignOnce = false
        installGlobalMouseMonitor()
        installLocalMouseMonitor()
        self.items = items
        tableView.reloadData()
        if !items.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }

        let w = window.frame.width
        let h = window.frame.height
        var origin = NSPoint(x: anchorRect.midX - w / 2, y: anchorRect.minY - h - 4)
        let probe = NSPoint(x: anchorRect.midX, y: anchorRect.midY - 5)
        let screen = NSScreen.screens.first { NSPointInRect(probe, $0.frame) } ?? NSScreen.main
        if let vis = screen?.visibleFrame {
            if origin.x + w > vis.maxX { origin.x = vis.maxX - w - 8 }
            if origin.x < vis.minX { origin.x = vis.minX + 8 }
            if origin.y < vis.minY { origin.y = vis.minY + 8 }
        }
        window.setFrameOrigin(origin)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(tableView)
    }

    func hide() {
        logd("hide() called")
        cancelPendingPick()
        removeGlobalMouseMonitor()
        removeLocalMouseMonitor()
        // 仅当窗口当前还是 key 时，才屏蔽接下来的 resignKey（避免 orderOut 触发的 resign 又调一次 onCancel）；
        // 如果是从 windowDidResignKey 走过来的，此时窗口已经不是 key，不能再设置 flag，否则下次开面板会被残留 flag 吃掉首次 dismiss。
        if window.isKeyWindow {
            ignoreResignOnce = true
        }
        window.orderOut(nil)
    }

    private func installGlobalMouseMonitor() {
        guard globalMouseMonitor == nil else { return }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return }
            // macOS 偶发会把"在我们 panel 内的点击"也派一份给全局 monitor（typeRaw=1，
            // 大概是 NSPanel + floating level + 本地 monitor 消费事件的组合 + 触控板/鼠标硬件抖动
            // 导致），如果不屏蔽这一份，会立即触发 dismiss → 把刚调度好的 pick 取消掉。
            let sinceLocal = ProcessInfo.processInfo.systemUptime - self.lastLocalLeftDownAt
            if sinceLocal < 0.3 {
                logd("globalMonitor SUPPRESSED (\(String(format: "%.3f", sinceLocal))s after local click)")
                return
            }
            logd("globalMonitor fired (click in OTHER app): \(event.type.rawValue)")
            self.onCancel?()
        }
    }

    private func removeGlobalMouseMonitor() {
        if let m = globalMouseMonitor {
            NSEvent.removeMonitor(m)
            globalMouseMonitor = nil
        }
    }

    // 应用级本地拦截：每次 mouseDown 进入派发链之前先到这里，命中 row 就立即选中 +
    // 延迟 100ms 触发 pick，并 return nil 把事件吃掉。这样不管 hitTest 把事件
    // 派到哪个 view、不管 NSTableView/NSControl/cell subview 的 mouseDown 怎么实现，
    // 都不会再被任何环节"吃掉"，根本不依赖 view 层的事件链。
    private func installLocalMouseMonitor() {
        guard localMouseMonitor == nil else { return }
        logd("installLocalMouseMonitor")
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            let same = event.window === self.window
            if same {
                // 记下本地刚处理过一次点击的时间，用于压制 globalMonitor 对同一个点击的"误报"
                self.lastLocalLeftDownAt = ProcessInfo.processInfo.systemUptime
            }
            logd("localMonitor fired: same=\(same) loc=\(event.locationInWindow)")
            guard same else { return event }
            return self.interceptLocalMouseDown(event)
        }
    }

    private func removeLocalMouseMonitor() {
        if let m = localMouseMonitor {
            NSEvent.removeMonitor(m)
            localMouseMonitor = nil
        }
    }

    private func interceptLocalMouseDown(_ event: NSEvent) -> NSEvent? {
        let pointInWindow = event.locationInWindow
        guard let scroll = tableView.enclosingScrollView else {
            logd("intercept: no enclosingScrollView -> pass")
            return event
        }
        let scrollFrameInWindow = scroll.convert(scroll.bounds, to: nil)
        let inScroll = scrollFrameInWindow.contains(pointInWindow)
        logd("intercept: pointInWindow=\(pointInWindow) scrollFrameInWindow=\(scrollFrameInWindow) inScroll=\(inScroll)")
        guard inScroll else { return event }

        let pointInTable = tableView.convert(pointInWindow, from: nil)
        let row = tableView.row(at: pointInTable)
        logd("intercept: pointInTable=\(pointInTable) row=\(row) items.count=\(items.count)")
        guard row >= 0, row < items.count else {
            logd("intercept: row invalid -> pass")
            return event
        }

        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        logd("intercept: SELECTED row=\(row)")

        cancelPendingPick()
        let item = items[row]
        let preview = (item.text ?? "<image>").prefix(40)
        logd("intercept: scheduling pick row=\(row) preview=\(preview)")
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingPick = nil
            logd("pendingPick: firing onSelect for preview=\(preview)")
            self.onSelect?(item)
        }
        pendingPick = task
        DispatchQueue.main.asyncAfter(deadline: .now() + pickFlashDelay, execute: task)
        return nil
    }

    private func cancelPendingPick() {
        if pendingPick != nil {
            logd("cancelPendingPick (had a pending task)")
        }
        pendingPick?.cancel()
        pendingPick = nil
    }

    private func pickSelected() {
        let row = tableView.selectedRow
        guard row >= 0, row < items.count else { return }
        onSelect?(items[row])
    }

    @objc private func onClearTapped(_ sender: NSButton) {
        guard !items.isEmpty else { return }
        ignoreResignOnce = true   // sheet 会让 panel 短暂失去 key，不要触发 dismiss
        let alert = NSAlert()
        alert.messageText = "清空剪贴板历史？"
        alert.informativeText = "所有文本和图片记录将被永久删除，不可恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空")
        alert.addButton(withTitle: "取消")
        if let btn = alert.buttons.first {
            btn.hasDestructiveAction = true
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                self.onClear?()
                self.reload(items: [])
            }
            self.window.makeFirstResponder(self.tableView)
        }
    }

    func reload(items: [HistoryItem]) {
        self.items = items
        tableView.reloadData()
    }

    func windowDidResignKey(_ notification: Notification) {
        logd("windowDidResignKey fired (ignoreResignOnce=\(ignoreResignOnce))")
        if ignoreResignOnce {
            ignoreResignOnce = false
            return
        }
        onCancel?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("rowCard")
        if let reused = tableView.makeView(withIdentifier: id, owner: nil) as? CardRowView {
            return reused
        }
        let v = CardRowView()
        v.identifier = id
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        var view = tableView.makeView(withIdentifier: id, owner: nil) as? HistoryItemCellView
        if view == nil {
            view = HistoryItemCellView()
            view!.identifier = id
        }
        let item = items[row]
        view!.configure(item: item, imageURL: imageURLProvider?(item))
        return view
    }
}

// MARK: - App Delegate
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = HistoryStore()
    private let monitor = ClipboardMonitor()
    private let hotKey = HotKey()
    private let windowController = HistoryWindowController()
    private var statusItem: NSStatusItem!
    private var previousApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusItem()

        monitor.onNewText = { [weak self] s in self?.store.add(text: s) }
        monitor.onNewImage = { [weak self] data, w, h in self?.store.add(imageData: data, width: w, height: h) }
        monitor.start()

        hotKey.onPress = { [weak self] in self?.toggleHistory() }
        hotKey.installHandler()
        if !hotKey.register(keyCode: Settings.keyCode, modifiers: Settings.modifiers) {
            // Fallback to default if saved hotkey can't be registered
            _ = hotKey.register(keyCode: DEFAULT_HOTKEY_KEYCODE, modifiers: DEFAULT_HOTKEY_MODIFIERS)
        }

        windowController.imageURLProvider = { [weak self] item in self?.store.imageURL(for: item) }
        windowController.onSelect = { [weak self] item in self?.pick(item) }
        windowController.onCancel = { [weak self] in self?.dismiss() }
        windowController.onClear = { [weak self] in self?.store.clear() }

        SettingsWindowController.shared.onHotKeyChange = { [weak self] kc, mods in
            guard let self else { return }
            let ok = self.hotKey.register(keyCode: kc, modifiers: mods)
            SettingsWindowController.shared.setStatus(success: ok)
            if !ok {
                // Roll back to last successful registration so user isn't stuck
                Settings.keyCode = self.hotKey.keyCode
                Settings.modifiers = self.hotKey.modifiers
            }
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let img = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Clipboard") {
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "📋"
            }
            button.action = #selector(onStatusClick(_:))
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func onStatusClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            toggleHistory()
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        let prefs = NSMenuItem(title: "偏好设置...", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())
        let clear = NSMenuItem(title: "清空历史", action: #selector(clearHistory), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.show()
    }

    @objc private func clearHistory() {
        store.clear()
    }

    private func toggleHistory() {
        if windowController.window.isVisible {
            dismiss()
        } else {
            showHistory()
        }
    }

    private func showHistory() {
        previousApp = NSWorkspace.shared.frontmostApplication
        guard let button = statusItem.button, let win = button.window else { return }
        let frame = win.convertToScreen(button.frame)
        windowController.show(items: store.items, anchorRect: frame)
    }

    private func dismiss() {
        logd("AppDelegate.dismiss called")
        let target = previousApp
        previousApp = nil
        windowController.hide()
        target?.activate(options: [])
    }

    private func pick(_ item: HistoryItem) {
        let preview = (item.text ?? "<image>").prefix(40)
        logd("AppDelegate.pick called: kind=\(item.kind) preview=\(preview)")
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.kind {
        case .text:
            if let s = item.text {
                let ok = pb.setString(s, forType: .string)
                logd("AppDelegate.pick: setString -> \(ok)")
            }
        case .image:
            if let url = store.imageURL(for: item),
               let data = try? Data(contentsOf: url) {
                pb.setData(data, forType: .png)
                if let img = NSImage(data: data), let tiff = img.tiffRepresentation {
                    pb.setData(tiff, forType: .tiff)
                }
            }
        }
        monitor.ignoreChangeCount = pb.changeCount

        let target = previousApp
        previousApp = nil
        windowController.hide()
        target?.activate(options: [])
    }
}

// MARK: - Main
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
