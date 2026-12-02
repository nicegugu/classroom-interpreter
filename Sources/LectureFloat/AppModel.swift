import AppKit
import Foundation
import LectureCore

enum DisplayMode: String, CaseIterable {
    case card, subtitle, chineseOnly

    var title: String {
        switch self {
        case .card: "双语卡片"
        case .subtitle: "字幕条"
        case .chineseOnly: "只显示中文"
        }
    }
    var next: DisplayMode { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
}

/// Everything the overlay and the menu show, plus start/stop of a recording session.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable { case idle, starting(String), recording, stopping }

    struct Line: Identifiable, Equatable {
        let id: Int
        let start: Double
        let en: String
        var zh: String?
        var done: Bool          // translation finished (or skipped)
        let filler: Bool
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lines: [Line] = []
    @Published private(set) var partial = ""
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var level: Double = 0
    @Published private(set) var banner: String?
    @Published private(set) var lastRecord: URL?
    @Published var locked = false
    @Published var hovering = false     // mouse over the overlay → show its toolbar
    @Published var showHelp = false     // shortcuts / buttons card over the overlay
    var openTermsWindow: (() -> Void)?  // set by AppDelegate
    /// Card view keeps scrolling to the newest line until the user scrolls up; scrolling back to the bottom resumes it.
    @Published var followLive = true
    var scrolledToBottom = true         // updated on every scroll; not @Published to avoid re-render loops
    static var debugScroll = false      // --snapshot prints scroll geometry changes

    // Persisted preferences
    @Published var mode: DisplayMode { didSet { defaults.set(mode.rawValue, forKey: "mode") } }
    @Published var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }
    @Published var bgOpacity: Double { didSet { defaults.set(bgOpacity, forKey: "bgOpacity") } }
    @Published var showEnglish: Bool { didSet { defaults.set(showEnglish, forKey: "showEnglish") } }
    @Published var courseID: String { didSet { defaults.set(courseID, forKey: "course") } }
    @Published var hideFromCapture: Bool { didSet { defaults.set(hideFromCapture, forKey: "hideFromCapture") } }
    /// Audio source: microphone (in-person lecture) or what the Mac is playing (online lecture / recording).
    @Published var useSystemAudio: Bool { didSet { defaults.set(useSystemAudio, forKey: "systemAudio") } }
    @Published var autoGain: Bool { didSet { defaults.set(autoGain, forKey: "autoGain") } }
    /// Speech recognizer: "speech" = Apple on-device (fast, light), "whisper" = local Whisper (more accurate, ~1 GB).
    @Published var engine: String { didSet { defaults.set(engine, forKey: "engine") } }
    var engineName: String { engine == "whisper" ? "Whisper" : "系统识别" }

    private let defaults = UserDefaults.standard
    private var session: Session?
    private var mic: AudioCapture?
    private var quietSince: Double?            // speech level stayed low since (elapsed seconds)
    private var warnedQuiet = false
    private var eventCont: AsyncStream<SessionEvent>.Continuation?
    private var ticker: Task<Void, Never>?
    private var noSleep: NSObjectProtocol?     // keeps the Mac awake while recording (no keyboard use during a lecture)

    init() {
        mode = DisplayMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .card
        fontSize = defaults.object(forKey: "fontSize") as? Double ?? 20
        bgOpacity = defaults.object(forKey: "bgOpacity") as? Double ?? 0.6
        showEnglish = defaults.object(forKey: "showEnglish") as? Bool ?? true
        courseID = defaults.string(forKey: "course") ?? ""
        hideFromCapture = defaults.bool(forKey: "hideFromCapture")
        useSystemAudio = defaults.bool(forKey: "systemAudio")
        autoGain = defaults.object(forKey: "autoGain") as? Bool ?? true
        engine = defaults.string(forKey: "engine") ?? "speech"
    }

    var isRecording: Bool { phase == .recording }
    var isBusy: Bool { if case .starting = phase { return true }; return phase == .stopping }
    var course: Course { Paths.courses().first { $0.id == courseID } ?? Paths.general }

