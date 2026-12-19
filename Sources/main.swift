// LakeLava — DynamicLake plugin
// แท็บ: Windows · Arrange · Clipboard · Calendar · Mic Mute · Close All · Quick Notes · Translate (TH⇄EN) · Screenshot
// Build: ./build.sh  (macOS 14+, Xcode Command Line Tools)

import AppKit
import ApplicationServices
import CoreAudio
import EventKit
import Foundation
import ImageIO
import ScreenCaptureKit
import Vision

// MARK: - Logging (~/Library/Application Support/LakeLava/lakelava.log)

let supportDir: URL = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LakeLava", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()
let logURL = supportDir.appendingPathComponent("lakelava.log")

func log(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    FileHandle.standardError.write(("[LakeLava] " + line).data(using: .utf8)!)
    let fm = FileManager.default
    if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 300_000 {
        try? fm.removeItem(at: logURL)
    }
    if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
    if let h = try? FileHandle(forWritingTo: logURL) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    }
}

// MARK: - Socket link (4-byte big-endian length + UTF-8 JSON)

final class Link {
    let fd: Int32
    private let writeQueue = DispatchQueue(label: "lakelava.write")

    init?(path: String) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        if fd < 0 { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let cap = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < cap else { close(fd); return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let fdCopy = fd
        let r = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fdCopy, $0, len) }
        }
        if r != 0 { close(fd); return nil }
    }

    @discardableResult
    func send(_ obj: [String: Any]) -> Int {
        guard let body = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else {
            log("JSON encode failed"); return 0
        }
        let n = UInt32(body.count)
        var frame = Data([UInt8((n >> 24) & 0xff), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        frame.append(body)
        let payload = frame
        let fdCopy = fd
        writeQueue.async {
            payload.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var off = 0
                while off < raw.count {
                    let w = write(fdCopy, base.advanced(by: off), raw.count - off)
                    if w <= 0 { log("socket closed (write)"); exit(0) }
                    off += w
                }
            }
        }
        return body.count
    }

    func startReading(_ handler: @escaping ([String: Any]) -> Void) {
        let fdCopy = fd
        Thread.detachNewThread {
            func readExact(_ n: Int) -> Data? {
                var buf = [UInt8](repeating: 0, count: n)
                var off = 0
                while off < n {
                    let r = buf.withUnsafeMutableBytes { read(fdCopy, $0.baseAddress!.advanced(by: off), n - off) }
                    if r <= 0 { return nil }
                    off += r
                }
                return Data(buf)
            }
            while true {
                guard let h = readExact(4) else { log("socket closed (read)"); exit(0) }
                let len = Int(h[0]) << 24 | Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
                guard len > 0, len < 4_000_000, let body = readExact(len) else { continue }
                if let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] {
                    DispatchQueue.main.async { handler(obj) }
                }
            }
        }
    }
}

// MARK: - Strings (ไทย / อังกฤษ ตามภาษาเครื่อง)

let isThai = (Locale.preferredLanguages.first ?? "").hasPrefix("th")
func T(_ th: String, _ en: String) -> String { isThai ? th : en }

// MARK: - Component helpers

typealias J = [String: Any]

func text(_ s: String, style: String? = nil, weight: String? = nil, tint: String? = nil) -> J {
    var o: J = ["type": "text", "text": s.isEmpty ? " " : s]
    if let style { o["style"] = style }
    if let weight { o["weight"] = weight }
    if let tint { o["tint"] = tint }
    return o
}
func sym(_ name: String, size: Int? = nil, tint: String? = nil, action: String? = nil, tip: String? = nil) -> J {
    var o: J = ["type": "image", "source": "sfSymbol", "systemImage": name]
    if let size { o["size"] = size }
    if let tint { o["tint"] = tint }
    if let action { o["actionID"] = action }
    if let tip { o["title"] = short(tip, 40) }
    return o
}
func plainButton(_ symbol: String, _ action: String, tint: String = "gray", size: Int = 16) -> J {
    ["type": "button", "systemImage": symbol, "actionID": action, "shape": "plain", "tint": tint, "size": size]
}
func pillButton(_ title: String, _ action: String, symbol: String? = nil, tint: String = "blue", destructive: Bool = false) -> J {
    var o: J = ["type": "button", "title": short(title, 30), "actionID": action, "shape": "roundedRect", "tint": tint]
    if let symbol { o["systemImage"] = symbol }
    if destructive { o["role"] = "destructive" }
    return o
}
func hstack(_ c: [J], spacing: Int? = nil) -> J {
    var o: J = ["type": "hstack", "children": Array(c.prefix(16))]
    if let spacing { o["spacing"] = spacing }
    return o
}
func vstack(_ c: [J], spacing: Int? = nil, alignment: String = "leading") -> J {
    var o: J = ["type": "vstack", "children": Array(c.prefix(16)), "alignment": alignment]
    if let spacing { o["spacing"] = spacing }
    return o
}
func scroll(_ c: [J], spacing: Int = 6) -> J {
    ["type": "scroll", "softFade": "both", "spacing": spacing, "children": Array(c.prefix(50))]
}
func spacer(_ length: Int? = nil) -> J {
    var o: J = ["type": "spacer"]
    if let length { o["length"] = length }
    return o
}
func countComponents(_ c: [J]) -> Int {
    c.reduce(0) { acc, j in acc + 1 + countComponents((j["children"] as? [J]) ?? []) }
}

func short(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }
func oneLine(_ s: String, _ n: Int = 80) -> String {
    short(s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " "), n)
}
/// ตัดข้อความเป็นหลายบรรทัด (text ใน lake แสดงได้บรรทัดเดียว)
func wrap(_ s: String, width: Int, maxLines: Int) -> [String] {
    var lines: [String] = []
    for para in s.components(separatedBy: .newlines) where !para.trimmingCharacters(in: .whitespaces).isEmpty {
        var cur = ""
        for word in para.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            var w = word
            while w.count > width {                     // คำยาว / ภาษาไทยที่ไม่มีช่องว่าง
                if !cur.isEmpty { lines.append(cur); cur = "" }
                lines.append(String(w.prefix(width))); w = String(w.dropFirst(width))
            }
            if cur.isEmpty { cur = w }
            else if cur.count + 1 + w.count <= width { cur += " " + w }
            else { lines.append(cur); cur = w }
        }
        if !cur.isEmpty { lines.append(cur) }
    }
    if lines.count > maxLines {
        lines = Array(lines.prefix(maxLines))
        lines[maxLines - 1] = String(lines[maxLines - 1].prefix(max(1, width - 1))) + "…"
    }
    return lines
}

func iconB64(_ path: String?, px: Int, cache: inout [String: String]) -> String {
    let key = "\(path ?? "-")|\(px)"
    if let c = cache[key] { return c }
    let img: NSImage = path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSImage()
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    img.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    let b64 = rep.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
    cache[key] = b64
    return b64
}

// MARK: - CoreAudio (ไมโครโฟน)

enum Audio {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
                     _ elem: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: elem)
    }

    static func get<V>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ initial: V) -> V? {
        var a = a
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var v = initial
        var size = UInt32(MemoryLayout<V>.size)
        let err = withUnsafeMutableBytes(of: &v) { buf in
            AudioObjectGetPropertyData(obj, &a, 0, nil, &size, buf.baseAddress!)
        }
        return err == noErr ? v : nil
    }

    static func settable(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress) -> Bool {
        var a = a
        guard AudioObjectHasProperty(obj, &a) else { return false }
        var s: DarwinBoolean = false
        return AudioObjectIsPropertySettable(obj, &a, &s) == noErr && s.boolValue
    }

    @discardableResult
    static func set<V>(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress, _ value: V) -> Bool {
        var a = a
        guard settable(obj, a) else { return false }
        var v = value
        let err = withUnsafeBytes(of: &v) { buf in
            AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<V>.size), buf.baseAddress!)
        }
        return err == noErr
    }

    static var defaultInput: AudioDeviceID? {
        let id = get(system, addr(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal), AudioDeviceID(0))
        return (id ?? 0) == 0 ? nil : id
    }

    static func name(_ dev: AudioDeviceID) -> String {
        var a = addr(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &name) == noErr, let n = name else { return "Microphone" }
        return n.takeRetainedValue() as String
    }

    static func inputDevices() -> [AudioDeviceID] {
        var a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { dev in
            var sa = addr(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
            var s: UInt32 = 0
            return AudioObjectGetPropertyDataSize(dev, &sa, 0, nil, &s) == noErr && s > 0
        }
    }

    static func setDefaultInput(_ dev: AudioDeviceID) {
        set(system, addr(kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal), dev)
    }

    static func muteAddr() -> AudioObjectPropertyAddress { addr(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput) }

    static func hwMute(_ dev: AudioDeviceID) -> Bool? {
        guard settable(dev, muteAddr()) else { return nil }
        return get(dev, muteAddr(), UInt32(0)).map { $0 != 0 }
    }

    /// ระดับเสียงเข้า 0…1 (ลอง element main ก่อน แล้วค่อยช่อง 1)
    static func volume(_ dev: AudioDeviceID) -> Float32? {
        for el in [kAudioObjectPropertyElementMain, 1] {
            if let v = get(dev, addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, el), Float32(0)) { return v }
        }
        return nil
    }

    static func canSetVolume(_ dev: AudioDeviceID) -> Bool {
        [kAudioObjectPropertyElementMain, 1].contains {
            settable(dev, addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, $0))
        }
    }

    static func setVolume(_ dev: AudioDeviceID, _ v: Float32) {
        let v = max(0, min(1, v))
        if set(dev, addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain), v) { return }
        for el: AudioObjectPropertyElement in [1, 2] {
            set(dev, addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput, el), v)
        }
    }
}

// MARK: - Private AX helper (แบบเดียวกับ AltTab / Rectangle) — map AX window → CGWindowID

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

// MARK: - Models

struct Clip: Codable {
    var id: Int
    var kind: String        // "text" | "file" | "image"
    var text: String
    var path: String?
    var image: String?
    var pinned: Bool
    var date: Date
}

struct Item {
    let windowID: CGWindowID?      // nil = แอปที่ไม่มีหน้าต่างบนจอ
    let pid: pid_t
    let appName: String
    let title: String
    let bounds: CGRect
    let bundlePath: String?
    var target: String { windowID.map { "w\($0)" } ?? "a\(pid)" }
}

final class ThumbBox: @unchecked Sendable { var dict: [CGWindowID: Data] = [:] }

/// หน้าต่างที่จัดได้ (พิกัด AX: จุดเริ่มบนซ้ายของจอหลัก)
struct WinRef {
    let id: CGWindowID
    let pid: pid_t
    let el: AXUIElement
    let frame: CGRect
    let title: String
    let bundle: String
    let index: Int          // ลำดับในหน้าต่างมาตรฐานของแอปนั้น
}

/// เลย์เอาต์ที่บันทึกไว้ (เก็บแยกใน layouts.json)
struct SavedWin: Codable { var bundle: String; var title: String; var index: Int; var x: Double; var y: Double; var w: Double; var h: Double }
struct SavedLayout: Codable { var date: Date; var wins: [SavedWin] }

/// ชุดจัดหลายแอปที่เคยใช้ (จำเป็นแอป → กดซ้ำได้ เปิดแอปให้ถ้ายังไม่เปิด) เก็บใน recents.json
struct RecentApp: Codable { var bundle: String; var name: String; var title: String }
struct RecentSet: Codable { var preset: String; var apps: [RecentApp?] }

// MARK: - Persistent state

struct Note: Codable { var id: Int; var text: String; var pinned: Bool; var date: Date }
struct Translation: Codable { var source: String; var result: String; var target: String; var date: Date }
struct State: Codable {
    var lastTab = "win"
    var savedVolume: Float32 = 0.75
    var keepBundles: [String] = []
    var notes: [Note] = []
    var nextNoteID = 1
    var translations: [Translation] = []
}

// MARK: - Plugin

final class LakeLava {
    let link: Link
    let env = ProcessInfo.processInfo.environment
    let features: Set<String>
    let fm = FileManager.default
    var state = State()
    var stateURL: URL { supportDir.appendingPathComponent("state.json") }

    // settings
    var startTab = "last"
    var micIndicator = true
    var autoCopyTranslation = true
    var shotAction = ""          // "" = ตามค่าใน CleanShot
    var settingsMTime: Date?

    // runtime
    var tab = "win"
    var lakeVisible = false
    var renderPending = false
    var lakeSeq = 0
    var iconCache: [String: String] = [:]
    var micSnapshot = ""
    var micActivityShown = false
    var confirmQuit = false
    var copiedKey: String?         // แถวที่เพิ่งกดคัดลอก (แสดงเครื่องหมายถูกชั่วครู่)
    var confirmClear: String?      // "notes" | "tr" ระหว่างรอยืนยันลบทั้งหมด
    var translating = false
    var trError: String?
    var qrResult: String?

    // clipboard
    var clips: [Clip] = []
    var nextClipID = 1
    var lastChange = NSPasteboard.general.changeCount
    var historySize = 15
    var autoPaste = false
    var imagesDir: URL { supportDir.appendingPathComponent("images", isDirectory: true) }
    var clipsFile: URL { supportDir.appendingPathComponent("clips.json") }

    // calendar
    let store = EKEventStore()
    let cal = Calendar.current
    var calState = "unknown"   // unknown | granted | denied | needRequest
    var selectedDay = Calendar.current.startOfDay(for: Date())
    var lastDay = Calendar.current.startOfDay(for: Date())
    var dayEvents: [EKEvent] = []
    var monthEventDays: Set<Int> = []
    var cellCache: [String: String] = [:]
    var maxEvents = 8

    // windows
    var winItems: [Item] = []
    var thumbs: [CGWindowID: Data] = [:]
    var slotSent: [Int: (CGWindowID, Int)] = [:]
    var capturing = false
    var captureBroken = false
    var clickMode = "switch"   // switch | fill | native
    var showApps = true
    var maxItems = 12

    // arrange (จัดหน้าต่าง)
    var arrGap = 0
    var arrClose = true
    var lastFrontPID: pid_t?
    var undoStack: [[(AXUIElement, CGRect)]] = []
    var layouts: [String: SavedLayout] = [:]
    var layoutIconCache: [String: String] = [:]
    var arrPreset = "lr"                 // ชุดจัดหลายแอปที่เลือกอยู่
    var arrPicks: [CGWindowID] = []      // หน้าต่างของแต่ละช่อง (0 = ว่าง)
    var arrCands: [WinRef] = []          // หน้าต่างที่เลือกได้ (เรียงตามที่ใช้ล่าสุด)
    var layoutsFile: URL { supportDir.appendingPathComponent("layouts.json") }
    var recents: [RecentSet] = []        // ชุดที่เคยจัด ล่าสุดอยู่หน้า (สูงสุด 8)
    var recentsFile: URL { supportDir.appendingPathComponent("recents.json") }
    var recentBusy = false
    var arrDiag = ""                     // ผลการหาหน้าต่างล่าสุด (แสดงเมื่อหาไม่เจอ)
    var restoreMap: [CGWindowID: (orig: CGRect, applied: CGRect)] = [:]   // ตำแหน่งก่อนจัด (Restore แบบ Rectangle)

    var settingsKey: String {
        "\(startTab)|\(micIndicator)|\(autoCopyTranslation)|\(shotAction)|\(historySize)|\(autoPaste)|\(maxEvents)|\(clickMode)|\(showApps)|\(maxItems)|\(arrGap)|\(arrClose)"
    }

    let tabs: [(id: String, symbol: String, title: String)] = [
        ("win", "rectangle.stack", T("หน้าต่าง", "Windows")),
        ("arr", "uiwindow.split.2x1", T("จัดหน้าต่าง", "Arrange Windows")),
        ("paste", "doc.on.clipboard", T("คลิปบอร์ด", "Clipboard")),
        ("cal", "calendar", T("ปฏิทิน", "Calendar")),
        ("mic", "mic.fill", T("ไมโครโฟน", "Microphone")),
        ("close", "xmark.square", T("ปิดแอปทั้งหมด", "Close All Apps")),
        ("notes", "note.text", T("โน้ตด่วน", "Quick Notes")),
        ("tr", "character.bubble", T("แปล ไทย ⇄ อังกฤษ", "Translate TH ⇄ EN")),
        ("shot", "camera.viewfinder", T("แคปหน้าจอ", "Screenshot")),
    ]

