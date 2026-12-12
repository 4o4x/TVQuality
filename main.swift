// TVQuality: shows the actual resolution of the video playing in the Apple TV app,
// over the video and in the menu bar.
//
//   TV.app -> macOS system log -> `log stream` -> Tracker -> badge
import AppKit

// MARK: - Language

enum Language: String, CaseIterable {
    case system, tr, en

    /// The choice made in the menu; by default the language of the Mac (English unless it is Turkish).
    static var chosen: Language {
        get { Language(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "language") }
    }
    static var isTurkish: Bool {
        switch chosen {
        case .tr: return true
        case .en: return false
        case .system: return Locale.preferredLanguages.first?.hasPrefix("tr") ?? false
        }
    }
    var title: String {
        switch self {
        case .system: return L("Sistem dili", "System language")
        case .tr: return "Türkçe"
        case .en: return "English"
        }
    }
}

/// Every string is written in both languages where it is used.
func L(_ tr: String, _ en: String) -> String { Language.isTurkish ? tr : en }

// MARK: - Parsing log lines

struct Quality: Equatable {
    var width: Int, height: Int
    var range: String      // SDR, PQ, HLG
    var dolbyVision: Bool
    var bitrate: Int       // average, bits per second

    /// Wide movies have their black bars cropped, so height alone is not enough.
    var name: String {
        switch max(height, width * 9 / 16) {
        case 1700...: return "4K"
        case 1300...: return "1440p"
        case 1000...: return "1080p"
        case 690...: return "720p"
        case 500...: return "540p"
        case 400...: return "480p"
        default: return "\(max(height, width * 9 / 16))p"
        }
    }
    var rangeName: String {
        if dolbyVision { return "Dolby Vision" }
        switch range {
        case "PQ": return "HDR10"
        case "HLG": return "HDR"
        default: return range
        }
    }
    var mbps: String { String(format: "%.1f Mbps", locale: Locale(identifier: L("tr_TR", "en_US")), Double(bitrate) / 1_000_000) }
    var size: String { "\(width)×\(height)" }
}

struct Playback: Equatable { var quality: Quality; var paused: Bool }

/// The TV app can have several players open at once (movie, trailer); each is tracked separately.
struct Tracker {
    private var players: [String: Playback] = [:]
    private var items: [String: String] = [:]   // player -> the video it plays
    private var order: [String] = []   // players that have played; last = most recently started

    /// The one that is playing, otherwise the most recently paused one.
    var current: Playback? {
        let known = order.reversed().compactMap { players[$0] }
        return known.first { !$0.paused } ?? known.first
    }