    /// Lines worth showing (no "Okay?" / "Yeah.").
    var visibleLines: [Line] { lines.filter { !$0.filler } }

    // MARK: Recording

    func toggleRecording() {
        switch phase {
        case .idle: Task { await start() }
        case .recording: Task { await stop() }
        default: break
        }
    }

    func start() async {
        guard phase == .idle else { return }
        lines = []
        followLive = true
        partial = ""
        elapsed = 0
        banner = nil
        var newSession: Session?
        do {
            if !useSystemAudio {
                phase = .starting("请求麦克风权限…")
                try await MicCapture.ensurePermission()
            }
            quietSince = nil
            warnedQuiet = false

            var o = RunOptions()
            o.translate = true
            phase = .starting("连接本地翻译模型…")
            if !(await Self.ensureOllama()) {
                o.translate = false
                showBanner("没连上 Ollama，本次只显示英文")
            }
            if engine == "whisper" {
                if WhisperServer.isInstalled {
                    o.engine = "whisper"
                    phase = .starting("启动 Whisper…")
                } else {
                    showBanner("没找到 Whisper（whisper-cpp 或模型），本次改用系统识别", seconds: 8)
                }
            }
            o.glossaries = Paths.glossaries(for: courseID)
            o.corrections = Paths.corrections(for: courseID)
            o.outDir = Paths.records.path
            let tag = (courseID.isEmpty ? "通用" : courseID) + "_" + timestampTag()

            phase = .starting(o.translate ? "加载识别和翻译模型…" : "加载识别模型…")
            let (stream, cont) = AsyncStream<SessionEvent>.makeStream()
            eventCont = cont
            Task { [weak self] in for await e in stream { self?.apply(e) } }
            let s = try await Session(o, tag: tag) { cont.yield($0) }
            newSession = s
            try await s.begin()
            let m: AudioCapture
            if useSystemAudio {
                m = SystemAudioCapture()
            } else {
                let mc = MicCapture()
                mc.autoGain = autoGain
                m = mc
            }
            try m.start(feeding: s, recordingBase: Paths.records.appendingPathComponent(tag).path, voiceProcessing: false)
            session = s
            mic = m
            if useSystemAudio { showBanner("正在转录电脑播放的声音", seconds: 4) }
            noSleep = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "正在录课")
            phase = .recording
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, let s = self.session, let m = self.mic else { return }
                    self.elapsed = s.wall()
                    self.level = m.meter.level
                    self.checkQuiet(m)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch {
            if let s = newSession { _ = try? await s.end(audioSeconds: 0) }
            WhisperServer.shared.stop()
            eventCont?.finish()
            phase = .idle
            showBanner("启动失败：\(error)", seconds: 12)
        }
    }

    func stop() async {
        guard phase == .recording, let s = session, let m = mic else { return }
        phase = .stopping
        ticker?.cancel()
        let seconds = m.stop()
        do {
            let report = try await s.end(audioSeconds: seconds, notes: ["录音文件 → \(m.recordingPath)"])
            let url = URL(fileURLWithPath: report.markdownPath)
            lastRecord = url
            showBanner("已保存「\(url.deletingPathExtension().lastPathComponent)」", seconds: 10)
        } catch {
            showBanner("保存失败：\(error)", seconds: 12)
        }
        eventCont?.finish()
        if let noSleep { ProcessInfo.processInfo.endActivity(noSleep) }
        noSleep = nil
        session = nil
        mic = nil
        partial = ""
        phase = .idle
    }

    /// Microphone only: if the lecturer has sounded quiet for 30 s straight, suggest fixing the pickup once.
    private func checkQuiet(_ m: AudioCapture) {
        guard !useSystemAudio, !warnedQuiet else { return }
        let speech = m.gain.state.speechDB
        if speech < -42 {
            if quietSince == nil { quietSince = elapsed }
            if let t = quietSince, elapsed - t > 30 {
                warnedQuiet = true
                showBanner("收音偏小：坐近讲台、把电脑放近一点，或用外接麦克风，识别会准很多", seconds: 12)
            }
        } else {
            quietSince = nil
        }
    }