    init(link: Link) {
        self.link = link
        features = Set((ProcessInfo.processInfo.environment["DYNAMICLAKE_PLUGIN_FEATURES"] ?? "")
            .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) })
    }

    var hasLayout: Bool { features.contains("lakeLayout") }

    func start() {
        log("start; features=\(features.sorted().joined(separator: ",")) ax=\(AXIsProcessTrusted())")
        migrate()
        loadState()
        loadClips()
        loadLayouts()
        loadRecents()
        loadSettings()
        if let f = NSWorkspace.shared.frontmostApplication, !isLakeApp(f) { lastFrontPID = f.processIdentifier }
        tab = startTab == "last" ? state.lastTab : startTab
        link.startReading { [weak self] m in self?.handle(m) }

        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.pollMic() }
        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.loadSettings() {
                self.trimClips(); self.saveClips(); self.updateMicActivity()
                if self.tab == "win" { self.refreshWindows() }
                self.scheduleRender()
            }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                  NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                  NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                if self.tab == "arr" && self.lakeVisible { self.refreshCandsAsync() }
                if self.tab == "close" || self.tab == "arr" { self.scheduleRender() }
                if self.tab == "win" { self.refreshWindows() }
            }
        }
        // จำแอปล่าสุดที่ผู้ใช้ใช้อยู่ (เป้าหมายของแท็บจัดหน้าต่าง)
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.activationPolicy == .regular, !self.isLakeApp(app) { self.lastFrontPID = app.processIdentifier }
        }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.refreshEvents()
            if self.tab == "cal" { self.scheduleRender() }
        }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.pollPasteboard() }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.minuteTick() }
        setupCalendarAccess()
        if tab == "win" { refreshWindows() }
        micSnapshot = micKey()
        updateMicActivity()
        render()
    }

    // MARK: state & settings

    func loadState() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: stateURL), let s = try? dec.decode(State.self, from: d) { state = s }
    }
    func saveState() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(state) { try? d.write(to: stateURL, options: .atomic) }
    }

    @discardableResult
    func loadSettings() -> Bool {
        var values: [String: Any]?
        if let p = env["DYNAMICLAKE_PLUGIN_SETTINGS_PATH"] {
            let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date
            if settingsMTime != nil, m == settingsMTime { return false }
            settingsMTime = m
            if let d = fm.contents(atPath: p), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                values = o["values"] as? [String: Any]
            }
        }
        if values == nil, let s = env["DYNAMICLAKE_PLUGIN_SETTINGS_JSON"], let d = s.data(using: .utf8),
           let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            values = (o["values"] as? [String: Any]) ?? o
        }
        guard let v = values else { return false }
        let old = settingsKey
        if let s = v["startTab"] as? String {
            let map = ["Last Used": "last", "Arrange": "arr", "Microphone": "mic", "Close All": "close", "Quick Notes": "notes",
                       "Translate": "tr", "Screenshot": "shot", "Windows": "win", "Clipboard": "paste", "Calendar": "cal"]
            startTab = map[s] ?? "last"
        }
        if let b = v["micIndicator"] as? Bool { micIndicator = b }
        if let b = v["autoCopyTranslation"] as? Bool { autoCopyTranslation = b }
        if let s = v["shotAction"] as? String {
            let map = ["CleanShot Default": "", "Copy": "copy", "Save": "save", "Annotate": "annotate", "Pin": "pin", "Upload": "upload"]
            shotAction = map[s] ?? ""
        }
        if let n = v["historySize"] as? NSNumber { historySize = max(5, min(20, n.intValue)) }
        if let b = v["autoPaste"] as? Bool { autoPaste = b }
        if let n = v["maxEvents"] as? NSNumber { maxEvents = max(2, min(10, n.intValue)) }
        if let s = v["windowClick"] as? String {
            clickMode = s.hasPrefix("Native") ? "native" : (s.hasPrefix("Fill") ? "fill" : "switch")
        }
        if let b = v["showApps"] as? Bool { showApps = b }
        if let n = v["maxItems"] as? NSNumber { maxItems = max(4, min(14, n.intValue)) }
        if let n = v["arrangeGap"] as? NSNumber { arrGap = max(0, min(40, n.intValue)) }
        if let b = v["arrangeClose"] as? Bool { arrClose = b }
        return old != settingsKey
    }

    // MARK: messages

    func handle(_ m: [String: Any]) {
        switch m["type"] as? String {
        case "action":
            handleAction(m["actionID"] as? String ?? "", value: (m["value"] as? NSNumber)?.doubleValue)
        case "lakeOpened":
            lakeVisible = true; confirmQuit = false; confirmClear = nil
            captureBroken = false          // ลองใหม่ เผื่อเพิ่งให้สิทธิ์ Screen Recording
            if tab == "cal" { refreshEvents() }
            if tab == "win" { refreshWindows(); captureThumbnails() }
            if tab == "arr" { refreshCandsAsync() }
            scheduleRender()
        case "lakeClosed":
            lakeVisible = false; confirmQuit = false; confirmClear = nil
            let today = cal.startOfDay(for: Date())
            if selectedDay != today { selectedDay = today; refreshEvents(); scheduleRender() }
        case "response":
            let rid = m["requestID"] as? String ?? ""
            if rid == "perm-cal" {
                let status = m["permissionStatus"] as? String
                if status == "granted" { requestEventKit() }
                else { calState = status == "denied" ? "denied" : "needRequest"; scheduleRender() }
            }
            if rid == "perm-ax" { scheduleRender() }
            if let ok = m["ok"] as? Bool, !ok { log("response error: \(m)") }
        case "error":
            log("error: \(m["error"] ?? m)")
        default: break
        }
    }

    func handleAction(_ a: String, value: Double?) {
        log("action \(a)")
        let p = a.split(separator: ":", maxSplits: 2).map(String.init)
        guard p.count >= 2 else { return }
        let arg = p.count > 2 ? p[2] : ""
        switch (p[0], p[1]) {
        case ("tab", _):
            tab = p[1]; state.lastTab = tab; saveState(); confirmQuit = false; confirmClear = nil
            if tab == "cal" { refreshEvents() }
            if tab == "win" { refreshWindows(); captureThumbnails() }
            if tab == "arr" { refreshCandsAsync() }
            scheduleRender()

        // Mic
        case ("mic", "toggle"): toggleMic()
        case ("mic", "vol"):
            if let dev = Audio.defaultInput, let value {
                Audio.setVolume(dev, Float32(value))
                if value > 0.02 { state.savedVolume = Float32(value); saveState() }
                pollMic(force: true)
            }
        case ("mic", "dev"):
            if let id = UInt32(arg) { Audio.setDefaultInput(AudioDeviceID(id)); pollMic(force: true) }

        // Close all
        case ("close", "ask"): requestAccessibilityIfNeeded(); confirmQuit = true; scheduleRender()
        case ("close", "cancel"): confirmQuit = false; scheduleRender()
        case ("close", "confirm"): confirmQuit = false; quitAll()
        case ("close", "one"):
            requestAccessibilityIfNeeded()
            if let pid = Int32(arg), let app = NSRunningApplication(processIdentifier: pid) { quitGracefully(app) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.scheduleRender() }
        case ("close", "force"):
            if let pid = Int32(arg), let app = NSRunningApplication(processIdentifier: pid) {
                let ok = app.forceTerminate()
                log("forceTerminate \(app.localizedName ?? "?") pid=\(pid) -> \(ok)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.scheduleRender() }
        case ("close", "keep"):
            if let pid = Int32(arg), let bid = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                if let i = state.keepBundles.firstIndex(of: bid) { state.keepBundles.remove(at: i) } else { state.keepBundles.append(bid) }
                saveState(); scheduleRender()
            }

        // Notes
        case ("note", "new"):
            promptText(title: T("โน้ตด่วน", "Quick Note"), message: T("พิมพ์โน้ต:", "Type a note:"), initial: "") { s in
                guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                self.addNote(s)
                self.flash(id: "note", symbol: "note.text", tint: "yellow", message: T("บันทึกโน้ตแล้ว", "Note saved") + ": " + oneLine(s, 50))
            }
        case ("note", "clip"):
            if let s = NSPasteboard.general.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                addNote(String(s.prefix(20_000)))
            }
        case ("note", "copy"):
            if let n = note(arg) { copy(n.text); markCopied("note-\(n.id)") }
        case ("note", "edit"):
            if let n = note(arg) {
                promptText(title: T("แก้ไขโน้ต", "Edit Note"), message: T("แก้ไขโน้ต:", "Edit note:"), initial: n.text) { s in
                    guard let s, let i = self.state.notes.firstIndex(where: { $0.id == n.id }) else { return }
                    self.state.notes[i].text = s; self.saveState(); self.scheduleRender()
                }
            }
        case ("note", "pin"):
            if let i = state.notes.firstIndex(where: { String($0.id) == arg }) {
                state.notes[i].pinned.toggle(); saveState(); scheduleRender()
            }
        case ("note", "del"):
            state.notes.removeAll { String($0.id) == arg }; saveState(); scheduleRender()

        // Translate
        case ("tr", "clip"):
            if let s = NSPasteboard.general.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translate(String(s.prefix(1_800)), announce: false)
            } else { trError = T("คลิปบอร์ดไม่มีข้อความ", "Clipboard has no text"); scheduleRender() }
        case ("tr", "type"):
            promptText(title: T("แปลภาษา", "Translate"), message: T("พิมพ์ข้อความ (ไทย หรือ อังกฤษ):", "Type text (Thai or English):"), initial: "") { s in
                guard let s, !s.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                self.translate(String(s.prefix(1_800)), announce: true)
            }
        case ("tr", "copy"):
            if let i = Int(arg), i < state.translations.count { copy(state.translations[i].result); markCopied("tr-\(i)") }
        case ("tr", "src"):
            if let i = Int(arg), i < state.translations.count { copy(state.translations[i].source); markCopied("trsrc-\(i)") }
        case ("tr", "clear"): confirmClear = "tr"; scheduleRender()
        case ("tr", "clearok"):
            confirmClear = nil; state.translations.removeAll(); trError = nil; saveState(); scheduleRender()
        case ("tr", "clearno"), ("note", "clearno"): confirmClear = nil; scheduleRender()
        case ("note", "clear"): confirmClear = "notes"; scheduleRender()
        case ("note", "clearok"):
            confirmClear = nil; state.notes.removeAll(); saveState(); scheduleRender()

        // Screenshot
        case ("shot", "qr"): scanQR()
        case ("shot", _): cleanShot(p[1])
        case ("qr", "copy"): if let q = qrResult { copy(q); markCopied("qr") }
        case ("qr", "open"):
            if let q = qrResult, let u = URL(string: q), ["http", "https"].contains(u.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(u); closeLake() }   // only web links, never file:// or app schemes from an untrusted QR

        // Clipboard
        case ("clip", "copy"): if let id = Int(arg) { copyClip(id); markCopied("clip-\(id)") }
        case ("clip", "pin"):
            if let id = Int(arg), let i = clips.firstIndex(where: { $0.id == id }) {
                clips[i].pinned.toggle(); trimClips(); saveClips(); scheduleRender()
            }
        case ("clip", "del"):
            if let id = Int(arg), let i = clips.firstIndex(where: { $0.id == id }) {
                removeImage(clips[i]); clips.remove(at: i); saveClips(); scheduleRender()
            }
        case ("clip", "clear"):
            clips.filter { !$0.pinned }.forEach(removeImage)
            clips.removeAll { !$0.pinned }; saveClips(); scheduleRender()

        // Calendar
        case ("cal", "pm"): moveMonth(-1)
        case ("cal", "nm"): moveMonth(1)
        case ("cal", "today"):
            selectedDay = cal.startOfDay(for: Date()); refreshEvents(); scheduleRender()
        case ("cal", "day"):
            let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.dateFormat = "yyyyMMdd"
            f.locale = Locale(identifier: "en_US_POSIX")
            if let d = f.date(from: arg) { selectedDay = cal.startOfDay(for: d); refreshEvents(); scheduleRender() }
        case ("cal", "open"):
            if let i = Int(arg), i < dayEvents.count { openEvent(dayEvents[i]) }
        case ("cal", "copy"):
            if let i = Int(arg), i < dayEvents.count { copy(eventDetails(dayEvents[i])) }
        case ("cal", "auth"):
            if features.contains("permissions") {
                link.send(["schemaVersion": 1, "type": "requestPermission", "requestID": "perm-cal", "permission": "calendar"])
            } else { requestEventKit() }

        // Arrange
        case ("arr", "one"):  arrangeOne(arg)
        case ("arr", "all"):  arrangeAll(arg)
        case ("arr", "undo"): undoArrange()
        case ("arr", "save"): saveLayout(arg)
        case ("arr", "load"): loadLayout(arg)
        case ("arr", "del"):  layouts[arg] = nil; saveLayouts(); scheduleRender()
        case ("arr", "preset"): arrPreset = arg; assignPicks(arrCands); scheduleRender()
        case ("arr", "pick"):
            let q = arg.split(separator: ".").compactMap { UInt32($0) }
            if q.count == 2 { setPick(slot: Int(q[0]), id: CGWindowID(q[1])) }
        case ("arr", "cyc"):  if let s = Int(arg) { cyclePick(s) }
        case ("arr", "rot"):
            let n = presetSlots().count
            if n > 1, arrPicks.count >= n { arrPicks = [arrPicks[n - 1]] + arrPicks.prefix(n - 1) }
            scheduleRender()
        case ("arr", "go"):   applyPreset()
        case ("arr", "rec"):  if let i = Int(arg) { applyRecent(i) }
        case ("arr", "recdel"):
            if let i = Int(arg), i < recents.count { recents.remove(at: i); saveRecents(); scheduleRender() }

        // Windows
        case ("win", _):
            guard let item = winItems.first(where: { $0.target == arg }) else { refreshWindows(); return }
            switch p[1] {
            case "go":     switchTo(item, mode: clickMode)
            case "fill":   switchTo(item, mode: "fill")
            case "native": switchTo(item, mode: "native")
            case "front":  switchTo(item, mode: "switch")
            case "left", "right": switchTo(item, mode: p[1])
            case "hide":
                requestAccessibilityIfNeeded()
                let e = AXUIElementSetAttributeValue(AXUIElementCreateApplication(item.pid), kAXHiddenAttribute as CFString, kCFBooleanTrue)
                if e != .success { log("hide \(item.appName) err \(e.rawValue)") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refreshWindows() }
            case "quit":
                requestAccessibilityIfNeeded()
                if let app = NSRunningApplication(processIdentifier: item.pid) { quitGracefully(app) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refreshWindows() }
            default: break
            }
        default: break
        }
    }

    // MARK: helpers

    func closeLake() {
        if hasLayout { link.send(["schemaVersion": 1, "type": "closeLake", "requestID": "close-lake"]) }
    }

    /// แสดงเครื่องหมายถูกสีเขียวที่ปุ่มคัดลอกของแถวนั้น 1.2 วินาที
    func markCopied(_ key: String) {
        copiedKey = key
        scheduleRender()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if self.copiedKey == key { self.copiedKey = nil; self.scheduleRender() }
        }
    }

    func copyButton(_ key: String, _ action: String) -> J {
        let done = copiedKey == key
        return plainButton(done ? "checkmark.circle.fill" : "doc.on.doc", action, tint: done ? "green" : "gray", size: 16)
    }

    /// เวลาแบบย่อ: now, 5m, 2h, 3d
    func ago(_ d: Date) -> String {
        let sec = Int(Date().timeIntervalSince(d))
        if sec < 60 { return T("เมื่อกี้", "now") }
        if sec < 3600 { return "\(sec / 60)" + T(" นาที", "m") }
        if sec < 86_400 { return "\(sec / 3600)" + T(" ชม.", "h") }
        return "\(sec / 86_400)" + T(" วัน", "d")
    }

    /// หน้าว่างแบบมีไอคอนกลางจอ
    func emptyState(_ symbol: String, _ message: String) -> J {
        hstack([
            spacer(),
            vstack([spacer(10), sym(symbol, size: 30, tint: "gray"), text(message, style: "compact", tint: "gray")],
                   spacing: 8, alignment: "center"),
            spacer(),
        ], spacing: 0)
    }

    func copy(_ s: String) {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(s, forType: .string)
    }

    /// กล่องให้พิมพ์ข้อความ (lake ไม่มีช่องพิมพ์) — ใช้ display dialog ของ macOS
    func promptText(title: String, message: String, initial: String, done: @escaping (String?) -> Void) {
        closeLake()
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = [
                "-e", "on run argv",
                "-e", "activate",
                "-e", "set r to display dialog (item 2 of argv) default answer (item 3 of argv) with title (item 1 of argv) buttons {\"\(T("ยกเลิก", "Cancel"))\", \"\(T("ตกลง", "OK"))\"} default button 2 cancel button 1",
                "-e", "return text returned of r",
                "-e", "end run",
                title, message, initial,
            ]
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err
            do { try p.run() } catch { log("osascript failed: \(error)"); DispatchQueue.main.async { done(nil) }; return }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            var s = String(data: data, encoding: .utf8) ?? ""
            if s.hasSuffix("\n") { s.removeLast() }
            if p.terminationStatus != 0 {
                let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                if !e.contains("-128") { log("dialog exit \(p.terminationStatus): \(e)") }   // -128 = กดยกเลิก
            }
            DispatchQueue.main.async { done(p.terminationStatus == 0 ? s : nil) }
        }
    }

    /// แจ้งผลสั้น ๆ ที่ notch (ใช้ตอน lake ปิดอยู่) แล้วหายเอง
    func flash(id: String, symbol: String, tint: String, message: String, seconds: Int = 4) {
        var cmd: J = [
            "schemaVersion": 1, "requestID": "flash-\(id)", "type": "create", "activityID": "flash-\(id)",
            "priority": "high", "size": "small",
            "surfaces": [
                "compactLiveActivity": ["leftSlot": sym(symbol, tint: tint), "rightSlot": ["type": "status", "status": "success", "tint": tint]],
                "sneakPeek": ["leftSlot": sym(symbol, tint: tint), "center": text(short(message, 80), style: "marquee")],
            ],
        ]
        if features.contains("presentSneakPeek") { cmd["presentSneakPeek"] = min(10, max(1, seconds)) }
        link.send(cmd)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds + 2)) {
            self.link.send(["schemaVersion": 1, "requestID": "dismiss-\(id)", "type": "dismiss", "activityID": "flash-\(id)"])
        }
    }

    // MARK: Mic

    func isMuted(_ dev: AudioDeviceID) -> Bool {
        if let m = Audio.hwMute(dev) { return m }
        return (Audio.volume(dev) ?? 1) < 0.01
    }

    func toggleMic() {
        guard let dev = Audio.defaultInput else { return }
        let muted = isMuted(dev)
        if Audio.hwMute(dev) != nil {
            Audio.set(dev, Audio.muteAddr(), UInt32(muted ? 0 : 1))
            // บางอุปกรณ์ mute แล้ว volume ยังเป็น 0 จากรอบก่อน
            if muted, (Audio.volume(dev) ?? 1) < 0.01 { Audio.setVolume(dev, max(0.3, state.savedVolume)) }
        } else if Audio.canSetVolume(dev) {
            if muted {
                Audio.setVolume(dev, max(0.3, state.savedVolume))
            } else {
                if let v = Audio.volume(dev), v > 0.02 { state.savedVolume = v; saveState() }
                Audio.setVolume(dev, 0)
            }
        } else {
            log("device \(Audio.name(dev)) supports neither mute nor volume")
        }
        pollMic(force: true)
    }

    func micKey() -> String {
        guard let dev = Audio.defaultInput else { return "none" }
        return "\(dev)|\(isMuted(dev))|\(Int((Audio.volume(dev) ?? -1) * 100))|\(Audio.inputDevices().count)"
    }

    func pollMic(force: Bool = false) {
        let k = micKey()
        if k != micSnapshot || force {
            micSnapshot = k
            updateMicActivity()
            scheduleRender()   // แท็บไมค์และ DynaGlance ใช้สถานะนี้
        }
    }

    func updateMicActivity() {
        let muted = Audio.defaultInput.map(isMuted) ?? false
        if muted && micIndicator {
            let icon = sym("mic.slash.fill", tint: "red", action: "mic:toggle", tip: T("เปิดไมค์", "Unmute"))
            link.send([
                "schemaVersion": 1, "requestID": "mic-act", "type": micActivityShown ? "update" : "create",
                "activityID": "mic-muted", "priority": "low", "size": "small",
                "surfaces": [
                    "compactLiveActivity": ["leftSlot": icon, "rightSlot": ["type": "status", "status": "paused", "tint": "red"]],
                    "extraLiveActivity": ["leftSlot": sym("mic.slash.fill", tint: "red")],
                    "sneakPeek": [
                        "leftSlot": sym("mic.slash.fill", tint: "red"),
                        "center": text(T("ปิดไมค์อยู่", "Microphone muted")),
                        "rightSlot": ["type": "button", "title": T("เปิดไมค์", "Unmute"), "actionID": "mic:toggle",
                                      "shape": "roundedRect", "tint": "red"],
                    ],
                ],
            ])
            micActivityShown = true
        } else if micActivityShown {
            link.send(["schemaVersion": 1, "requestID": "mic-dismiss", "type": "dismiss", "activityID": "mic-muted"])
            micActivityShown = false
        }
    }

    // MARK: Close all

    func isProtected(_ app: NSRunningApplication) -> Bool {
        let bid = app.bundleIdentifier ?? ""
        let name = app.localizedName ?? ""
        return bid == "com.apple.finder" || name.localizedCaseInsensitiveContains("DynamicLake")
            || bid.localizedCaseInsensitiveContains("dynamiclake") || app.processIdentifier == getpid()
    }

    func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated && !isProtected($0) }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    func axChildren(_ el: AXUIElement) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success,
              let a = v as? [AXUIElement] else { return [] }
        return a
    }

    /// กดเมนู "Quit" (⌘Q) ของแอปนั้นผ่าน Accessibility — เหมือนผู้ใช้เลือกเมนูเอง แอปจะถามให้บันทึกงานตามปกติ
    func axQuit(_ app: NSRunningApplication) -> String {
        guard AXIsProcessTrusted() else { return "accessibility not granted" }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var mb: CFTypeRef?
        let e = AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &mb)
        guard e == .success, let mbRef = mb else { return "no menu bar (err \(e.rawValue))" }
        let top = axChildren(mbRef as! AXUIElement)
        guard top.count > 1 else { return "menu bar empty" }
        for menu in axChildren(top[1]) {            // top[0] = เมนู Apple, top[1] = เมนูชื่อแอป
            for item in axChildren(menu) {
                var c: CFTypeRef?, m: CFTypeRef?
                AXUIElementCopyAttributeValue(item, kAXMenuItemCmdCharAttribute as CFString, &c)
                AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &m)
                if (c as? String)?.uppercased() == "Q", ((m as? NSNumber)?.intValue ?? 0) == 0 {
                    let r = AXUIElementPerformAction(item, kAXPressAction as CFString)
                    return "pressed Quit menu item (err \(r.rawValue))"
                }
            }
        }
        return "Quit menu item not found"
    }

    /// ขอปิดแบบปกติ: กดเมนู Quit ผ่าน Accessibility ทันที (terminate() ไม่มีผลใน plugin ของ DynamicLake)
    func quitGracefully(_ app: NSRunningApplication) {
        let name = app.localizedName ?? "?"
        let r = axQuit(app)
        log("axQuit \(name) pid=\(app.processIdentifier): \(r)")
        if !r.hasPrefix("pressed") {                // สำรอง เผื่อแอปไม่มีเมนู Quit มาตรฐาน
            log("terminate \(name) -> \(app.terminate())")
        }
    }

    func requestAccessibilityIfNeeded() {
        guard !AXIsProcessTrusted(), features.contains("permissions") else { return }
        link.send(["schemaVersion": 1, "type": "requestPermission", "requestID": "perm-ax", "permission": "accessibility"])
    }

    func quitAll() {
        let targets = runningApps().filter { !state.keepBundles.contains($0.bundleIdentifier ?? "") }
        log("quit all: \(targets.compactMap(\.localizedName).joined(separator: ", "))")
        for app in targets { quitGracefully(app) }
        closeLake()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            let left = targets.filter { !$0.isTerminated }.count
            log("quit all result: \(targets.count - left)/\(targets.count) closed")
            self.flash(id: "close", symbol: "xmark.square", tint: left == 0 ? "green" : "orange",
                       message: left == 0 ? T("ปิดแอปครบ \(targets.count) ตัว", "Closed \(targets.count) apps")
                                          : T("ปิดแล้ว \(targets.count - left) ตัว, ยังเหลือ \(left) ตัว (รอบันทึกงาน)",
                                              "Closed \(targets.count - left), \(left) still open (unsaved work?)"))
            self.scheduleRender()
        }
    }

    // MARK: Notes

    func note(_ id: String) -> Note? { state.notes.first { String($0.id) == id } }

    func addNote(_ s: String) {
        state.notes.append(Note(id: state.nextNoteID, text: s, pinned: false, date: Date()))
        state.nextNoteID += 1
        saveState(); scheduleRender()
    }

    var sortedNotes: [Note] {
        state.notes.sorted { a, b in a.pinned != b.pinned ? a.pinned : a.date > b.date }
    }

    // MARK: Translate (Google Translate, ไม่ต้องใช้ key)

    func isMostlyThai(_ s: String) -> Bool {
        let letters = s.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard !letters.isEmpty else { return false }
        let thai = letters.filter { (0x0E00...0x0E7F).contains($0.value) }.count
        return Double(thai) / Double(letters.count) > 0.3
    }

    func translate(_ src: String, announce: Bool) {
        let target = isMostlyThai(src) ? "en" : "th"
        translating = true; trError = nil; scheduleRender()
        var comps = URLComponents(string: "https://translate.googleapis.com/translate_a/single")!
        comps.queryItems = [
            URLQueryItem(name: "client", value: "gtx"), URLQueryItem(name: "sl", value: "auto"),
            URLQueryItem(name: "tl", value: target), URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: src),
        ]
        // "+" ใน query จะถูกอ่านเป็นช่องว่าง ต้องเข้ารหัสเอง
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var req = URLRequest(url: comps.url!, timeoutInterval: 12)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, error in
            var result: String?
            if let data, let arr = (try? JSONSerialization.jsonObject(with: data)) as? [Any],
               let segs = arr.first as? [Any] {
                result = segs.compactMap { ($0 as? [Any])?.first as? String }.joined()
            }
            DispatchQueue.main.async {
                self.translating = false
                guard let r = result, !r.isEmpty else {
                    self.trError = T("แปลไม่สำเร็จ", "Translation failed") + (error.map { ": \($0.localizedDescription)" } ?? "")
                    log("translate failed: \(error?.localizedDescription ?? "bad response")")
                    self.scheduleRender(); return
                }
                self.state.translations.insert(Translation(source: src, result: r, target: target, date: Date()), at: 0)
                if self.state.translations.count > 20 { self.state.translations.removeLast(self.state.translations.count - 20) }
                self.saveState()
                if self.autoCopyTranslation { self.copy(r) }
                if announce {
                    self.flash(id: "tr", symbol: "character.bubble", tint: "cyan", message: oneLine(r, 80), seconds: 6)
                }
                self.scheduleRender()
            }
        }.resume()
    }

    // MARK: Screenshot (CleanShot X URL scheme) + QR

    var cleanShotInstalled: Bool {
        guard let u = URL(string: "cleanshot://capture-area") else { return false }
        return NSWorkspace.shared.urlForApplication(toOpen: u) != nil
    }

    func cleanShot(_ mode: String) {
        let commands = ["area": "capture-area", "full": "capture-fullscreen", "window": "capture-window",
                        "prev": "capture-previous-area", "scroll": "scrolling-capture", "ocr": "capture-text",
                        "record": "record-screen", "allinone": "all-in-one"]
        guard let cmd = commands[mode] else { return }
        let withAction = ["capture-area", "capture-fullscreen", "capture-window", "capture-previous-area"].contains(cmd)
        var s = "cleanshot://\(cmd)"
        if withAction && !shotAction.isEmpty { s += "?action=\(shotAction)" }
        closeLake()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {   // รอให้ lake หุบก่อน จะได้ไม่ติดในภาพ
            guard let u = URL(string: s) else { return }
            if !NSWorkspace.shared.open(u) { log("cannot open \(s) — is CleanShot X installed?") }
        }
    }

    func scanQR() {
        closeLake()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("lakelava-qr-\(Int(Date().timeIntervalSince1970)).png")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-x", tmp.path]          // ลากเลือกพื้นที่, ไม่มีเสียงชัตเตอร์
            do { try p.run(); p.waitUntilExit() } catch { log("screencapture failed: \(error)"); return }
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard let src = CGImageSourceCreateWithURL(tmp as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }   // กด Esc = ไม่มีไฟล์
            let req = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(cgImage: img, options: [:])
            try? handler.perform([req])
            let payloads = (req.results ?? []).compactMap { $0.payloadStringValue }
            DispatchQueue.main.async {
                if let first = payloads.first {
                    self.qrResult = first
                    self.copy(first)
                    self.flash(id: "qr", symbol: "qrcode", tint: "green",
                               message: T("คัดลอกแล้ว: ", "Copied: ") + oneLine(first, 70), seconds: 6)
                } else {
                    self.flash(id: "qr", symbol: "qrcode", tint: "orange", message: T("ไม่พบ QR code", "No QR code found"))
                }
                self.scheduleRender()
            }
        }
    }

    // MARK: Migration (นำข้อมูลจาก PasteCal / LakeTools มาใช้ครั้งแรก)

    func migrate() {
        let base = supportDir.deletingLastPathComponent()
        if !fm.fileExists(atPath: stateURL.path) {
            if (try? fm.copyItem(at: base.appendingPathComponent("LakeTools/state.json"), to: stateURL)) != nil {
                log("migrated notes/translations from LakeTools")
            }
        }
        if !fm.fileExists(atPath: clipsFile.path) {
            let old = base.appendingPathComponent("PasteCal", isDirectory: true)
            if (try? fm.copyItem(at: old.appendingPathComponent("clips.json"), to: clipsFile)) != nil {
                try? fm.copyItem(at: old.appendingPathComponent("images"), to: imagesDir)
                log("migrated clipboard history from PasteCal")
            }
        }
        try? fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
    }

    // MARK: Clipboard

    func loadClips() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: clipsFile), let c = try? dec.decode([Clip].self, from: d) {
            clips = c
            nextClipID = (c.map(\.id).max() ?? 0) + 1
        }
        sortClips()
    }

    func saveClips() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(clips) { try? d.write(to: clipsFile, options: .atomic) }
    }

    func sortClips() {
        clips.sort { a, b in a.pinned != b.pinned ? a.pinned : a.date > b.date }
    }

    func removeImage(_ c: Clip) {
        if let f = c.image { try? fm.removeItem(at: imagesDir.appendingPathComponent(f)) }
    }

    func trimClips() {
        sortClips()
        var unpinned = 0
        clips = clips.filter { c in
            if c.pinned { return true }
            unpinned += 1
            if unpinned > historySize { removeImage(c); return false }
            return true
        }
    }

    func pollPasteboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        let types = pb.types ?? []
        // เคารพแอปที่ซ่อนข้อมูล (เช่น password manager)
        let skip = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType"]
        if types.contains(where: { skip.contains($0.rawValue) }) { return }

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let u = urls.first {
            let name = urls.count > 1 ? "\(u.lastPathComponent) +\(urls.count - 1)" : u.lastPathComponent
            addClip(kind: "file", text: name, path: u.path)
        } else if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addClip(kind: "text", text: String(s.prefix(100_000)))
        } else if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff),
                  data.count < 25_000_000,
                  let rep = NSBitmapImageRep(data: data),
                  let png = rep.representation(using: .png, properties: [:]) {
            addClip(kind: "image", text: T("รูปภาพ", "Image") + " \(rep.pixelsWide)×\(rep.pixelsHigh)", imageData: png)
        }
    }

    func addClip(kind: String, text: String, path: String? = nil, imageData: Data? = nil) {
        if kind != "image",
           let i = clips.firstIndex(where: { $0.kind == kind && $0.text == text && $0.path == path }) {
            clips[i].date = Date()
        } else {
            var c = Clip(id: nextClipID, kind: kind, text: text, path: path, image: nil, pinned: false, date: Date())
            nextClipID += 1
            if let imageData {
                let name = "\(c.id).png"
                try? imageData.write(to: imagesDir.appendingPathComponent(name))
                c.image = name
            }
            clips.append(c)
        }
        trimClips(); saveClips()
        if tab == "paste" { scheduleRender() }
    }

    func copyClip(_ id: Int) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        let c = clips[i]
        let pb = NSPasteboard.general
        pb.clearContents()
        switch c.kind {
        case "file":
            if let p = c.path { pb.writeObjects([URL(fileURLWithPath: p) as NSURL]) }
        case "image":
            if let f = c.image, let d = try? Data(contentsOf: imagesDir.appendingPathComponent(f)) {
                pb.setData(d, forType: .png)
            }
        default:
            pb.setString(c.text, forType: .string)
        }
        lastChange = pb.changeCount
        clips[i].date = Date()
        sortClips(); saveClips(); scheduleRender()
        if autoPaste { pasteIntoFrontApp() }
    }

    func pasteIntoFrontApp() {
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        closeLake()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let src = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)   // kVK_ANSI_V
            let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
            down?.flags = .maskCommand; up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap); up?.post(tap: .cghidEventTap)
        }
    }

    func clipIcon(_ c: Clip) -> String {
        if c.pinned { return "pin.fill" }
        switch c.kind {
        case "file": return "doc"
        case "image": return "photo"
        default:
            let t = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("http://") || t.hasPrefix("https://") { return "link" }
            return "text.alignleft"
        }
    }

    func clipRow(_ c: Clip) -> J {
        var row = hstack([
            sym(clipIcon(c), size: 16, tint: c.pinned ? "yellow" : "cyan", action: "clip:copy:\(c.id)", tip: T("คัดลอก", "Copy")),
            text(oneLine(c.text, 100), weight: "medium"),
            spacer(),
            text(ago(c.date), style: "compact", tint: "gray"),
            copyButton("clip-\(c.id)", "clip:copy:\(c.id)"),
        ], spacing: 6)
        row["id"] = "clip-\(c.id)"
        row["contextMenu"] = [
            ["title": T("คัดลอก", "Copy"), "systemImage": "doc.on.doc", "actionID": "clip:copy:\(c.id)"],
            ["title": c.pinned ? T("เลิกปักหมุด", "Unpin") : T("ปักหมุด", "Pin"),
             "systemImage": c.pinned ? "pin.slash" : "pin", "actionID": "clip:pin:\(c.id)"],
            ["title": T("ลบ", "Delete"), "systemImage": "trash", "actionID": "clip:del:\(c.id)", "role": "destructive"],
        ]
        switch c.kind {
        case "file":  if let p = c.path, fm.fileExists(atPath: p) { row["drag"] = ["filePath": p] }
        case "image": if let f = c.image { row["drag"] = ["filePath": imagesDir.appendingPathComponent(f).path] }
        default:      row["drag"] = ["text": String(c.text.prefix(20_000))]
        }
        return row
    }

    func pasteBody() -> [J] {
        let rows: [J] = clips.isEmpty
            ? [emptyState("doc.on.clipboard", T("ยังไม่มีรายการที่คัดลอก", "Nothing copied yet"))]
            : clips.prefix(20).map { clipRow($0) }
        return [
            hstack([
                text(T("\(clips.count) รายการ · คลิกขวาเพื่อปักหมุด/ลบ", "\(clips.count) items · right-click to pin/delete"),
                     style: "compact", tint: "gray"),
                spacer(),
                pillButton(T("ล้างรายการ", "Clear"), "clip:clear", symbol: "trash", tint: "gray"),
            ], spacing: 8),
            scroll(rows, spacing: 6),
        ]
    }

    // MARK: Calendar

    func eventKitAuthorized() -> Bool {
        let s = EKEventStore.authorizationStatus(for: .event)
        return s == .fullAccess
    }

    func setupCalendarAccess() {
        if eventKitAuthorized() { calState = "granted"; refreshEvents(); return }
        if features.contains("permissions") {
            link.send(["schemaVersion": 1, "type": "requestPermission", "requestID": "perm-cal", "permission": "calendar"])
        } else {
            requestEventKit()
        }
    }

    func requestEventKit() {
        let done: (Bool) -> Void = { ok in
            DispatchQueue.main.async {
                self.calState = ok ? "granted" : "denied"
                self.refreshEvents(); self.scheduleRender()
            }
        }
        store.requestFullAccessToEvents { ok, _ in done(ok) }
    }

    func refreshEvents() {
        guard calState == "granted" else { dayEvents = []; monthEventDays = []; return }
        let start = cal.startOfDay(for: selectedDay)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return }
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        dayEvents = store.events(matching: pred).sorted { a, b in
            a.isAllDay != b.isAllDay ? a.isAllDay : a.startDate < b.startDate
        }
        // วันที่มีนัดในเดือนที่แสดง (สำหรับขีดใต้ตัวเลข)
        guard let mStart = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay)),
              let mEnd = cal.date(byAdding: .month, value: 1, to: mStart) else { return }
        var days = Set<Int>()
        for e in store.events(matching: store.predicateForEvents(withStart: mStart, end: mEnd, calendars: nil)) {
            var d = max(cal.startOfDay(for: e.startDate), mStart)
            let last = min(e.endDate.addingTimeInterval(-1), mEnd.addingTimeInterval(-1))
            var guardCount = 0
            while d <= last && guardCount < 32 {
                days.insert(cal.component(.day, from: d))
                d = cal.date(byAdding: .day, value: 1, to: d)!
                guardCount += 1
            }
        }
        monthEventDays = days
    }

    func minuteTick() {
        let today = cal.startOfDay(for: Date())
        if today != lastDay {           // ข้ามวัน
            if selectedDay == lastDay { selectedDay = today }
            lastDay = today
        }
        if tab == "cal" { refreshEvents(); scheduleRender() }
    }

    func moveMonth(_ delta: Int) {
        guard let first = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay)),
              let target = cal.date(byAdding: .month, value: delta, to: first) else { return }
        let today = cal.startOfDay(for: Date())
        selectedDay = cal.isDate(target, equalTo: today, toGranularity: .month) ? today : target
        refreshEvents(); scheduleRender()
    }

    func openEvent(_ e: EKEvent?) {
        var opened = false
        if let e, let id = e.calendarItemExternalIdentifier ?? e.eventIdentifier,
           let enc = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(enc)?method=show&options=more") {
            opened = NSWorkspace.shared.open(url)
        }
        if !opened, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
        closeLake()
    }

    func timeString(_ e: EKEvent) -> String {
        if e.isAllDay { return T("ทั้งวัน", "All day") }
        let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
        return "\(f.string(from: e.startDate))–\(f.string(from: e.endDate))"
    }

    func eventDetails(_ e: EKEvent) -> String {
        let df = DateFormatter(); df.setLocalizedDateFormatFromTemplate("EEEEdMMMMyyyy")
        var s = "\(e.title ?? "")\n\(df.string(from: e.startDate)) \(timeString(e))"
        if let loc = e.location, !loc.isEmpty { s += "\n\(loc)" }
        if let n = e.notes, !n.isEmpty { s += "\n\n\(n)" }
        return String(s.prefix(20_000))
    }

    func tintFor(_ color: NSColor?) -> String {
        guard let c = color?.usingColorSpace(.sRGB) else { return "blue" }
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        if sat < 0.15 { return "gray" }
        let d = h * 360
        switch d {
        case ..<15: return "red"
        case ..<40: return "orange"
        case ..<65: return "yellow"
        case ..<160: return "green"
        case ..<185: return "teal"
        case ..<200: return "cyan"
        case ..<245: return "blue"
        case ..<265: return "indigo"
        case ..<300: return "purple"
        case ..<345: return "pink"
        default: return "red"
        }
    }

    static let cellPt: CGFloat = 24

    /// ช่องวันที่เป็น PNG เล็ก ๆ ที่กดได้ (lake ไม่มีตัวเลขแบบกดได้)
    func cellPNG(_ label: String, kind: String, marked: Bool) -> String {
        let key = "\(label)|\(kind)|\(marked)"
        if let c = cellCache[key] { return c }
        let pt = LakeLava.cellPt
        let px = Int(pt * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        rep.size = NSSize(width: pt, height: pt)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let r = NSRect(x: 0, y: 0, width: pt, height: pt)
        var fg = NSColor.white
        var font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        switch kind {
        case "today":
            NSColor(srgbRed: 0.93, green: 0.27, blue: 0.27, alpha: 1).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
        case "selected":
            NSColor(white: 1, alpha: 0.22).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5)).fill()
        case "header":
            fg = NSColor(white: 1, alpha: 0.45)
            font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        default: break
        }
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let str = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: fg, .paragraphStyle: para])
        let h = str.size().height
        str.draw(in: NSRect(x: 0, y: (pt - h) / 2 + (marked ? 1.5 : 0), width: pt, height: h))
        if marked {
            (kind == "today" ? NSColor.white : NSColor(srgbRed: 0.25, green: 0.55, blue: 1, alpha: 1)).setFill()
            NSBezierPath(roundedRect: NSRect(x: (pt - 10) / 2, y: 3, width: 10, height: 2), xRadius: 1, yRadius: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let b64 = rep.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
        cellCache[key] = b64
        return b64
    }

    func cell(_ label: String, kind: String, marked: Bool, action: String? = nil, tip: String? = nil) -> J {
        var o: J = ["type": "image", "source": "inlineData", "mimeType": "image/png",
                    "base64Data": cellPNG(label, kind: kind, marked: marked), "size": Int(LakeLava.cellPt)]
        if let action { o["actionID"] = action }
        if let tip { o["title"] = short(tip, 40) }
        return o
    }

    func monthTitle() -> String {
        let mf = DateFormatter(); mf.setLocalizedDateFormatFromTemplate("LLLL")
        let yf = DateFormatter(); yf.dateFormat = "y"
        return "\(mf.string(from: selectedDay).uppercased()) \(yf.string(from: selectedDay))"
    }

    func monthGrid() -> [J] {
        guard let mStart = cal.date(from: cal.dateComponents([.year, .month], from: selectedDay)),
              let daysIn = cal.range(of: .day, in: .month, for: mStart)?.count else { return [] }
        let gap = 6
        let keyF = DateFormatter(); keyF.calendar = Calendar(identifier: .gregorian)
        keyF.locale = Locale(identifier: "en_US_POSIX"); keyF.dateFormat = "yyyyMMdd"
        let tipF = DateFormatter(); tipF.setLocalizedDateFormatFromTemplate("EEEEdMMMM")

        var rows: [J] = []
        let syms = cal.veryShortStandaloneWeekdaySymbols
        rows.append(hstack((0..<7).map { k in
            cell(syms[(cal.firstWeekday - 1 + k) % 7], kind: "header", marked: false)
        }, spacing: gap))

        let lead = (cal.component(.weekday, from: mStart) - cal.firstWeekday + 7) % 7
        var cells: [J] = Array(repeating: spacer(Int(LakeLava.cellPt)), count: lead)
        for day in 1...daysIn {
            let d = cal.date(byAdding: .day, value: day - 1, to: mStart)!
            let kind = cal.isDateInToday(d) ? "today" : (cal.isDate(d, inSameDayAs: selectedDay) ? "selected" : "normal")
            cells.append(cell(String(day), kind: kind, marked: monthEventDays.contains(day),
                              action: "cal:day:\(keyF.string(from: d))", tip: tipF.string(from: d)))
            if cells.count == 7 { rows.append(hstack(cells, spacing: gap)); cells = [] }
        }
        if !cells.isEmpty { rows.append(hstack(cells, spacing: gap)) }
        return rows
    }

    func eventRow(_ e: EKEvent, index i: Int) -> J {
        let now = Date()
        let past = !e.isAllDay && e.endDate < now
        let ongoing = !e.isAllDay && e.startDate <= now && e.endDate > now
        let tint = tintFor(e.calendar?.color)
        var children: [J] = [
            sym("circle.fill", size: 12, tint: past ? "gray" : tint, action: "cal:open:\(i)", tip: T("เปิดในปฏิทิน", "Open in Calendar")),
            text(timeString(e), style: "compact", tint: "gray"),
            text(oneLine(e.title ?? "—", 60), weight: past ? "regular" : "medium", tint: past ? "gray" : nil),
            spacer(),
        ]
        if ongoing { children.append(["type": "status", "status": "inProgress", "tint": tint, "size": 14]) }
        var row = hstack(children, spacing: 6)
        row["id"] = "ev-\(i)"
        row["contextMenu"] = [
            ["title": T("เปิดในปฏิทิน", "Open in Calendar"), "systemImage": "calendar", "actionID": "cal:open:\(i)"],
            ["title": T("คัดลอกรายละเอียด", "Copy details"), "systemImage": "doc.on.doc", "actionID": "cal:copy:\(i)"],
        ]
        row["drag"] = ["text": eventDetails(e)]
        return row
    }

    func dayTitle() -> String {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let s = f.string(from: selectedDay)
        return cal.isDateInToday(selectedDay) ? "\(s) · \(T("วันนี้", "Today"))" : s
    }

    /// ซ้าย = ปฏิทินทั้งเดือน, ขวา = นัดของวันที่เลือก
    func calBody(maxEv: Int) -> [J] {
        var evRows: [J]
        switch calState {
        case "granted":
            if dayEvents.isEmpty {
                evRows = [hstack([sym("calendar.badge.checkmark", size: 16, tint: "gray"),
                                  text(T("ไม่มีนัดหมาย", "No events"), style: "compact", tint: "gray"), spacer()], spacing: 6)]
            } else {
                evRows = dayEvents.prefix(maxEv).enumerated().map { eventRow($1, index: $0) }
                if dayEvents.count > maxEv {
                    evRows.append(text(T("+ อีก \(dayEvents.count - maxEv) รายการ", "+ \(dayEvents.count - maxEv) more"),
                                       style: "compact", tint: "gray"))
                }
            }
        case "denied":
            evRows = [text(T("ถูกปฏิเสธ — เปิดสิทธิ์ Calendar ให้ DynamicLake", "Denied — allow Calendar for DynamicLake"),
                           style: "compact", tint: "orange")]
        default:
            evRows = [hstack([
                text(T("ต้องอนุญาตเข้าถึงปฏิทิน", "Calendar access needed"), style: "compact", tint: "gray"), spacer(),
                pillButton(T("อนุญาต", "Allow"), "cal:auth", tint: "blue"),
            ], spacing: 8)]
        }
        let onToday = cal.isDateInToday(selectedDay)
        let right = vstack([
            hstack([
                text(dayTitle(), weight: "semibold"),
                spacer(),
                plainButton("chevron.left", "cal:pm"),
                plainButton(onToday ? "circle.fill" : "circle", "cal:today", tint: "red", size: 12),
                plainButton("chevron.right", "cal:nm"),
            ], spacing: 8),
            scroll(evRows, spacing: 5),
        ], spacing: 6)
        return [hstack([scroll(monthGrid(), spacing: 2), spacer(14), right], spacing: 0)]
    }

    // MARK: Windows (ตัวสลับหน้าต่าง)

    func refreshWindows() {
        let me = getpid()
        var out: [Item] = []
        var pidsWithWindows = Set<pid_t>()
        if let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for i in infos {
                guard (i[kCGWindowLayer as String] as? Int) == 0,
                      let pidN = i[kCGWindowOwnerPID as String] as? NSNumber,
                      let idN = i[kCGWindowNumber as String] as? NSNumber,
                      let bd = i[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bd as CFDictionary),
                      rect.width >= 120, rect.height >= 80 else { continue }
                let pid = pid_t(pidN.int32Value)
                if pid == me { continue }
                if let a = i[kCGWindowAlpha as String] as? Double, a <= 0.01 { continue }
                guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular else { continue }
                pidsWithWindows.insert(pid)
                out.append(Item(windowID: CGWindowID(idN.uint32Value), pid: pid, appName: app.localizedName ?? "App",
                                title: i[kCGWindowName as String] as? String ?? "", bounds: rect,
                                bundlePath: app.bundleURL?.path))
            }
        }
        if showApps {
            for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && !app.isTerminated && !pidsWithWindows.contains(app.processIdentifier)
                && app.processIdentifier != me {
                out.append(Item(windowID: nil, pid: app.processIdentifier, appName: app.localizedName ?? "App",
                                title: "", bounds: .zero, bundlePath: app.bundleURL?.path))
            }
        }
        winItems = Array(out.prefix(maxItems))
        let live = Set(winItems.compactMap(\.windowID))
        thumbs = thumbs.filter { live.contains($0.key) }
        if tab == "win" { scheduleRender() }
    }

    /// ภาพย่อหน้าต่าง (ScreenCaptureKit; ใช้สิทธิ์ Screen Recording ของ DynamicLake)
    func captureThumbnails() {
        guard features.contains("imageAssets"), !capturing, !captureBroken else { return }
        let wanted = Set(winItems.compactMap(\.windowID))
        guard !wanted.isEmpty else { return }
        capturing = true
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            guard let content else {
                DispatchQueue.main.async {
                    self.capturing = false
                    self.captureBroken = true
                    log("thumbnails disabled: \(error?.localizedDescription ?? "no content")")
                }
                return
            }
            let group = DispatchGroup()
            let lock = NSLock()
            let box = ThumbBox()
            for w in content.windows where wanted.contains(w.windowID) {
                group.enter()
                let filter = SCContentFilter(desktopIndependentWindow: w)
                let cfg = SCStreamConfiguration()
                let scale = min(1.0, 300.0 / max(w.frame.width, w.frame.height, 1))
                cfg.width = max(16, Int(w.frame.width * scale))
                cfg.height = max(16, Int(w.frame.height * scale))
                cfg.showsCursor = false
                SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) { img, _ in
                    if let img {
                        let rep = NSBitmapImageRep(cgImage: img)
                        if let d = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]), d.count < 180_000 {
                            lock.lock(); box.dict[w.windowID] = d; lock.unlock()
                        }
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.capturing = false
                for (k, v) in box.dict { self.thumbs[k] = v }
                if self.tab == "win" { self.scheduleRender() }
            }
        }
    }

    func bringToFront(_ app: NSRunningApplication) {
        if AXIsProcessTrusted() {
            let e = AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier),
                                                 kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            if e != .success { log("AXFrontmost err \(e.rawValue)") }
        }
        if let url = app.bundleURL {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            cfg.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
                if let err { log("openApplication err: \(err.localizedDescription)") }
            }
        } else {
            app.activate()
        }
    }

    func switchTo(_ item: Item, mode: String) {
        closeLake()
        guard let app = NSRunningApplication(processIdentifier: item.pid) else { refreshWindows(); return }
        if app.isHidden { app.unhide() }
        bringToFront(app)
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        let delay = item.windowID == nil ? 0.8 : 0.25      // แอปที่ไม่มีหน้าต่างต้องรอให้สร้างหน้าต่างก่อน
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.applyMode(pid: item.pid, windowID: item.windowID, mode: mode) }
    }

    func axWindows(_ pid: pid_t) -> [AXUIElement] {
        var v: CFTypeRef?
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 1.0)        // แอปที่ค้างจะไม่ทำให้ plugin ค้างนาน
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &v) == .success,
              let wins = v as? [AXUIElement] else { return [] }
        return wins
    }

    func frame(of w: AXUIElement) -> CGRect {
        var pv: CFTypeRef?, sv: CFTypeRef?
        var p = CGPoint.zero, s = CGSize.zero
        if AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv) == .success, let pv {
            AXValueGetValue(pv as! AXValue, .cgPoint, &p)
        }
        if AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv) == .success, let sv {
            AXValueGetValue(sv as! AXValue, .cgSize, &s)
        }
        return CGRect(origin: p, size: s)
    }

    func findWindow(pid: pid_t, windowID: CGWindowID?, hint: CGRect) -> AXUIElement? {
        let wins = axWindows(pid)
        if let windowID {
            for w in wins {
                var id: CGWindowID = 0
                if _AXUIElementGetWindow(w, &id) == .success, id == windowID { return w }
            }
            return wins.min { a, b in      // สำรอง: เทียบตำแหน่ง/ขนาด
                let fa = frame(of: a), fb = frame(of: b)
                func d(_ f: CGRect) -> CGFloat { abs(f.minX - hint.minX) + abs(f.minY - hint.minY) + abs(f.width - hint.width) + abs(f.height - hint.height) }
                return d(fa) < d(fb)
            }
        }
        var main: CFTypeRef?
        if AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXMainWindowAttribute as CFString, &main) == .success,
           let main { return (main as! AXUIElement) }
        return wins.first
    }

    func applyMode(pid: pid_t, windowID: CGWindowID?, mode: String) {
        guard AXIsProcessTrusted() else { return }
        let hint = winItems.first(where: { $0.windowID == windowID && windowID != nil })?.bounds ?? .zero
        guard let w = findWindow(pid: pid, windowID: windowID, hint: hint) else { log("no AX window for pid \(pid)"); return }

        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        let raiseErr = AXUIElementPerformAction(w, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)

        var fsV: CFTypeRef?
        let isNativeFS = AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &fsV) == .success && (fsV as? Bool) == true
        if raiseErr != .success { log("applyMode \(mode) pid=\(pid) raise err \(raiseErr.rawValue)") }
        switch mode {
        case "native":
            if !isNativeFS { AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanTrue) }
        case "fill":
            if !isNativeFS { fillScreen(w) }
        case "left", "right":
            if !isNativeFS { pushUndo([w]); applyOne(mode, to: w) }
        default:
            break
        }
    }

    /// ขยายหน้าต่างให้เต็มพื้นที่ใช้งานของจอที่หน้าต่างนั้นอยู่ (ไม่ทับ menu bar / Dock)
    func fillScreen(_ w: AXUIElement) {
        guard let primary = NSScreen.screens.first else { return }
        let H = primary.frame.height
        let f = frame(of: w)
        let center = CGPoint(x: f.midX, y: H - f.midY)          // AX (บนซ้าย) → Cocoa (ล่างซ้าย)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? primary
        let vf = screen.visibleFrame
        var pos = CGPoint(x: vf.minX, y: H - vf.maxY)
        var size = CGSize(width: vf.width, height: vf.height)
        guard let pv = AXValueCreate(.cgPoint, &pos), let sv = AXValueCreate(.cgSize, &size) else { return }
        let e1 = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        let e2 = AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)   // บางแอปต้องตั้งซ้ำหลังเปลี่ยนขนาด
        if e1 != .success || e2 != .success { log("fill posErr=\(e1.rawValue) sizeErr=\(e2.rawValue)") }
    }

    func winCard(_ it: Item, slot: Int, frontPID: pid_t?, smallIcons: Bool) -> J {
        let action = "win:go:\(it.target)"
        let tip = short(it.title.isEmpty ? it.appName : "\(it.appName) — \(it.title)", 40)
        var top: J
        if let wid = it.windowID, thumbs[wid] != nil, features.contains("imageAssets") {
            top = ["type": "image", "source": "asset", "assetID": "t\(slot)", "size": 76,
                   "cornerRadius": 8, "contentMode": "fit", "actionID": action, "title": tip]
        } else {
            top = ["type": "image", "source": "inlineData", "mimeType": "image/png",
                   "base64Data": iconB64(it.bundlePath, px: smallIcons ? 64 : 112, cache: &iconCache), "size": 56,
                   "actionID": action, "title": tip, "padding": ["top": 8, "bottom": 8]]
        }
        let active = it.pid == frontPID
        var label: [J] = []
        if !smallIcons {
            label.append(["type": "image", "source": "inlineData", "mimeType": "image/png",
                          "base64Data": iconB64(it.bundlePath, px: 32, cache: &iconCache), "size": 12])
        }
        label.append(text(short(it.appName, 10), style: "compact", weight: active ? "semibold" : "medium",
                          tint: active ? "cyan" : nil))
        var c: J = ["type": "vstack", "alignment": "center", "spacing": 6,
                    "children": [top, hstack(label, spacing: 4)], "id": "card-\(slot)"]
        c["contextMenu"] = [
            ["title": T("ขยายเต็มจอ", "Fill Screen"), "systemImage": "arrow.up.left.and.arrow.down.right", "actionID": "win:fill:\(it.target)"],
            ["title": T("Full Screen (Space ใหม่)", "Full Screen (new Space)"), "systemImage": "rectangle.inset.filled", "actionID": "win:native:\(it.target)"],
            ["title": T("สลับไปเฉย ๆ", "Switch Only"), "systemImage": "macwindow", "actionID": "win:front:\(it.target)"],
            ["title": T("ครึ่งจอซ้าย", "Left Half"), "systemImage": "rectangle.lefthalf.filled", "actionID": "win:left:\(it.target)"],
            ["title": T("ครึ่งจอขวา", "Right Half"), "systemImage": "rectangle.righthalf.filled", "actionID": "win:right:\(it.target)"],
            ["title": T("ซ่อนแอป", "Hide App"), "systemImage": "eye.slash", "actionID": "win:hide:\(it.target)"],
            ["title": T("ปิดแอป", "Quit App"), "systemImage": "xmark.circle", "actionID": "win:quit:\(it.target)", "role": "destructive"],
        ]
        return c
    }

    func winBody(smallIcons: Bool) -> [J] {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var body: [J] = []
        if !AXIsProcessTrusted() {
            body.append(text(T("ต้องเปิดสิทธิ์ Accessibility ให้ DynamicLake", "DynamicLake needs Accessibility"), style: "compact", tint: "orange"))
        }
        // ตาราง 4 คอลัมน์ เลื่อนขึ้นลง (แถวเลื่อนแนวนอนเลื่อนไม่ได้ใน lake)
        if winItems.isEmpty {
            body.append(scroll([emptyState("macwindow", T("ไม่มีหน้าต่างที่เปิดอยู่", "No open windows"))]))
            return body
        }
        let cards: [J] = winItems.enumerated().map { winCard($1, slot: $0, frontPID: frontPID, smallIcons: smallIcons) }
        var rows: [J] = []
        var k = 0
        while k < cards.count {
            // กระจาย 4 ช่องให้เต็มความกว้างและอยู่กึ่งกลาง; แถวสุดท้ายที่ไม่ครบใช้ช่องว่างขนาดเท่าการ์ดแทน
            var row: [J] = [spacer()]
            for c in 0..<4 {
                row.append(k + c < cards.count ? cards[k + c] : spacer(76))
                row.append(spacer())
            }
            rows.append(hstack(row, spacing: 0))
            k += 4
        }
        body.append(scroll(rows, spacing: 10))
        return body
    }

    func sendWinAssets() {
        guard features.contains("imageAssets") else { return }
        for (slot, it) in winItems.enumerated() {
            guard let wid = it.windowID, let d = thumbs[wid] else { continue }
            if let s = slotSent[slot], s.0 == wid, s.1 == d.count { continue }
            link.send(["schemaVersion": 1, "requestID": "asset-t\(slot)", "type": "asset",
                       "asset": ["id": "t\(slot)", "mimeType": "image/jpeg", "base64Data": d.base64EncodedString()]])
            slotSent[slot] = (wid, d.count)
        }
    }

    // MARK: Arrange (จัดหน้าต่าง)

    static func U(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

    /// ตำแหน่งแบบสัดส่วนของพื้นที่จอ (0…1, จุดเริ่มบนซ้าย)
    static let unitLayouts: [String: CGRect] = [
        "left": U(0, 0, 0.5, 1), "right": U(0.5, 0, 0.5, 1), "top": U(0, 0, 1, 0.5), "bottom": U(0, 0.5, 1, 0.5),
        "tl": U(0, 0, 0.5, 0.5), "tr": U(0.5, 0, 0.5, 0.5), "bl": U(0, 0.5, 0.5, 0.5), "br": U(0.5, 0.5, 0.5, 0.5),
        "l3": U(0, 0, 1.0 / 3, 1), "c3": U(1.0 / 3, 0, 1.0 / 3, 1), "r3": U(2.0 / 3, 0, 1.0 / 3, 1),
        "l23": U(0, 0, 2.0 / 3, 1), "r23": U(1.0 / 3, 0, 2.0 / 3, 1), "chalf": U(0.25, 0, 0.5, 1),
        "max": U(0, 0, 1, 1), "almost": U(0.05, 0.05, 0.9, 0.9),
    ]

    /// ชุดจัดหลายแอป — แต่ละช่องใส่ได้ 1 หน้าต่าง
    static let presets: [(id: String, th: String, en: String, slots: [CGRect])] = [
        ("lr", "ซ้าย | ขวา", "Left | Right", [U(0, 0, 0.5, 1), U(0.5, 0, 0.5, 1)]),
        ("w64", "ซ้ายกว้าง | ขวาแคบ", "Wide Left | Right", [U(0, 0, 0.64, 1), U(0.64, 0, 0.36, 1)]),
        ("tb", "บน / ล่าง", "Top / Bottom", [U(0, 0, 1, 0.5), U(0, 0.5, 1, 0.5)]),
        ("c3", "3 คอลัมน์", "3 Columns", [U(0, 0, 1.0 / 3, 1), U(1.0 / 3, 0, 1.0 / 3, 1), U(2.0 / 3, 0, 1.0 / 3, 1)]),
        ("m3", "ใหญ่ซ้าย + ขวาบน/ล่าง", "Big Left + 2 Right", [U(0, 0, 0.5, 1), U(0.5, 0, 0.5, 0.5), U(0.5, 0.5, 0.5, 0.5)]),
        ("m3r", "ซ้ายบน/ล่าง + ใหญ่ขวา", "2 Left + Big Right", [U(0, 0, 0.5, 0.5), U(0, 0.5, 0.5, 0.5), U(0.5, 0, 0.5, 1)]),
        ("q4", "4 มุม (ซ้าย/ขวา บน/ล่าง)", "4 Corners", [U(0, 0, 0.5, 0.5), U(0.5, 0, 0.5, 0.5), U(0, 0.5, 0.5, 0.5), U(0.5, 0.5, 0.5, 0.5)]),
        ("g6", "6 ช่อง (3×2) จอใหญ่", "Grid 3 × 2", [U(0, 0, 1.0 / 3, 0.5), U(1.0 / 3, 0, 1.0 / 3, 0.5), U(2.0 / 3, 0, 1.0 / 3, 0.5),
                                                  U(0, 0.5, 1.0 / 3, 0.5), U(1.0 / 3, 0.5, 1.0 / 3, 0.5), U(2.0 / 3, 0.5, 1.0 / 3, 0.5)]),
    ]

    func arrName(_ k: String) -> String {
        switch k {
        case "left": return T("ครึ่งซ้าย", "Left Half")
        case "right": return T("ครึ่งขวา", "Right Half")
        case "top": return T("ครึ่งบน", "Top Half")
        case "bottom": return T("ครึ่งล่าง", "Bottom Half")
        case "tl": return T("มุมซ้ายบน", "Top Left")
        case "tr": return T("มุมขวาบน", "Top Right")
        case "bl": return T("มุมซ้ายล่าง", "Bottom Left")
        case "br": return T("มุมขวาล่าง", "Bottom Right")
        case "l3": return T("⅓ ซ้าย", "Left Third")
        case "c3": return T("⅓ กลาง", "Center Third")
        case "r3": return T("⅓ ขวา", "Right Third")
        case "l23": return T("⅔ ซ้าย", "Left Two Thirds")
        case "r23": return T("⅔ ขวา", "Right Two Thirds")
        case "chalf": return T("กลางจอ ครึ่งความกว้าง", "Center Half")
        case "max": return T("เต็มพื้นที่", "Maximize")
        case "almost": return T("เกือบเต็ม (90%)", "Almost Maximize")
        case "center": return T("ย้ายไปกลางจอ", "Center")
        case "smaller": return T("เล็กลง", "Smaller")
        case "larger": return T("ใหญ่ขึ้น", "Larger")
        case "next": return T("ย้ายไปจอถัดไป", "Next Display")
        case "prev": return T("ย้ายไปจอก่อนหน้า", "Previous Display")
        case "maxh": return T("สูงเต็มจอ (กว้างเท่าเดิม)", "Maximize Height")
        case "restore": return T("กลับขนาด/ตำแหน่งก่อนจัด", "Restore")
        case "fs": return T("Full Screen เปิด/ปิด", "Toggle Full Screen")
        case "grid": return T("เรียงเป็นตาราง (ทุกหน้าต่าง)", "Tile Grid (all windows)")
        case "cols": return T("เรียงเป็นคอลัมน์", "Side by Side")
        case "rows": return T("เรียงซ้อนเป็นแถว", "Stacked Rows")
        case "main": return T("หน้าต่างหลักซ้าย + ที่เหลือขวา", "Main Left + Stack")
        case "cascade": return T("เรียงซ้อนเหลื่อม", "Cascade")
        case "maxall": return T("ขยายทุกหน้าต่าง", "Maximize All")
        case "centerall": return T("ทุกหน้าต่างไปกลางจอ", "Center All")
        case "hide": return T("ซ่อนแอปอื่น", "Hide Others")
        case "show": return T("แสดงแอปที่ซ่อนทั้งหมด", "Show All Apps")
        default: return k
        }
    }

    func isLakeApp(_ app: NSRunningApplication) -> Bool {
        let bid = app.bundleIdentifier ?? ""
        return app.processIdentifier == getpid() || bid.localizedCaseInsensitiveContains("dynamiclake")
            || (app.localizedName ?? "").localizedCaseInsensitiveContains("DynamicLake")
    }

    /// แอปที่ผู้ใช้กำลังใช้อยู่ (ไม่ใช่ DynamicLake)
    func arrangeTargetApp() -> NSRunningApplication? {
        if let f = NSWorkspace.shared.frontmostApplication, f.activationPolicy == .regular, !isLakeApp(f) { return f }
        if let p = lastFrontPID, let a = NSRunningApplication(processIdentifier: p), !a.isTerminated { return a }
        return nil
    }

    func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    func axBool(_ el: AXUIElement, _ attr: String) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return false }
        return (v as? Bool) ?? false
    }

    /// หน้าต่างปกติ (ไม่ใช่ panel/dialog, ไม่ถูกย่อ)
    func isStandard(_ w: AXUIElement) -> Bool {
        if axBool(w, kAXMinimizedAttribute) { return false }
        if let sub = axString(w, kAXSubroleAttribute), sub != (kAXStandardWindowSubrole as String) { return false }
        let f = frame(of: w)
        return f.width >= 120 && f.height >= 80
    }

    func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 1.0)
        for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(appEl, attr as CFString, &v) == .success, let v,
               CFGetTypeID(v) == AXUIElementGetTypeID() {
                let w = v as! AXUIElement
                if isStandard(w) { return w }
            }
        }
        return axWindows(pid).first(where: { isStandard($0) })
    }

    var primaryH: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// Cocoa (ล่างซ้าย) → AX (บนซ้าย)
    func axRect(_ r: NSRect) -> CGRect { CGRect(x: r.minX, y: primaryH - r.maxY, width: r.width, height: r.height) }

    func screen(forAX f: CGRect) -> NSScreen? {
        let c = CGPoint(x: f.midX, y: primaryH - f.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(c) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    func workArea(_ s: NSScreen) -> CGRect { axRect(s.visibleFrame) }

    /// แปลงสัดส่วน → พิกัดจริง พร้อมช่องว่างระหว่างหน้าต่าง (Window Gap)
    func place(_ u: CGRect, in a: CGRect) -> CGRect {
        let g = CGFloat(arrGap)
        let area = a.insetBy(dx: g / 2, dy: g / 2)
        let r = CGRect(x: area.minX + u.minX * area.width, y: area.minY + u.minY * area.height,
                       width: u.width * area.width, height: u.height * area.height)
        return r.insetBy(dx: g / 2, dy: g / 2).integral
    }

    func clamp(_ r: CGRect, to a: CGRect) -> CGRect {
        let w = min(r.width, a.width), h = min(r.height, a.height)
        let x = min(max(r.minX, a.minX), a.maxX - w), y = min(max(r.minY, a.minY), a.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    func setFrame(_ w: AXUIElement, _ r: CGRect) {
        var pos = r.origin, size = r.size
        guard let pv = AXValueCreate(.cgPoint, &pos), let sv = AXValueCreate(.cgSize, &size) else { return }
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sv)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pv)   // บางแอปต้องตั้งซ้ำหลังเปลี่ยนขนาด
    }

    func pushUndo(_ wins: [AXUIElement]) {
        guard !wins.isEmpty else { return }
        undoStack.append(wins.map { ($0, frame(of: $0)) })
        if undoStack.count > 15 { undoStack.removeFirst() }
    }

    func undoArrange() {
        guard let last = undoStack.popLast() else { return }
        for (w, f) in last { setFrame(w, f) }
        scheduleRender()
    }

    func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 3 && abs(a.minY - b.minY) <= 3 && abs(a.width - b.width) <= 3 && abs(a.height - b.height) <= 3
    }

    /// ย้ายหน้าต่าง + จำตำแหน่งก่อนจัดไว้ให้ "กลับขนาดเดิม" (จัดต่อกันหลายครั้ง จะจำตำแหน่งก่อนครั้งแรก)
    func move(_ w: AXUIElement, _ r: CGRect) {
        var id: CGWindowID = 0
        let hasID = _AXUIElementGetWindow(w, &id) == .success && id != 0
        let cur = frame(of: w)
        setFrame(w, r)
        guard hasID else { return }
        let orig = restoreMap[id].flatMap { near($0.applied, cur) ? $0.orig : nil } ?? cur
        restoreMap[id] = (orig, frame(of: w))
        if restoreMap.count > 300, let k = restoreMap.keys.first { restoreMap[k] = nil }
    }

    func finishArrange() {
        if arrClose { closeLake() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if self.tab == "arr" { self.refreshCandsAsync() } }
    }

    func raiseWin(_ w: WinRef) {
        AXUIElementPerformAction(w.el, kAXRaiseAction as CFString)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(w.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    // — หน้าต่างเดียว —

    func arrangeOne(_ k: String) {
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        guard let app = arrangeTargetApp(), let w = focusedWindow(app.processIdentifier) else {
            flash(id: "arr", symbol: "macwindow", tint: "orange", message: T("ไม่พบหน้าต่างที่จะจัด", "No window to arrange"))
            return
        }
        if k == "restore" {
            var id: CGWindowID = 0
            guard _AXUIElementGetWindow(w, &id) == .success, let saved = restoreMap[id] else {
                flash(id: "arr", symbol: "arrow.uturn.backward", tint: "orange",
                      message: T("หน้าต่างนี้ยังไม่เคยจัด จึงไม่มีตำแหน่งเดิม", "Nothing to restore for this window"))
                return
            }
            pushUndo([w])
            setFrame(w, saved.orig)
            restoreMap[id] = nil
            finishArrange(); return
        }
        let isFS = axBool(w, "AXFullScreen")
        if k == "fs" {
            AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, isFS ? kCFBooleanFalse! : kCFBooleanTrue!)
            finishArrange(); return
        }
        if isFS {      // ออกจาก Full Screen ก่อน รอ animation แล้วค่อยจัด
            AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, kCFBooleanFalse)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.applyOne(k, to: w) }
            finishArrange(); return
        }
        pushUndo([w])
        applyOne(k, to: w)
        finishArrange()
    }

    func applyOne(_ k: String, to w: AXUIElement) {
        let f = frame(of: w)
        guard let scr = screen(forAX: f) else { return }
        let area = workArea(scr)
        if let u = LakeLava.unitLayouts[k] { move(w, place(u, in: area)); return }
        switch k {
        case "center":
            let s = CGSize(width: min(f.width, area.width), height: min(f.height, area.height))
            move(w, CGRect(x: area.midX - s.width / 2, y: area.midY - s.height / 2, width: s.width, height: s.height).integral)
        case "maxh":
            let g = CGFloat(arrGap)
            move(w, clamp(CGRect(x: f.minX, y: area.minY + g, width: f.width, height: area.height - 2 * g), to: area))
        case "smaller", "larger":
            let m: CGFloat = k == "smaller" ? 0.85 : 1.15
            let s = CGSize(width: max(320, f.width * m), height: max(220, f.height * m))
            move(w, clamp(CGRect(x: f.midX - s.width / 2, y: f.midY - s.height / 2, width: s.width, height: s.height), to: area))
        case "next", "prev":
            let screens = NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }
            guard screens.count > 1, let i = screens.firstIndex(of: scr) else { return }
            let j = (i + (k == "next" ? 1 : screens.count - 1)) % screens.count
            let dst = workArea(screens[j])
            let r = CGRect(x: dst.minX + (f.minX - area.minX) / area.width * dst.width,
                           y: dst.minY + (f.minY - area.minY) / area.height * dst.height,
                           width: f.width / area.width * dst.width, height: f.height / area.height * dst.height)
            move(w, clamp(r, to: dst))
        default: break
        }
    }

    // — หลายหน้าต่าง —

    /// หน้าต่างที่เห็นบนจอ (Space ปัจจุบัน) เรียงจากหน้าสุด → หลังสุด; scr = nil คือทุกจอ
    /// จับคู่หน้าต่าง AX ↔ CGWindow ด้วย _AXUIElementGetWindow → ถ้าไม่ได้ ใช้ตำแหน่ง/ขนาด → ถ้ายังไม่ได้ ใช้ id สำรอง
    func screenWindows(on scr: NSScreen?) -> [WinRef] {
        struct CGW { let id: CGWindowID; let pid: pid_t; let rect: CGRect; let rank: Int }
        var cgw: [CGW] = []
        if let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for i in infos where (i[kCGWindowLayer as String] as? Int) == 0 {
                guard let n = i[kCGWindowNumber as String] as? NSNumber, let p = i[kCGWindowOwnerPID as String] as? NSNumber,
                      let bd = i[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bd as CFDictionary) else { continue }
                cgw.append(CGW(id: CGWindowID(n.uint32Value), pid: pid_t(p.int32Value), rect: rect, rank: cgw.count))
            }
        }
        let full = scr.map { axRect($0.frame) }
        let me = getpid()
        var used = Set<CGWindowID>()
        var out: [(Double, WinRef)] = []
        var nApps = 0, nAX = 0, nStd = 0, nID = 0, nPos = 0, nSyn = 0
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isTerminated && !app.isHidden && app.processIdentifier != me && !isLakeApp(app) {
            let pid = app.processIdentifier
            let mine = cgw.filter { $0.pid == pid }
            guard let appRank = mine.map(\.rank).min() else { continue }      // แอปนี้ไม่มีหน้าต่างบนจอ (Space นี้)
            nApps += 1
            let all = axWindows(pid)
            nAX += all.count
            let wins = all.filter { isStandard($0) && !axBool($0, "AXFullScreen") }
            nStd += wins.count
            for (idx, w) in wins.enumerated() {
                let f = frame(of: w)
                if let full, !full.contains(CGPoint(x: f.midX, y: f.midY)) { continue }
                var hit: CGW?
                var wid: CGWindowID = 0
                if _AXUIElementGetWindow(w, &wid) == .success, wid != 0 {
                    hit = mine.first { $0.id == wid && !used.contains($0.id) }
                    if hit != nil { nID += 1 }
                }
                if hit == nil {
                    hit = mine.first { c in
                        !used.contains(c.id) && abs(c.rect.minX - f.minX) <= 4 && abs(c.rect.minY - f.minY) <= 4
                            && abs(c.rect.width - f.width) <= 4 && abs(c.rect.height - f.height) <= 4
                    }
                    if hit != nil { nPos += 1 }
                }
                let id: CGWindowID
                let rank: Double
                if let c = hit {
                    id = c.id; rank = Double(c.rank)
                } else {      // id สำรองที่คงที่ (pid + ลำดับ) ให้ยังเลือก/จัดได้
                    id = 0xF000_0000 | (CGWindowID(UInt32(truncatingIfNeeded: pid) & 0xFFFF) << 8) | CGWindowID(min(idx, 255))
                    rank = Double(appRank) + 0.5 + Double(idx) / 100
                    nSyn += 1
                }
                used.insert(id)
                out.append((rank, WinRef(id: id, pid: pid, el: w, frame: f, title: axString(w, kAXTitleAttribute) ?? "",
                                         bundle: app.bundleIdentifier ?? "", index: idx)))
            }
        }
        let diag = "cg=\(cgw.count) apps=\(nApps) ax=\(nAX) std=\(nStd) id=\(nID) pos=\(nPos) alt=\(nSyn) → \(out.count)"
        if out.isEmpty || nSyn > 0 { log("screenWindows \(diag)") }
        if out.isEmpty {
            return cgCandidates().compactMap { resolve($0) }.filter { w in
                if axBool(w.el, "AXFullScreen") { return false }
                if let full { return full.contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) }
                return true
            }
        }
        return out.sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    func arrangeScreen() -> NSScreen? {
        if let app = arrangeTargetApp(), let w = focusedWindow(app.processIdentifier) { return screen(forAX: frame(of: w)) }
        return NSScreen.main
    }

    func gridUnit(_ i: Int, _ n: Int) -> CGRect {
        let cols = n <= 3 ? n : Int(ceil(sqrt(Double(n))))
        let rows = Int(ceil(Double(n) / Double(cols)))
        let r = i / cols
        let inRow = r == rows - 1 ? n - r * cols : cols
        let c = i - r * cols
        return CGRect(x: CGFloat(c) / CGFloat(inRow), y: CGFloat(r) / CGFloat(rows),
                      width: 1 / CGFloat(inRow), height: 1 / CGFloat(rows))
    }

    func arrangeAll(_ mode: String) {
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        if mode == "hide" || mode == "show" {
            let keep = arrangeTargetApp()?.processIdentifier
            for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && !app.isTerminated && !isLakeApp(app) && app.processIdentifier != keep {
                AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), kAXHiddenAttribute as CFString,
                                             mode == "hide" ? kCFBooleanTrue! : kCFBooleanFalse!)
            }
            finishArrange(); return
        }
        guard let scr = arrangeScreen() else { return }
        var wins = screenWindows(on: scr)
        // หน้าต่างของแอปที่ใช้อยู่ไว้หน้าสุดเสมอ
        if let pid = arrangeTargetApp()?.processIdentifier, let fw = focusedWindow(pid),
           let i = wins.firstIndex(where: { CFEqual($0.el, fw) }) {
            wins.insert(wins.remove(at: i), at: 0)
        }
        guard !wins.isEmpty else {
            flash(id: "arr", symbol: "macwindow", tint: "orange", message: T("ไม่มีหน้าต่างบนจอนี้", "No windows on this screen"))
            return
        }
        let caps = ["cols": 6, "rows": 5, "main": 7, "grid": 12, "cascade": 12]
        wins = Array(wins.prefix(caps[mode] ?? 30))
        let area = workArea(scr)
        let n = wins.count
        pushUndo(wins.map(\.el))
        for (i, w) in wins.enumerated() {
            let fn = CGFloat(n), fi = CGFloat(i)
            let r: CGRect
            switch mode {
            case "grid": r = place(gridUnit(i, n), in: area)
            case "cols": r = place(CGRect(x: fi / fn, y: 0, width: 1 / fn, height: 1), in: area)
            case "rows": r = place(CGRect(x: 0, y: fi / fn, width: 1, height: 1 / fn), in: area)
            case "main":
                r = place(n == 1 ? LakeLava.U(0, 0, 1, 1)
                          : (i == 0 ? LakeLava.U(0, 0, 0.6, 1) : LakeLava.U(0.6, (fi - 1) / (fn - 1), 0.4, 1 / (fn - 1))), in: area)
            case "cascade":
                let step: CGFloat = n > 1 ? min(0.045, 0.28 / (fn - 1)) : 0
                let k = fn - 1 - fi                 // หน้าต่างหน้าสุดอยู่ล่างขวาสุด
                r = CGRect(x: area.minX + area.width * (0.03 + k * step), y: area.minY + area.height * (0.03 + k * step),
                           width: area.width * 0.66, height: area.height * 0.66).integral
            case "maxall": r = place(LakeLava.U(0, 0, 1, 1), in: area)
            case "centerall":
                r = CGRect(x: area.midX - w.frame.width / 2, y: area.midY - w.frame.height / 2,
                           width: w.frame.width, height: w.frame.height)
            default: return
            }
            move(w.el, clamp(r, to: area))
        }
        finishArrange()
    }

    // — จัดหลายแอปแบบเลือกเอง (เช่น แอป 1 ซ้าย, แอป 2 ขวา / 4 มุม) —

    func presetSlots() -> [CGRect] { LakeLava.presets.first { $0.id == arrPreset }?.slots ?? [] }

    func slotLabel(_ u: CGRect) -> String {
        let v = u.height > 0.99 ? "" : (u.midY < 0.5 ? T("บน", "Top") : T("ล่าง", "Bottom"))
        let h = u.width > 0.99 ? "" : (u.midX < 0.45 ? T("ซ้าย", "Left") : (u.midX > 0.55 ? T("ขวา", "Right") : T("กลาง", "Center")))
        if v.isEmpty && h.isEmpty { return T("เต็ม", "Full") }
        return isThai ? h + v : [v, h].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// เติมช่องที่ว่าง/หน้าต่างที่ปิดไปแล้ว ด้วยหน้าต่างที่ใช้ล่าสุดที่ยังไม่ถูกเลือก
    var candsLoading = false

    /// โหลดรายการหน้าต่างในเบื้องหลัง แล้วค่อยวาดใหม่ (AX ของบางแอปตอบช้า)
    func refreshCandsAsync() {
        assignPicks(cgCandidates())
        if tab == "arr" { scheduleRender() }
    }

    func refreshCands() { assignPicks(cgCandidates()) }

    /// รายการหน้าต่างให้เลือก — อ่านจาก CGWindowList แบบเดียวกับแท็บ "หน้าต่าง" (ไม่พึ่ง Accessibility ตอนแสดงรายการ)
    /// el เป็นตัวแทนชั่วคราว จะหา AX window จริงตอนกด "จัดเลย" (resolve)
    func cgCandidates() -> [WinRef] {
        let me = getpid()
        var out: [WinRef] = []
        var perApp: [pid_t: Int] = [:]
        var nCG = 0
        if let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            nCG = infos.count
            for i in infos {
                guard (i[kCGWindowLayer as String] as? Int) == 0,
                      let pidN = i[kCGWindowOwnerPID as String] as? NSNumber,
                      let idN = i[kCGWindowNumber as String] as? NSNumber,
                      let bd = i[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: bd as CFDictionary),
                      rect.width >= 120, rect.height >= 80 else { continue }
                let pid = pid_t(pidN.int32Value)
                if pid == me { continue }
                if let al = i[kCGWindowAlpha as String] as? Double, al <= 0.01 { continue }
                guard let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                      !isLakeApp(app) else { continue }
                let idx = perApp[pid, default: 0]
                perApp[pid] = idx + 1
                out.append(WinRef(id: CGWindowID(idN.uint32Value), pid: pid, el: AXUIElementCreateApplication(pid), frame: rect,
                                  title: i[kCGWindowName as String] as? String ?? "", bundle: app.bundleIdentifier ?? "", index: idx))
                if out.count >= 12 { break }
            }
        }
        arrDiag = "cg=\(nCG) → \(out.count)"
        if out.isEmpty { log("cgCandidates \(arrDiag)") }
        return out
    }

    /// หา AX window จริงของรายการที่เลือก (id → ตำแหน่ง/ขนาด)
    func resolve(_ w: WinRef) -> WinRef? {
        guard let el = findWindow(pid: w.pid, windowID: w.id, hint: w.frame) else {
            log("resolve failed pid=\(w.pid) id=\(w.id) ax=\(axWindows(w.pid).count)")
            return nil
        }
        return WinRef(id: w.id, pid: w.pid, el: el, frame: frame(of: el), title: w.title, bundle: w.bundle, index: w.index)
    }

    func assignPicks(_ wins: [WinRef]) {
        arrCands = wins
        let ids = arrCands.map(\.id)
        let n = presetSlots().count
        var out: [CGWindowID] = []
        for i in 0..<n {
            let cur = i < arrPicks.count ? arrPicks[i] : 0
            if cur != 0, ids.contains(cur), !out.contains(cur) { out.append(cur); continue }
            let reserved = Set(arrPicks.prefix(n).filter { ids.contains($0) })
            let free = ids.first { !out.contains($0) && !reserved.contains($0) } ?? ids.first { !out.contains($0) }
            out.append(free ?? 0)
        }
        arrPicks = out + arrPicks.dropFirst(n).filter { ids.contains($0) && !out.contains($0) }   // จำตัวเลือกช่องเกินไว้เผื่อเปลี่ยนชุด
    }

    func setPick(slot: Int, id: CGWindowID) {
        while arrPicks.count <= slot { arrPicks.append(0) }
        if let j = arrPicks.firstIndex(of: id), j != slot { arrPicks[j] = arrPicks[slot] }   // สลับกับช่องที่มีอยู่แล้ว
        arrPicks[slot] = id
        scheduleRender()
    }

    func cyclePick(_ slot: Int) {
        refreshCands()
        guard !arrCands.isEmpty, slot < arrPicks.count else { scheduleRender(); return }
        let cur = arrCands.firstIndex { $0.id == arrPicks[slot] } ?? -1
        setPick(slot: slot, id: arrCands[(cur + 1) % arrCands.count].id)
    }

    func applyPreset() {
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        refreshCands()
        let slots = presetSlots()
        // จอที่ลูกศรเมาส์อยู่ (จอที่เพิ่งกด lake)
        let mouse = NSEvent.mouseLocation
        guard let scr = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = workArea(scr)
        var pairs: [(WinRef, CGRect)] = []
        for (i, u) in slots.enumerated() where i < arrPicks.count {
            guard let c = arrCands.first(where: { $0.id == arrPicks[i] }) else { continue }
            if let w = resolve(c) {
                if axBool(w.el, "AXFullScreen") { AXUIElementSetAttributeValue(w.el, "AXFullScreen" as CFString, kCFBooleanFalse) }
                pairs.append((w, place(u, in: area)))
            }
        }
        guard !pairs.isEmpty else {
            flash(id: "arr", symbol: "macwindow", tint: "orange",
                  message: arrCands.isEmpty ? T("ยังไม่ได้เลือกหน้าต่าง", "No windows selected")
                                            : T("ขยับหน้าต่างไม่ได้ (ตรวจสิทธิ์ Accessibility)", "Couldn't move windows (check Accessibility)"))
            return
        }
        pushUndo(pairs.map { $0.0.el })
        for (w, r) in pairs { move(w.el, r) }
        // จำเป็น "ชุดล่าสุด" (ตามแอป) ไว้กดซ้ำได้
        let slotApps: [RecentApp?] = slots.indices.map { i in
            guard i < arrPicks.count, let w = arrCands.first(where: { $0.id == arrPicks[i] }), !w.bundle.isEmpty else { return nil }
            let name = NSRunningApplication(processIdentifier: w.pid)?.localizedName ?? w.bundle
            return RecentApp(bundle: w.bundle, name: name, title: w.title)
        }
        rememberRecent(RecentSet(preset: arrPreset, apps: slotApps))
        finishArrange()
        // ยกทุกหน้าต่างขึ้นมาให้เห็นครบ โดยช่องแรกอยู่หน้าสุด
        for (k, pair) in pairs.reversed().enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(k + 1)) { self.raiseWin(pair.0) }
        }
    }

    // — ชุดที่เคยจัด (แบบ ↺ ใน Alfred: กดซ้ำได้ เปิดแอปให้ถ้ายังไม่เปิด) —

    func loadRecents() {
        if let d = try? Data(contentsOf: recentsFile), let r = try? JSONDecoder().decode([RecentSet].self, from: d) { recents = r }
    }

    func saveRecents() {
        if let d = try? JSONEncoder().encode(recents) { try? d.write(to: recentsFile, options: .atomic) }
    }

    func recentSig(_ r: RecentSet) -> String { r.preset + ":" + r.apps.map { $0?.bundle ?? "-" }.joined(separator: "|") }

    func rememberRecent(_ r: RecentSet) {
        guard r.apps.contains(where: { $0 != nil }) else { return }
        let sig = recentSig(r)
        recents = [r] + recents.filter { recentSig($0) != sig }
        if recents.count > 8 { recents = Array(recents.prefix(8)) }
        saveRecents()
    }

    /// หาหน้าต่างของแอป: แสดงแอปที่ซ่อน · คืนหน้าต่างที่ย่อ · ถ้ายังไม่เปิด/ไม่มีหน้าต่าง จะเปิดแอปแล้วรอ ~8 วิ (เรียกจาก background)
    func windowForApp(_ a: RecentApp, excluding used: Set<CGWindowID>) -> (AXUIElement, pid_t)? {
        func running() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: a.bundle).first { !$0.isTerminated }
        }
        func pick(_ pid: pid_t) -> AXUIElement? {
            let all = axWindows(pid).filter { w in
                var id: CGWindowID = 0
                return !(_AXUIElementGetWindow(w, &id) == .success && used.contains(id))
            }
            var std = all.filter { isStandard($0) }
            if std.isEmpty, let m = all.first(where: { axBool($0, kAXMinimizedAttribute) }) {
                AXUIElementSetAttributeValue(m, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                Thread.sleep(forTimeInterval: 0.4)
                std = isStandard(m) ? [m] : []
            }
            if !a.title.isEmpty, let t = std.first(where: { axString($0, kAXTitleAttribute) == a.title }) { return t }
            if let fw = focusedWindow(pid), std.contains(where: { CFEqual($0, fw) }) { return fw }
            return std.first
        }
        if let app = running() {
            if app.isHidden { app.unhide(); Thread.sleep(forTimeInterval: 0.25) }
            if let w = pick(app.processIdentifier) { return (w, app.processIdentifier) }
        }
        // ยังไม่เปิด หรือเปิดอยู่แต่ไม่มีหน้าต่าง → เปิด/reopen (แอปส่วนใหญ่จะสร้างหน้าต่างใหม่)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.bundle) else { return nil }
        DispatchQueue.main.sync {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
        }
        for _ in 0..<32 {
            Thread.sleep(forTimeInterval: 0.25)
            if let app = running(), let w = pick(app.processIdentifier) { return (w, app.processIdentifier) }
        }
        return nil
    }

    func applyRecent(_ i: Int) {
        guard i < recents.count, !recentBusy else { return }
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        let r = recents[i]
        guard let p = LakeLava.presets.first(where: { $0.id == r.preset }) else { return }
        arrPreset = r.preset
        let mouse = NSEvent.mouseLocation     // จอที่ลูกศรเมาส์อยู่
        guard let scr = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = workArea(scr)
        let targets = p.slots.map { place($0, in: area) }
        recentBusy = true
        rememberRecent(r)
        if arrClose { closeLake() }
        DispatchQueue.global(qos: .userInitiated).async {
            var used = Set<CGWindowID>()
            var found: [(Int, AXUIElement, pid_t)] = []
            var failed: [String] = []
            for (slot, app) in r.apps.enumerated() where slot < targets.count {
                guard let app else { continue }
                if let m = self.windowForApp(app, excluding: used) {
                    var id: CGWindowID = 0
                    if _AXUIElementGetWindow(m.0, &id) == .success { used.insert(id) }
                    found.append((slot, m.0, m.1))
                } else { failed.append(app.name) }
            }
            DispatchQueue.main.async {
                self.recentBusy = false
                self.pushUndo(found.map { $0.1 })
                for f in found { self.move(f.1, targets[f.0]) }
                // ยกทุกหน้าต่างขึ้นมา โดยช่องแรกอยู่หน้าสุด
                for (k, f) in found.reversed().enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(k + 1)) {
                        AXUIElementPerformAction(f.1, kAXRaiseAction as CFString)
                        AXUIElementSetAttributeValue(AXUIElementCreateApplication(f.2), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    }
                }
                if !failed.isEmpty {
                    self.flash(id: "arr", symbol: "exclamationmark.triangle", tint: "orange",
                               message: T("จัดไม่ได้: ", "Couldn't arrange: ") + failed.joined(separator: ", "))
                }
                log("recent \(r.preset): \(found.count) placed, failed=\(failed)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if self.tab == "arr" { self.refreshCandsAsync() } }
                self.scheduleRender()
            }
        }
    }

    // — เลย์เอาต์ที่บันทึกไว้ —

    func loadLayouts() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: layoutsFile), let l = try? dec.decode([String: SavedLayout].self, from: d) { layouts = l }
    }

    func saveLayouts() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(layouts) { try? d.write(to: layoutsFile, options: .atomic) }
    }

    func saveLayout(_ slot: String) {
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        let wins = screenWindows(on: nil)
        guard !wins.isEmpty else { return }
        layouts[slot] = SavedLayout(date: Date(), wins: wins.map {
            SavedWin(bundle: $0.bundle, title: $0.title, index: $0.index, x: Double($0.frame.minX), y: Double($0.frame.minY),
                     w: Double($0.frame.width), h: Double($0.frame.height))
        })
        saveLayouts()
        markCopied("lay-\(slot)")
        log("saved layout \(slot): \(wins.count) windows")
    }

    func loadLayout(_ slot: String) {
        guard let L = layouts[slot] else { return }
        guard AXIsProcessTrusted() else { requestAccessibilityIfNeeded(); return }
        let wanted = Set(L.wins.map(\.bundle))
        var byBundle: [String: [(AXUIElement, String)]] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            guard let bid = app.bundleIdentifier, wanted.contains(bid) else { continue }
            if app.isHidden { app.unhide() }
            let ws = axWindows(app.processIdentifier).filter { isStandard($0) }
            byBundle[bid, default: []] += ws.map { ($0, axString($0, kAXTitleAttribute) ?? "") }
        }
        var pairs: [(AXUIElement, CGRect)] = []
        for sw in L.wins {
            guard var list = byBundle[sw.bundle], !list.isEmpty else { continue }
            let j = list.firstIndex { $0.1 == sw.title } ?? 0
            pairs.append((list.remove(at: j).0, CGRect(x: sw.x, y: sw.y, width: sw.w, height: sw.h)))
            byBundle[sw.bundle] = list
        }
        pushUndo(pairs.map { $0.0 })
        for (w, r) in pairs { move(w, r) }
        finishArrange()
        flash(id: "arr", symbol: "\(slot).square.fill", tint: "cyan",
              message: T("จัดตามเลย์เอาต์ \(slot): \(pairs.count)/\(L.wins.count) หน้าต่าง",
                         "Layout \(slot): \(pairs.count)/\(L.wins.count) windows"))
    }

    // — ไอคอนตัวอย่างเลย์เอาต์ (PNG วาดเอง) —

    func layoutPNG(_ key: String, _ rects: [CGRect], hi: Int? = nil, overlap: Bool = false, selected: Bool = false) -> String {
        let cacheKey = "\(key)|\(hi ?? -1)|\(selected)"
        if let c = layoutIconCache[cacheKey] { return c }
        let pt: CGFloat = 30
        let px = Int(pt * 2)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return "" }
        rep.size = NSSize(width: pt, height: pt)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let scr = NSRect(x: 1, y: 5.5, width: 28, height: 19)
        let outline = NSBezierPath(roundedRect: scr, xRadius: 3, yRadius: 3)
        NSColor(white: 1, alpha: selected ? 0.18 : 0.08).setFill(); outline.fill()
        (selected ? NSColor(srgbRed: 0.3, green: 0.8, blue: 1, alpha: 1) : NSColor(white: 1, alpha: 0.5)).setStroke()
        outline.lineWidth = selected ? 1.8 : 1.1; outline.stroke()
        let inner = scr.insetBy(dx: 2, dy: 2)
        let palette = [NSColor(srgbRed: 0.25, green: 0.75, blue: 1, alpha: 1), NSColor(srgbRed: 0.45, green: 0.55, blue: 1, alpha: 1),
                       NSColor(srgbRed: 0.3, green: 0.85, blue: 0.75, alpha: 1), NSColor(srgbRed: 0.7, green: 0.5, blue: 1, alpha: 1),
                       NSColor(srgbRed: 1, green: 0.62, blue: 0.3, alpha: 1), NSColor(srgbRed: 0.95, green: 0.45, blue: 0.7, alpha: 1)]
        for (i, u) in rects.enumerated() {
            let r = NSRect(x: inner.minX + u.minX * inner.width, y: inner.minY + (1 - u.maxY) * inner.height,
                           width: u.width * inner.width, height: u.height * inner.height).insetBy(dx: 0.6, dy: 0.6)
            let p = NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5)
            if let hi { (i == hi ? palette[0] : NSColor(white: 1, alpha: 0.16)).setFill() }
            else { palette[i % palette.count].setFill() }
            p.fill()
            if overlap { NSColor(white: 0, alpha: 0.5).setStroke(); p.lineWidth = 0.8; p.stroke() }
        }
        NSGraphicsContext.restoreGraphicsState()
        let b64 = rep.representation(using: .png, properties: [:])?.base64EncodedString() ?? ""
        layoutIconCache[cacheKey] = b64
        return b64
    }

    func layoutTile(_ key: String, _ rects: [CGRect], action: String, tip: String,
                    hi: Int? = nil, overlap: Bool = false, selected: Bool = false) -> J {
        ["type": "image", "source": "inlineData", "mimeType": "image/png",
         "base64Data": layoutPNG(key, rects, hi: hi, overlap: overlap, selected: selected), "size": 30,
         "actionID": action, "title": short(tip, 40)]
    }

    func oneTile(_ k: String) -> J {
        let u = LakeLava.unitLayouts[k] ?? LakeLava.U(0.25, 0.2, 0.5, 0.6)
        return layoutTile("one-\(k)", [u], action: "arr:one:\(k)", tip: arrName(k))
    }

    func tileRow(_ items: [J]) -> J { hstack([spacer()] + Array(items.prefix(14)) + [spacer()], spacing: 12) }

    func arrBody(compact: Bool = false) -> [J] {
        var body: [J] = []
        if !AXIsProcessTrusted() {
            body.append(text(T("ต้องเปิดสิทธิ์ Accessibility ให้ DynamicLake จึงจะจัดหน้าต่างได้", "DynamicLake needs Accessibility to move windows"),
                             style: "compact", tint: "orange"))
        }
        // แถวบนสุด: เลย์เอาต์ที่บันทึกไว้ (ซ้าย) + ย้อนกลับ (ขวา)
        var slots: [J] = [text(T("เลย์เอาต์ที่บันทึก", "Saved layouts"), style: "compact", weight: "semibold", tint: "cyan")]
        for s in ["1", "2", "3"] {
            let L = layouts[s]
            let done = copiedKey == "lay-\(s)"
            var h = hstack([
                sym("\(s).square.fill", size: 22, tint: L == nil ? "gray" : "cyan", action: L == nil ? "arr:save:\(s)" : "arr:load:\(s)",
                    tip: L == nil ? T("บันทึกตำแหน่งหน้าต่างตอนนี้", "Save current layout") : T("จัดตามเลย์เอาต์ \(s)", "Apply layout \(s)")),
                text(L.map { T("\($0.wins.count) หน้าต่าง", "\($0.wins.count) win") } ?? T("ว่าง", "empty"), style: "compact", tint: "gray"),
                plainButton(done ? "checkmark.circle.fill" : "square.and.arrow.down", "arr:save:\(s)", tint: done ? "green" : "gray", size: 14),
            ], spacing: 4)
            h["id"] = "lay-\(s)"
            var menu: [J] = [["title": T("บันทึกตำแหน่งตอนนี้", "Save current layout"), "systemImage": "square.and.arrow.down", "actionID": "arr:save:\(s)"]]
            if L != nil {
                menu.insert(["title": T("จัดตามเลย์เอาต์นี้", "Apply"), "systemImage": "rectangle.3.group", "actionID": "arr:load:\(s)"], at: 0)
                menu.append(["title": T("ลบ", "Delete"), "systemImage": "trash", "actionID": "arr:del:\(s)", "role": "destructive"])
            }
            h["contextMenu"] = menu
            slots.append(spacer(8)); slots.append(h)
        }
        slots.append(spacer())
        slots.append(pillButton(T("ย้อนกลับ", "Undo"), "arr:undo", symbol: "arrow.uturn.backward", tint: undoStack.isEmpty ? "gray" : "orange"))
        body.append(hstack(slots, spacing: 0))

        var rows: [J] = []

        // 1) หลายแอป: เลือกชุด → เลือกแอปแต่ละช่อง → จัดเลย
        let preset = LakeLava.presets.first { $0.id == arrPreset } ?? LakeLava.presets[0]
        rows.append(text(T("จัดหลายแอป · ", "Multiple apps · ") + T(preset.th, preset.en), style: "compact", weight: "semibold", tint: "cyan"))
        rows.append(tileRow(LakeLava.presets.map { p in
            layoutTile("pre-\(p.id)", p.slots, action: "arr:preset:\(p.id)", tip: T(p.th, p.en), selected: p.id == arrPreset)
        }))
        // ชุดที่เคยจัด — คลิกเพื่อจัดอีกครั้ง (เปิดแอปให้ถ้ายังไม่เปิด)
        if !recents.isEmpty {
            var recRow: [J] = [sym("clock.arrow.circlepath", size: 14, tint: "cyan",
                                   tip: T("ชุดที่เคยจัด · คลิกเพื่อจัดอีกครั้ง", "Recent sets · click to arrange again"))]
            for (i, rs) in recents.prefix(compact ? 2 : 3).enumerated() {
                guard let p = LakeLava.presets.first(where: { $0.id == rs.preset }) else { continue }
                let apps = rs.apps.compactMap { $0 }
                var items: [J] = [layoutTile("pre-\(p.id)", p.slots, action: "arr:rec:\(i)",
                                             tip: apps.map(\.name).joined(separator: " · "))]
                for a in apps.prefix(3) {
                    items.append(["type": "image", "source": "inlineData", "mimeType": "image/png",
                                  "base64Data": iconB64(NSWorkspace.shared.urlForApplication(withBundleIdentifier: a.bundle)?.path,
                                                        px: 32, cache: &iconCache),
                                  "size": 16, "actionID": "arr:rec:\(i)", "title": short(a.name, 40)])
                }
                if apps.count > 3 { items.append(text("+\(apps.count - 3)", style: "compact", tint: "gray")) }
                var h = hstack(items, spacing: 3)
                h["id"] = "rec-\(i)"
                h["contextMenu"] = [
                    ["title": T("จัดชุดนี้อีกครั้ง", "Arrange Again"), "systemImage": "rectangle.3.group", "actionID": "arr:rec:\(i)"],
                    ["title": T("ลบออกจากรายการ", "Remove"), "systemImage": "trash", "actionID": "arr:recdel:\(i)", "role": "destructive"],
                ]
                recRow.append(h)
            }
            recRow.append(spacer())
            rows.append(hstack(recRow, spacing: 14))
        }
        for (i, u) in preset.slots.enumerated() {
            let wid = i < arrPicks.count ? arrPicks[i] : 0
            let w = arrCands.first { $0.id == wid }
            let app = w.flatMap { NSRunningApplication(processIdentifier: $0.pid) }
            var appIcon: J = sym("questionmark.square.dashed", size: 18, tint: "gray")
            var label = arrCands.isEmpty ? T("— ยังไม่พบหน้าต่าง (คลิกเพื่อโหลดใหม่) —", "— no windows found (click to reload) —")
                                         : T("— ว่าง (เปิดแอปเพิ่ม) —", "— empty (open more apps) —")
            if let w {
                appIcon = ["type": "image", "source": "inlineData", "mimeType": "image/png",
                           "base64Data": iconB64(app?.bundleURL?.path, px: 36, cache: &iconCache), "size": 18,
                           "actionID": "arr:cyc:\(i)", "title": short(w.title.isEmpty ? (app?.localizedName ?? "App") : w.title, 40)]
                label = oneLine((app?.localizedName ?? "App") + (w.title.isEmpty ? "" : " — " + w.title), 54)
            }
            var parts: [J] = [
                layoutTile("pre-\(preset.id)", preset.slots, action: "arr:cyc:\(i)", tip: slotLabel(u), hi: i),
                text(short(slotLabel(u), 8), style: "compact", weight: "semibold", tint: "cyan"),
                appIcon,
                text(label, style: "compact", weight: "medium", tint: w == nil ? "gray" : nil),
            ]
            if preset.slots.count <= 4 {      // 6 ช่อง: ตัดปุ่ม ⟳ ให้พอดีงบ component (คลิกช่องก็เปลี่ยนแอปได้)
                parts += [spacer(), plainButton("arrow.triangle.2.circlepath", "arr:cyc:\(i)", tint: "gray", size: 14)]
            }
            var r = hstack(parts, spacing: 6)
            r["id"] = "slot-\(i)"
            let menu: [J] = arrCands.prefix(10).map { c -> J in
                let name = NSRunningApplication(processIdentifier: c.pid)?.localizedName ?? "App"
                return ["title": oneLine(c.title.isEmpty ? name : "\(name) — \(c.title)", 38),   // DynamicLake จำกัดความยาว title
                        "systemImage": c.id == wid ? "checkmark" : "macwindow", "actionID": "arr:pick:\(i).\(c.id)"]
            }
            if !menu.isEmpty { r["contextMenu"] = menu }
            rows.append(r)
        }
        rows.append(hstack([
            arrCands.isEmpty
                ? text(T("หาหน้าต่างไม่เจอ · ", "No windows · ") + arrDiag, style: "compact", tint: "orange")
                : text(T("คลิกช่อง/⟳ = เปลี่ยนแอป · คลิกขวา = เลือกจากรายการ", "Click a slot to change app · right-click to pick"),
                       style: "compact", tint: "gray"),
            spacer(),
            pillButton(T("สลับตำแหน่ง", "Rotate"), "arr:rot", symbol: "arrow.left.arrow.right", tint: "gray"),
            pillButton(T("จัดเลย", "Arrange"), "arr:go", symbol: "rectangle.3.group", tint: "cyan"),
        ], spacing: 8))

        // 2) หน้าต่างที่ใช้อยู่
        let target = arrangeTargetApp()
        rows.append(text(T("หน้าต่างที่ใช้อยู่", "Current window") + (target.map { " · " + short($0.localizedName ?? "App", 24) } ?? ""),
                         style: "compact", weight: "semibold", tint: "cyan"))
        rows.append(tileRow(["left", "right", "top", "bottom", "tl", "tr", "bl", "br"].map(oneTile)))
        rows.append(tileRow(["l3", "c3", "r3", "l23", "r23", "chalf"].map(oneTile)))
        var sizeRow: [J] = [oneTile("max"), oneTile("almost"),
                            layoutTile("one-maxh", [LakeLava.U(0.36, 0, 0.28, 1)], action: "arr:one:maxh", tip: arrName("maxh")),
                            layoutTile("one-center", [LakeLava.U(0.25, 0.2, 0.5, 0.6)], action: "arr:one:center", tip: arrName("center")),
                            sym("arrow.down.right.and.arrow.up.left", size: 22, tint: "white", action: "arr:one:smaller", tip: arrName("smaller")),
                            sym("arrow.up.left.and.arrow.down.right", size: 22, tint: "white", action: "arr:one:larger", tip: arrName("larger")),
                            sym("rectangle.inset.filled", size: 22, tint: "white", action: "arr:one:fs", tip: arrName("fs")),
                            sym("arrow.uturn.backward.circle", size: 22, tint: "white", action: "arr:one:restore", tip: arrName("restore"))]
        if NSScreen.screens.count > 1 {
            sizeRow.append(sym("rectangle.lefthalf.inset.filled.arrow.left", size: 22, tint: "white", action: "arr:one:prev", tip: arrName("prev")))
            sizeRow.append(sym("rectangle.righthalf.inset.filled.arrow.right", size: 22, tint: "white", action: "arr:one:next", tip: arrName("next")))
        }
        rows.append(tileRow(sizeRow))

        // 3) ทุกหน้าต่างบนจอนี้ (อัตโนมัติ)
        rows.append(text(T("ทุกหน้าต่างบนจอนี้ (อัตโนมัติ)", "All windows on this screen (auto)"), style: "compact", weight: "semibold", tint: "cyan"))
        let quad = [LakeLava.U(0, 0, 0.5, 0.5), LakeLava.U(0.5, 0, 0.5, 0.5), LakeLava.U(0, 0.5, 0.5, 0.5), LakeLava.U(0.5, 0.5, 0.5, 0.5)]
        rows.append(tileRow([
            layoutTile("all-grid", quad, action: "arr:all:grid", tip: arrName("grid")),
            layoutTile("all-cols", [LakeLava.U(0, 0, 1.0 / 3, 1), LakeLava.U(1.0 / 3, 0, 1.0 / 3, 1), LakeLava.U(2.0 / 3, 0, 1.0 / 3, 1)],
                       action: "arr:all:cols", tip: arrName("cols")),
            layoutTile("all-rows", [LakeLava.U(0, 0, 1, 1.0 / 3), LakeLava.U(0, 1.0 / 3, 1, 1.0 / 3), LakeLava.U(0, 2.0 / 3, 1, 1.0 / 3)],
                       action: "arr:all:rows", tip: arrName("rows")),
            layoutTile("all-main", [LakeLava.U(0, 0, 0.6, 1), LakeLava.U(0.6, 0, 0.4, 0.34), LakeLava.U(0.6, 0.34, 0.4, 0.33), LakeLava.U(0.6, 0.67, 0.4, 0.33)],
                       action: "arr:all:main", tip: arrName("main")),
            layoutTile("all-cascade", [LakeLava.U(0.04, 0.05, 0.6, 0.6), LakeLava.U(0.2, 0.2, 0.6, 0.6), LakeLava.U(0.36, 0.35, 0.6, 0.6)],
                       action: "arr:all:cascade", tip: arrName("cascade"), overlap: true),
            layoutTile("all-max", [LakeLava.U(0, 0, 1, 1), LakeLava.U(0.12, 0.14, 0.88, 0.86)], action: "arr:all:maxall", tip: arrName("maxall"), overlap: true),
            layoutTile("all-center", [LakeLava.U(0.18, 0.12, 0.64, 0.76), LakeLava.U(0.3, 0.28, 0.4, 0.44)],
                       action: "arr:all:centerall", tip: arrName("centerall"), overlap: true),
            sym("eye.slash", size: 22, tint: "white", action: "arr:all:hide", tip: arrName("hide")),
            sym("eye", size: 22, tint: "white", action: "arr:all:show", tip: arrName("show")),
        ]))


        body.append(scroll(rows, spacing: 8))
        return body
    }

    // MARK: Rendering

    func scheduleRender() {
        guard !renderPending else { return }
        renderPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.renderPending = false
            self?.render()
        }
    }

    func tabBar() -> J {
        var items: [J] = tabs.map { t in
            sym(t.symbol, size: 22, tint: t.id == tab ? "cyan" : "gray", action: "tab:\(t.id)", tip: t.title)
        }
        items.append(spacer())
        let title = tab == "cal" ? monthTitle() : (tabs.first { $0.id == tab }?.title ?? "")
        items.append(text(title, weight: "semibold", tint: tab == "cal" ? "red" : nil))
        return hstack(items, spacing: 14)
    }

    func micBody() -> [J] {
        guard let dev = Audio.defaultInput else {
            return [text(T("ไม่พบไมโครโฟน", "No microphone found"), tint: "gray")]
        }
        let muted = isMuted(dev)
        var body: [J] = [
            hstack([
                sym(muted ? "mic.slash.circle.fill" : "mic.circle.fill", size: 52, tint: muted ? "red" : "green",
                    action: "mic:toggle", tip: muted ? T("เปิดไมค์", "Unmute") : T("ปิดไมค์", "Mute")),
                vstack([
                    text(muted ? T("ปิดไมค์อยู่", "Muted") : T("ไมค์เปิดอยู่", "Mic is on"), style: "large", weight: "bold",
                         tint: muted ? "red" : "green"),
                    text(oneLine(Audio.name(dev), 40), style: "compact", tint: "gray"),
                    text(T("คลิกไอคอนเพื่อสลับ · ปิดได้ทุกแอป", "Click the icon to toggle · works in every app"), style: "compact", tint: "gray"),
                ], spacing: 2),
                spacer(),
            ], spacing: 12),
        ]
        if Audio.canSetVolume(dev) {
            let v = Double(Audio.volume(dev) ?? 0)
            body.append(["type": "progress", "id": "mic-vol", "value": v, "draggable": true, "actionID": "mic:vol",
                         "leftText": T("เสียงเข้า", "Input"), "rightText": "\(Int(v * 100))%", "tint": muted ? "red" : "green"])
        }
        let devs = Audio.inputDevices()
        if devs.count > 1 {
            let rows: [J] = devs.prefix(8).map { d in
                hstack([
                    plainButton(d == dev ? "checkmark.circle.fill" : "circle", "mic:dev:\(d)", tint: d == dev ? "cyan" : "gray"),
                    text(oneLine(Audio.name(d), 50), style: "compact"),
                    spacer(),
                ], spacing: 6)
            }
            body.append(scroll(rows, spacing: 4))
        }
        return body
    }

    func closeBody() -> [J] {
        let apps = runningApps()
        let quitCount = apps.filter { !state.keepBundles.contains($0.bundleIdentifier ?? "") }.count
        var body: [J] = []
        if !AXIsProcessTrusted() {
            body.append(text(T("ต้องเปิดสิทธิ์ Accessibility ให้ DynamicLake จึงจะปิดแอปได้", "DynamicLake needs Accessibility to quit apps"),
                             style: "compact", tint: "orange"))
        }
        if confirmQuit {
            body.append(hstack([
                sym("exclamationmark.triangle.fill", size: 16, tint: "orange"),
                text(T("ปิด \(quitCount) แอป? งานที่ยังไม่บันทึกแอปจะถามก่อน", "Quit \(quitCount) apps? Apps will ask to save first"),
                     style: "compact", tint: "orange"),
                spacer(),
                pillButton(T("ยกเลิก", "Cancel"), "close:cancel", tint: "gray"),
                pillButton(T("ปิดเลย", "Quit"), "close:confirm", tint: "red", destructive: true),
            ], spacing: 8))
        } else {
            body.append(hstack([
                text(T("เปิดอยู่ \(apps.count) แอป · จะปิด \(quitCount)", "\(apps.count) open · \(quitCount) will quit"),
                     style: "compact", tint: "gray"),
                spacer(),
                pillButton(T("ปิดทั้งหมด", "Quit All"), "close:ask", symbol: "xmark.circle", tint: "red"),
            ], spacing: 8))
        }
        let shown = Array(apps.prefix(18))
        var rows: [J] = shown.map { app in
            let kept = state.keepBundles.contains(app.bundleIdentifier ?? "")
            var r = hstack([
                ["type": "image", "source": "inlineData", "mimeType": "image/png",
                 "base64Data": iconB64(app.bundleURL?.path, px: 32, cache: &iconCache), "size": 16],
                text(oneLine(app.localizedName ?? "App", 40), style: "compact", tint: kept ? "gray" : nil),
                spacer(),
                plainButton(kept ? "lock.fill" : "lock.open", "close:keep:\(app.processIdentifier)",
                            tint: kept ? "yellow" : "gray", size: 14),
                plainButton("xmark.circle", "close:one:\(app.processIdentifier)", tint: "gray", size: 14),
            ], spacing: 6)
            r["id"] = "app-\(app.processIdentifier)"
            r["contextMenu"] = [
                ["title": T("ปิดแอป", "Quit"), "systemImage": "xmark.circle", "actionID": "close:one:\(app.processIdentifier)"],
                ["title": T("บังคับปิด (งานไม่ถูกบันทึก)", "Force Quit (unsaved work is lost)"), "systemImage": "bolt.fill",
                 "actionID": "close:force:\(app.processIdentifier)", "role": "destructive"],
            ]
            return r
        }
        if apps.count > shown.count { rows.append(text(T("+ อีก \(apps.count - shown.count) แอป", "+ \(apps.count - shown.count) more"), style: "compact", tint: "gray")) }
        if apps.isEmpty { rows.append(emptyState("checkmark.circle", T("ไม่มีแอปเปิดอยู่", "No apps open"))) }
        body.append(scroll(rows, spacing: 4))
        return body
    }

    func confirmRow(_ message: String, ok: String, cancel: String) -> J {
        hstack([
            sym("exclamationmark.triangle.fill", size: 16, tint: "orange"),
            text(message, style: "compact", tint: "orange"),
            spacer(),
            pillButton(T("ยกเลิก", "Cancel"), cancel, tint: "gray"),
            pillButton(T("ลบทั้งหมด", "Delete All"), ok, tint: "red", destructive: true),
        ], spacing: 8)
    }

    func notesBody() -> [J] {
        var body: [J] = [
            confirmClear == "notes"
            ? confirmRow(T("ลบโน้ตทั้งหมด \(state.notes.count) รายการ? (รวมที่ปักหมุด)", "Delete all \(state.notes.count) notes? (pinned too)"),
                         ok: "note:clearok", cancel: "note:clearno")
            : hstack([
                text(T("\(state.notes.count) โน้ต", "\(state.notes.count) notes"), style: "compact", tint: "gray"),
                plainButton("trash", "note:clear"),
                spacer(),
                pillButton(T("จาก Clipboard", "From Clipboard"), "note:clip", symbol: "doc.on.clipboard", tint: "gray"),
                pillButton(T("โน้ตใหม่", "New Note"), "note:new", symbol: "square.and.pencil", tint: "yellow"),
            ], spacing: 8),
        ]
        let notes = sortedNotes
        var rows: [J] = notes.prefix(20).map { n in
            var r = hstack([
                sym(n.pinned ? "pin.fill" : "note.text", size: 16, tint: "yellow", action: "note:copy:\(n.id)", tip: T("คัดลอก", "Copy")),
                text(oneLine(n.text, 70), weight: "medium"),
                spacer(),
                text(ago(n.date), style: "compact", tint: "gray"),
                copyButton("note-\(n.id)", "note:copy:\(n.id)"),
            ], spacing: 6)
            r["id"] = "note-\(n.id)"
            r["contextMenu"] = [
                ["title": T("คัดลอก", "Copy"), "systemImage": "doc.on.doc", "actionID": "note:copy:\(n.id)"],
                ["title": T("แก้ไข", "Edit"), "systemImage": "pencil", "actionID": "note:edit:\(n.id)"],
                ["title": n.pinned ? T("เลิกปักหมุด", "Unpin") : T("ปักหมุด", "Pin"),
                 "systemImage": n.pinned ? "pin.slash" : "pin", "actionID": "note:pin:\(n.id)"],
                ["title": T("ลบ", "Delete"), "systemImage": "trash", "actionID": "note:del:\(n.id)", "role": "destructive"],
            ]
            r["drag"] = ["text": String(n.text.prefix(20_000))]
            return r
        }
        if notes.isEmpty {
            rows.append(emptyState("note.text", T("ยังไม่มีโน้ต — กด \"โน้ตใหม่\" เพื่อพิมพ์", "No notes yet — press \"New Note\" to type one")))
        }
        body.append(scroll(rows, spacing: 5))
        return body
    }

    func translateBody() -> [J] {
        var body: [J] = [
            confirmClear == "tr"
            ? confirmRow(T("ลบประวัติแปลทั้งหมด \(state.translations.count) รายการ?", "Delete all \(state.translations.count) translations?"),
                         ok: "tr:clearok", cancel: "tr:clearno")
            : hstack([
                text(T("ไทย ⇄ อังกฤษ", "Thai ⇄ English"), style: "compact", tint: "gray"),
                plainButton("trash", "tr:clear"),
                spacer(),
                pillButton(T("แปล Clipboard", "Translate Clipboard"), "tr:clip", symbol: "doc.on.clipboard", tint: "gray"),
                pillButton(T("พิมพ์…", "Type…"), "tr:type", symbol: "keyboard", tint: "cyan"),
            ], spacing: 8),
        ]
        var rows: [J] = []
        if translating {
            rows.append(["type": "progress", "tint": "cyan"])
        }
        if let e = trError { rows.append(text(e, style: "compact", tint: "orange")) }
        if let latest = state.translations.first {
            var block: [J] = [text(latest.target == "en" ? T("ไทย → อังกฤษ", "Thai → English") : T("→ ไทย", "→ Thai"),
                                   style: "compact", weight: "semibold", tint: "cyan")]
            block += wrap(latest.result, width: 52, maxLines: 6).map { text($0, weight: "medium") }
            block += wrap(latest.source, width: 70, maxLines: 2).map { text($0, style: "compact", tint: "gray") }
            block.append(hstack([
                copiedKey == "tr-0"
                    ? pillButton(T("คัดลอกแล้ว", "Copied"), "tr:copy:0", symbol: "checkmark", tint: "green")
                    : pillButton(T("คัดลอกคำแปล", "Copy Result"), "tr:copy:0", symbol: "doc.on.doc", tint: "cyan"),
                copiedKey == "trsrc-0"
                    ? pillButton(T("คัดลอกแล้ว", "Copied"), "tr:src:0", symbol: "checkmark", tint: "green")
                    : pillButton(T("คัดลอกต้นฉบับ", "Copy Source"), "tr:src:0", tint: "gray"),
            ], spacing: 8))
            var v = vstack(block, spacing: 3)
            v["drag"] = ["text": latest.result]
            rows.append(v)
            for (i, t) in state.translations.enumerated().dropFirst().prefix(10) {
                var r = hstack([
                    sym("arrow.turn.down.right", size: 12, tint: "gray"),
                    text(oneLine(t.result, 60), style: "compact"),
                    spacer(),
                    copyButton("tr-\(i)", "tr:copy:\(i)"),
                ], spacing: 6)
                r["id"] = "tr-\(i)"
                r["contextMenu"] = [
                    ["title": T("คัดลอกคำแปล", "Copy Result"), "systemImage": "doc.on.doc", "actionID": "tr:copy:\(i)"],
                    ["title": T("คัดลอกต้นฉบับ", "Copy Source"), "systemImage": "text.quote", "actionID": "tr:src:\(i)"],
                    ["title": T("ล้างประวัติ", "Clear History"), "systemImage": "trash", "actionID": "tr:clear", "role": "destructive"],
                ]
                rows.append(r)
            }
        } else if !translating {
            rows.append(emptyState("character.bubble", T("คัดลอกข้อความแล้วกด \"แปล Clipboard\" หรือกด \"พิมพ์…\"",
                                                         "Copy text and press \"Translate Clipboard\", or press \"Type…\"")))
        }
        body.append(scroll(rows, spacing: 6))
        return body
    }

    func shotBody() -> [J] {
        func tile(_ symbol: String, _ label: String, _ action: String, tint: String = "white") -> J {
            vstack([sym(symbol, size: 46, tint: tint, action: action, tip: label),
                    text(label, style: "compact", weight: "medium", tint: "gray")], spacing: 2, alignment: "center")
        }
        // ช่องว่างยืดหยุ่นที่ขอบทั้งสองข้างและระหว่างปุ่ม → 4 ปุ่มกระจายเท่ากันและอยู่กึ่งกลาง
        let row1 = hstack([
            spacer(),
            tile("rectangle.dashed", T("เฉพาะส่วน", "Area"), "shot:area", tint: "cyan"), spacer(),
            tile("display", T("ทั้งจอ", "Fullscreen"), "shot:full", tint: "cyan"), spacer(),
            tile("macwindow", T("หน้าต่าง", "Window"), "shot:window"), spacer(),
            tile("arrow.counterclockwise.circle", T("ส่วนเดิม", "Previous"), "shot:prev"),
            spacer(),
        ], spacing: 0)
        let row2 = hstack([
            spacer(),
            tile("qrcode.viewfinder", T("สแกน QR", "Scan QR"), "shot:qr", tint: "green"), spacer(),
            tile("text.viewfinder", T("ดึงข้อความ", "OCR Text"), "shot:ocr", tint: "yellow"), spacer(),
            tile("arrow.up.and.down.text.horizontal", T("เลื่อนยาว", "Scrolling"), "shot:scroll"), spacer(),
            tile("record.circle", T("อัดจอ", "Record"), "shot:record", tint: "red"),
            spacer(),
        ], spacing: 0)
        var body: [J] = [row1, spacer(4), row2]
        if !cleanShotInstalled {
            body.append(text(T("ไม่พบ CleanShot X — ใช้ได้แค่สแกน QR", "CleanShot X not found — only QR scan works"),
                             style: "compact", tint: "orange"))
        }
        if let q = qrResult {
            var r: [J] = [sym("qrcode", size: 14, tint: "green"), text(oneLine(q, 50), style: "compact"), spacer(),
                          copyButton("qr", "qr:copy")]
            if let u = URL(string: q), u.scheme != nil { r.append(plainButton("safari", "qr:open", tint: "cyan", size: 14)) }
            body.append(hstack(r, spacing: 6))
        }
        return body
    }

    func glance() -> J {
        let dev = Audio.defaultInput
        let muted = dev.map(isMuted) ?? false
        return [
            "hideHeader": true,
            "content": [
                hstack([
                    sym(muted ? "mic.slash.circle.fill" : "mic.circle.fill", size: 30, tint: muted ? "red" : "green",
                        action: "mic:toggle", tip: muted ? T("เปิดไมค์", "Unmute") : T("ปิดไมค์", "Mute")),
                    text(muted ? T("ปิดไมค์อยู่", "Muted") : T("ไมค์เปิด", "Mic on"), weight: "semibold", tint: muted ? "red" : nil),
                    spacer(),
                ], spacing: 8),
                hstack([
                    plainButton("rectangle.dashed", "shot:area", tint: "cyan", size: 20),
                    plainButton("display", "shot:full", tint: "cyan", size: 20),
                    plainButton("qrcode.viewfinder", "shot:qr", tint: "green", size: 20),
                    plainButton("text.viewfinder", "shot:ocr", tint: "yellow", size: 20),
                ], spacing: 14),
                hstack([
                    plainButton("square.and.pencil", "note:new", tint: "yellow", size: 20),
                    plainButton("character.bubble", "tr:clip", tint: "cyan", size: 20),
                    plainButton("keyboard", "tr:type", tint: "cyan", size: 20),
                ], spacing: 14),
                hstack([
                    plainButton("rectangle.lefthalf.filled", "arr:one:left", tint: "cyan", size: 20),
                    plainButton("rectangle.righthalf.filled", "arr:one:right", tint: "cyan", size: 20),
                    plainButton("rectangle.fill", "arr:one:max", tint: "cyan", size: 20),
                    plainButton("square.grid.2x2", "arr:all:grid", tint: "cyan", size: 20),
                ], spacing: 14),
            ],
        ]
    }

    func bodyFor(_ t: String, maxEv: Int, smallIcons: Bool) -> [J] {
        switch t {
        case "win":   return winBody(smallIcons: smallIcons)
        case "arr":   return arrBody(compact: smallIcons)
        case "paste": return pasteBody()
        case "cal":   return calBody(maxEv: maxEv)
        case "close": return closeBody()
        case "notes": return notesBody()
        case "tr":    return translateBody()
        case "shot":  return shotBody()
        default:      return micBody()
        }
    }

    func render() {
        lakeSeq += 1
        guard hasLayout else {
            link.send(["schemaVersion": 1, "requestID": "lake-\(lakeSeq)", "type": "lake",
                       "lake": ["title": text("LakeLava"), "subtitle": text("Update DynamicLake to use this plugin")]])
            return
        }
        if tab == "win" { sendWinAssets() }
        func build(_ maxEv: Int, _ small: Bool) -> (J, Int, Int) {
            let content = [tabBar()] + bodyFor(tab, maxEv: maxEv, smallIcons: small)
            let cmd: J = ["schemaVersion": 1, "requestID": "lake-\(lakeSeq)", "type": "lake",
                          "lake": ["hideHeader": true, "content": Array(content.prefix(16)), "glance": glance()]]
            let bytes = (try? JSONSerialization.data(withJSONObject: cmd))?.count ?? 0
            return (cmd, countComponents(content), bytes)
        }
        var me = maxEvents
        var (cmd, n, bytes) = build(me, false)
        while tab == "cal" && n > 150 && me > 2 {          // งบ component ≤ 160
            me -= 1
            (cmd, n, bytes) = build(me, false)
        }
        if tab == "win" && bytes > 240_000 { (cmd, n, bytes) = build(me, true) }   // message ≤ 256 KB
        if tab == "arr" && n > 158 { (cmd, n, bytes) = build(me, true) }          // งบ component ≤ 160
        if lakeSeq <= 2 || n > 160 || bytes > 250_000 || tab == "arr" { log("lake tab=\(tab) bytes=\(bytes) components=\(n)") }
        link.send(cmd)
    }
}

// MARK: - main

guard let sockPath = ProcessInfo.processInfo.environment["DYNAMICLAKE_JSON_SOCKET"] else {
    log("DYNAMICLAKE_JSON_SOCKET is missing — launch the plugin from DynamicLake.")
    exit(1)
}
guard let link = Link(path: sockPath) else {
    log("Cannot connect to \(sockPath)")
    exit(1)
}
let plugin = LakeLava(link: link)
plugin.start()
RunLoop.main.run()