    private static func groups(_ pattern: String, _ s: String) -> [String]? {
        guard let re = cache[pattern] ?? (try? NSRegularExpression(pattern: pattern)) else { return nil }
        cache[pattern] = re
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
    private static var cache: [String: NSRegularExpression] = [:]

    mutating func feed(_ line: String, pid: pid_t?) {
        if let pid, !line.contains("TV[\(pid):") { return }
        guard let id = Self.groups(#"\[(0x[0-9a-f]+)\|P/"#, line)?.first else { return }
        let video = Self.groups(#"<(0x[0-9a-f]+)\|"#, line)?.first

        if line.contains("_Invalidate:") || line.contains("RemoveFromPlayQueueGuts:") {
            // If the old episode is removed after the next one has started, keep the new one.
            if let video, video != "0x0", let playing = items[id], playing != video { return }
            players[id] = nil
            items[id] = nil
            order.removeAll { $0 == id }
        } else if line.contains("started playback") || line.contains("playback switches") {
            guard let q = Self.quality(line) else { return }
            // A video that is preloaded, or skipped through while paused, has a desired rate of 0: it is not playing.
            let rate = Self.groups(#"desiredRate is (-?[0-9.]+)"#, line).flatMap { Double($0[0]) } ?? 1
            let wasPaused = players[id]?.paused ?? true
            players[id] = Playback(quality: q, paused: wasPaused)
            items[id] = video
            setRate(rate, of: id)
        } else if let r = Self.groups(#"rate set to -?[0-9.]+ .*\(desired rate (-?[0-9.]+)\)"#, line),
                  let desired = Double(r[0]) {
            // A rate of 0 while the desired rate is 1 is only buffering, not a pause.
            setRate(desired, of: id)
        }
    }

    /// A player joins the order only once it really plays, so a preloaded trailer cannot replace the movie.
    private mutating func setRate(_ desired: Double, of id: String) {
        guard let wasPaused = players[id]?.paused else { return }
        players[id]?.paused = desired == 0
        if desired != 0, wasPaused || !order.contains(id) {
            order.removeAll { $0 == id }
            order.append(id)
        }
    }

    private static func quality(_ line: String) -> Quality? {
        guard let v = groups(#"Variant \[<FigAlternate.*?\[Peak/Avg \d+/(\d+)\] \[(\d+)x(\d+)\](.*)"#, line),
              let rate = Int(v[0]), let w = Int(v[1]), let h = Int(v[2]) else { return nil }
        let range = groups(#"\[VideoRange (\w+)\]"#, v[3])?.first ?? "SDR"
        return Quality(width: w, height: h, range: range,
                       dolbyVision: v[3].contains("dvh1") || v[3].contains("dvhe"), bitrate: rate)
    }
}

// MARK: - Reading the system log

final class LogReader {
    static let predicate = """
    process == "TV" AND subsystem == "com.apple.coremedia" AND (eventMessage CONTAINS "playback switches" \
    OR eventMessage CONTAINS "started playback" OR eventMessage CONTAINS "rate set to" \
    OR eventMessage CONTAINS "fpfs_Invalidate:" OR eventMessage CONTAINS "fpfsi_Invalidate:" \
    OR eventMessage CONTAINS "fpfs_RemoveFromPlayQueueGuts:")
    """
    var onLines: (([String]) -> Void)?
    /// The stream (re)started: the history has to be read too, for the events missed in between.
    var onStart: (() -> Void)?
    /// Is the log unreadable? `onFailureChange` is called when this changes.
    private(set) var failed = false { didSet { if failed != oldValue { onFailureChange?() } } }
    var onFailureChange: (() -> Void)?

    private var stream: Process?
    private var stopped = false
    private var retryDelay = 3.0
    // For testing only: run another command in place of `log`.
    private let tool = ProcessInfo.processInfo.environment["TVQUALITY_LOG"] ?? "/usr/bin/log"

    private func launch(_ args: [String], lines: @escaping ([String]) -> Void,
                        exit: @escaping () -> Void) -> Process? {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args + ["--style", "compact", "--predicate", Self.predicate]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        var rest = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                DispatchQueue.main.async(execute: exit)
                return
            }
            rest.append(d)
            guard let nl = rest.lastIndex(of: 10) else { return }
            let text = String(decoding: rest[rest.startIndex...nl], as: UTF8.self)
            rest = Data(rest[rest.index(after: nl)...])
            let out = text.split(separator: "\n").map(String.init)
            DispatchQueue.main.async { lines(out) }
        }
        do { try p.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        return p
    }

    func startStream() {
        let began = Date()
        let p = launch(["stream"], lines: { [weak self] in self?.onLines?($0) }, exit: { [weak self] in
            self?.streamEnded(after: Date().timeIntervalSince(began))
        })
        stream = p
        guard let p else { return streamEnded(after: 0) }
        // Without permission `log` exits at once; if it is still running after 2 seconds, it can read.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.stream === p, p.isRunning, !self.stopped else { return }
            self.failed = false
            self.retryDelay = 3
            self.onStart?()
        }
    }

    private func streamEnded(after seconds: TimeInterval) {
        guard !stopped else { return }
        if seconds < 2 { failed = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self, !self.stopped else { return }
            self.startStream()
        }
        retryDelay = min(retryDelay * 2, 60)
    }

    /// Finds the current state from the past when the app is opened in the middle of a movie.
    func history(_ done: @escaping ([String]) -> Void) {
        var all: [String] = []
        if launch(["show", "--last", "6h"], lines: { all += $0 }, exit: { done(all) }) == nil { done([]) }
    }

    func stop() { stopped = true; stream?.terminate() }
}

// MARK: - The badge over the video

final class Badge {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
    private let label = NSTextField(labelWithString: "")
    private let box = NSView()

    init() {
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        box.layer?.cornerRadius = 9
        label.maximumNumberOfLines = 2
        box.addSubview(label)
        panel.contentView = box
    }

    func set(_ p: Playback, detailed: Bool) {
        let s = NSMutableAttributedString(string: p.quality.name, attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .bold), .foregroundColor: NSColor.white])
        if detailed {
            s.append(NSAttributedString(string: "  \(p.quality.rangeName)\n\(p.quality.size)  ·  \(p.quality.mbps)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.85)]))
        }
        label.attributedStringValue = s
        let t = label.fittingSize
        label.frame = NSRect(x: 12, y: 7, width: ceil(t.width), height: ceil(t.height))
        panel.setContentSize(NSSize(width: ceil(t.width) + 24, height: ceil(t.height) + 14))
        panel.alphaValue = p.paused ? 0.6 : 1
    }

    var size: NSSize { panel.frame.size }
    func show(at origin: NSPoint) {
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    func hide() { if panel.isVisible { panel.orderOut(nil) } }
}

/// Single-colour version of the logo: a circle with a blurred left half and a sharp right half.
/// It is a template image, so macOS colours it for a light or dark menu bar.
let menuBarLogo: NSImage = {
    let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
        guard let c = NSGraphicsContext.current?.cgContext else { return false }
        let circle = CGRect(x: 4, y: 3, width: 12, height: 12)
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: 0, width: 10, height: 18))
        let fade = [1, 0.85, 0.5, 0.15, 0].map { CGColor(gray: 0, alpha: $0) } as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: fade, locations: [0, 0.28, 0.55, 0.82, 1]) {
            let mid = CGPoint(x: 10, y: 9)
            c.drawRadialGradient(g, startCenter: mid, startRadius: 2.5, endCenter: mid, endRadius: 9, options: .drawsBeforeStartLocation)
        }
        c.restoreGState()
        c.clip(to: CGRect(x: 10, y: 0, width: 10, height: 18))
        c.setFillColor(.black)
        c.fillEllipse(in: circle)
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "TVQuality"
    return image
}()

enum Corner: String, CaseIterable {
    case topRight, topLeft, bottomRight, bottomLeft

    var title: String {
        switch self {
        case .topRight: return L("Sağ üst", "Top right")
        case .topLeft: return L("Sol üst", "Top left")
        case .bottomRight: return L("Sağ alt", "Bottom right")
        case .bottomLeft: return L("Sol alt", "Bottom left")
        }
    }

    /// Where the badge goes, in screen coordinates with (0,0) at the top left.
    func rect(in w: CGRect, size: CGSize) -> CGRect {
        let m: CGFloat = 28
        let left = self == .topLeft || self == .bottomLeft
        let top = self == .topLeft || self == .topRight
        // Stay clear of the title bar at the top and the playback controls at the bottom.
        return CGRect(x: left ? w.minX + m : w.maxX - m - size.width,
                      y: top ? w.minY + m + 12 : w.maxY - m - size.height,
                      width: size.width, height: size.height)
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let reader = LogReader()
    private let badge = Badge()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let defaults = UserDefaults.standard
    private var tracker = Tracker()
    private var early: [String]? = []     // live lines that arrive while the history is loading
    private var loads = 0                 // only the most recently started history read counts
    private var shown: Playback?
    private var changedAt = Date.distantPast
    private var timer: Timer?
    private var tvPID: pid_t?
    private var sigterm: DispatchSourceSignal?

    private var overlayOn: Bool { defaults.bool(forKey: "overlay") }
    private var detailed: Bool { defaults.bool(forKey: "detailed") }
    private var brief: Bool { defaults.bool(forKey: "brief") }
    private var corner: Corner { Corner(rawValue: defaults.string(forKey: "corner") ?? "") ?? .topRight }

    func applicationDidFinishLaunching(_ n: Notification) {
        defaults.register(defaults: ["overlay": true, "detailed": true, "brief": false])
        tvPID = findTV()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        reader.onLines = { [weak self] in self?.receive($0) }
        reader.onStart = { [weak self] in self?.load() }
        reader.onFailureChange = { [weak self] in self?.refresh() }
        reader.startStream()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.tvChanged() }
        }
        // Leave no `log` process behind when the app is terminated from outside.
        signal(SIGTERM, SIG_IGN)
        sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigterm?.setEventHandler { NSApp.terminate(nil) }
        sigterm?.resume()
        refresh()
    }

    func applicationWillTerminate(_ n: Notification) { reader.stop() }

    private func findTV() -> pid_t? {
        // For testing only: watch another process as if it were TV.
        if let s = ProcessInfo.processInfo.environment["TVQUALITY_PID"] { return pid_t(s) }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TV").first?.processIdentifier
    }

    private func tvChanged() {
        let pid = findTV()
        guard pid != tvPID else { return }
        tvPID = pid
        tracker = Tracker()
        refresh()
    }

    /// Reads the history and rebuilds the state; live lines that arrive meanwhile are added at the end.
    private func load() {
        loads += 1
        let this = loads
        if early == nil { early = [] }
        reader.history { [weak self] old in
            guard let self, this == self.loads else { return }
            let lines = old + (self.early ?? [])
            self.early = nil
            self.tracker = Tracker()
            lines.forEach { self.tracker.feed($0, pid: self.tvPID ?? -1) }
            self.refresh()
        }
    }

    private func receive(_ lines: [String]) {
        early?.append(contentsOf: lines)
        if tvPID == nil { tvPID = findTV() }
        lines.forEach { tracker.feed($0, pid: tvPID ?? -1) }
        refresh()
    }

    private func refresh() {
        let now = reader.failed ? nil : tracker.current
        if now != shown { changedAt = Date() }
        shown = now
        item.button?.image = now != nil ? nil : reader.failed
            ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "TVQuality") : menuBarLogo
        item.button?.title = now?.quality.name ?? ""
        if let now { badge.set(now, detailed: detailed) }
        place()
        updateTimer()
    }

    private var badgeWanted: Bool {
        overlayOn && shown != nil && (!brief || Date().timeIntervalSince(changedAt) < 6)
    }

    /// Follows the window only while the badge is on screen, and less often while paused.
    private func updateTimer() {
        let interval: TimeInterval? = badgeWanted ? (shown?.paused == true ? 1.5 : 0.4) : nil
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        timer = interval.map { s in
            let t = Timer(timeInterval: s, repeats: true) { [weak self] _ in
                self?.place()
                self?.updateTimer()
            }
            RunLoop.main.add(t, forMode: .common)
            return t
        }
    }

    /// Puts the badge in the corner of the TV window; hides it when the window is not visible or is covered there.
    private func place() {
        guard badgeWanted, let pid = tvPID,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]],
              let primary = NSScreen.screens.first else { return badge.hide() }