    private func apply(_ e: SessionEvent) {
        switch e {
        case .partial(let t):
            partial = t
        case .final:
            break
        case .sentence(let id, let start, let en, let filler):
            lines.append(Line(id: id, start: start, en: en, zh: nil, done: filler, filler: filler))
            if lines.count > 300 { lines.removeFirst(lines.count - 300) }
        case .translation(let id, let zh, _, _):
            if let i = lines.lastIndex(where: { $0.id == id }) {
                lines[i].zh = zh
                lines[i].done = true
            }
        }
    }

    // MARK: Quit

    private var quitArmed = false

    /// Quit button on the overlay. Quits right away, except mid-lecture: then the first click only asks for a second
    /// one (a stray click shouldn't end the recording).
    func requestQuit() {
        if isRecording && !quitArmed {
            quitArmed = true
            showBanner("正在录音：4 秒内再点一次 ⏻ 就停止、保存并退出", seconds: 4)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.quitArmed = false
            }
            return
        }
        Task { await quitAndReveal() }
    }

    /// Stop and save (if recording), show the latest record in Finder, then quit.
    func quitAndReveal() async {
        if isRecording { await stop() }
        while phase == .stopping { try? await Task.sleep(for: .milliseconds(100)) }   // a save already in progress
        revealLatestRecord()
        NSApp.terminate(nil)
    }

    /// Finder window on the Records folder with the newest bilingual record (.md) selected.
    func revealLatestRecord() {
        let fm = FileManager.default
        let mds = ((try? fm.contentsOfDirectory(at: Paths.records, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == "md" }
        let newest = lastRecord ?? mds.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        if let newest, fm.fileExists(atPath: newest.path) {
            NSWorkspace.shared.activateFileViewerSelecting([newest])
        } else {
            NSWorkspace.shared.open(Paths.records)      // nothing recorded yet: just open the folder
        }
    }

    func showBanner(_ text: String, seconds: Double = 6) {
        banner = text
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if self?.banner == text { self?.banner = nil }
        }
    }

    // MARK: Files

    func openLastRecord() { if let lastRecord { NSWorkspace.shared.open(lastRecord) } }
    func openRecordsFolder() { NSWorkspace.shared.open(Paths.records) }
    func openTermsFolder() { NSWorkspace.shared.open(Paths.terms) }

    // MARK: Ollama

    static func ollamaUp() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/version")!)
        req.timeoutInterval = 1.5
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    /// Start the Ollama app if it isn't running (it serves on localhost; nothing leaves the machine).
    static func ensureOllama() async -> Bool {
        if await ollamaUp() { return true }
        let app = URL(fileURLWithPath: "/Applications/Ollama.app")
        guard FileManager.default.fileExists(atPath: app.path) else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: config)
        for _ in 0..<30 {
            try? await Task.sleep(for: .seconds(1))
            if await ollamaUp() { return true }
        }
        return false
    }

    // MARK: Preview data (for --snapshot)

    func loadSample(partial p: String, extra: Int = 0) {
        let older = (0..<extra).map { i in
            Line(id: 100 + i, start: Double(i * 20), en: "Earlier sentence number \(i + 1) about graph projections and PageRank.",
                 zh: "第 \(i + 1) 句较早的内容，讲的是图投影和 PageRank。", done: true, filler: false)
        }
        lines = older + [
            Line(id: 1, start: 350, en: "Run an experiment in practice using Neo4j.", zh: "在实践中用 Neo4j 运行一个实验。", done: true, filler: false),
            Line(id: 2, start: 354, en: "Neo4j is a platform with a large set of libraries, one of these is Graph Data Science.", zh: "Neo4j 是一个有很多库的平台，其中之一就是图数据科学。", done: true, filler: false),
            Line(id: 3, start: 360, en: "Okay?", zh: nil, done: true, filler: true),
            Line(id: 4, start: 382, en: "So the other half is you already have the Cypher queries that we gave last time.", zh: nil, done: false, filler: false),
        ]
        partial = p
        phase = .recording
        elapsed = 1234
        level = 0.55
    }
}