        // In picture in picture PIPAgent draws the movie, not TV; the TV window has no movie in it.
        if let pip = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.PIPAgent").first?.processIdentifier,
           list.contains(where: {
               $0[kCGWindowOwnerPID as String] as? pid_t == pip
                   && (($0[kCGWindowBounds as String] as? [String: Any])?["Width"] as? Double ?? 0) > 100
           }) { return badge.hide() }

        let windows = list.compactMap { w -> (pid: pid_t, rect: CGRect)? in
            guard w[kCGWindowLayer as String] as? Int == 0, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let p = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b) else { return nil }
            return (p, r)
        }
        guard let tv = windows.enumerated().filter({ $0.element.pid == pid && $0.element.rect.width > 300 && $0.element.rect.height > 160 })
            .max(by: { $0.element.rect.width * $0.element.rect.height < $1.element.rect.width * $1.element.rect.height })
        else { return badge.hide() }

        // If the window runs off the screen, use the corner of its visible part.
        let visible = NSScreen.screens
            .map { CGRect(x: $0.frame.minX, y: primary.frame.height - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
                .intersection(tv.element.rect) }
            .max { $0.width * $0.height < $1.width * $1.height } ?? .zero
        let r = corner.rect(in: visible, size: badge.size)
        guard visible.contains(r) else { return badge.hide() }
        // The list is ordered front to back: windows before TV are above it.
        if windows[..<tv.offset].contains(where: { $0.pid != pid && $0.rect.intersects(r) }) { return badge.hide() }
        badge.show(at: NSPoint(x: r.minX, y: primary.frame.height - r.maxY))
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ s: String) { menu.addItem(withTitle: s, action: nil, keyEquivalent: "") }
        func toggle(_ title: String, _ key: String) {
            let i = menu.addItem(withTitle: title, action: #selector(flip(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = key; i.state = defaults.bool(forKey: key) ? .on : .off
        }
        if reader.failed {
            info(L("Sistem günlüğü okunamıyor", "Can't read the system log"))
            info(L("Yönetici hesabı gerekebilir", "An admin account may be required"))
        } else if let p = shown {
            info("\(p.quality.name)  (\(p.quality.size))\(p.paused ? L("  duraklatıldı", "  paused") : "")")
            info("\(p.quality.rangeName), \(L("ortalama", "average")) \(p.quality.mbps)")
        } else {
            info(early != nil ? L("Aranıyor…", "Searching…") : L("Şu an oynayan video yok", "No video playing"))
        }
        menu.addItem(.separator())
        toggle(L("Filmin üstünde göster", "Show over the movie"), "overlay")
        toggle(L("Ayrıntıları göster", "Show details"), "detailed")
        toggle(L("Kısa süre göster (6 saniye)", "Show briefly (6 seconds)"), "brief")
        let sub = NSMenu()
        for c in Corner.allCases {
            let i = sub.addItem(withTitle: c.title, action: #selector(pick(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = c.rawValue; i.state = c == corner ? .on : .off
        }
        menu.addItem(withTitle: L("Konum", "Position"), action: nil, keyEquivalent: "").submenu = sub
        let languages = NSMenu()
        for l in Language.allCases {
            let i = languages.addItem(withTitle: l.title, action: #selector(pickLanguage(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = l.rawValue; i.state = l == .chosen ? .on : .off
        }
        menu.addItem(withTitle: L("Dil", "Language"), action: nil, keyEquivalent: "").submenu = languages
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Çık", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func flip(_ i: NSMenuItem) {
        guard let k = i.representedObject as? String else { return }
        defaults.set(!defaults.bool(forKey: k), forKey: k)
        changedAt = Date()
        refresh()
    }
    @objc private func pick(_ i: NSMenuItem) {
        defaults.set(i.representedObject, forKey: "corner")
        changedAt = Date()
        refresh()
    }
    @objc private func pickLanguage(_ i: NSMenuItem) {
        Language.chosen = Language(rawValue: i.representedObject as? String ?? "") ?? .system
        refresh()
    }
}

// `TVQuality --parse file`: prints the state changes in a saved log (opens no interface).
if CommandLine.arguments.last == "--menu" {
    let m = NSMenu(), a = App()
    a.menuNeedsUpdate(m)
    for i in m.items { print(i.isSeparatorItem ? "---" : i.title, i.submenu.map { "> " + $0.items.map { ($0.state == .on ? "✓" : "") + $0.title }.joined(separator: " | ") } ?? "") }
} else if CommandLine.arguments.last == "--predicate" {
    print(LogReader.predicate)
} else if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--parse" {
    var t = Tracker(), last: Playback?
    for line in try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8).split(separator: "\n") {
        t.feed(String(line), pid: nil)
        guard t.current != last else { continue }
        last = t.current
        let state = last.map { "\($0.quality.name) \($0.quality.size) \($0.quality.rangeName) \($0.quality.mbps)\($0.paused ? L(" [duraklatıldı]", " [paused]") : "")" }
        print(line.prefix(19), state ?? "-")
    }
} else {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
