// LectureProbe — command-line probe for the lecture translator (same pipeline as the app).
//
//   LectureProbe check                 系统识别模型状态
//   LectureProbe live [选项]            麦克风实时识别 + 翻译，Ctrl-C 结束；同时保存录音
//   LectureProbe run <音频> [选项]      按真实语速回放音频文件（wav/m4a/mp3/caf…）
//
// 选项：--no-translate / --translate · --duration 秒 · --vp（系统降噪/回声消除）· --no-fast
//       --glossary a.tsv,b.tsv · --corrections a.tsv,b.tsv · --no-correct
//       --engine dictation · --no-context · --custom-lm · --model 名称
//       --no-realtime · --out 目录 · --tag 名称

import Foundation
@preconcurrency import AVFoundation
import Speech
import LectureCore

// MARK: - check / install

func check() async {
    print("SpeechTranscriber.isAvailable =", SpeechTranscriber.isAvailable)
    let supported = await SpeechTranscriber.supportedLocales
    let installed = await SpeechTranscriber.installedLocales
    print("supported locales:", supported.count, " en-US supported:", supported.contains { $0.identifier(.bcp47) == "en-US" })
    print("installed locales:", installed.map { $0.identifier(.bcp47) })
    let t = SpeechTranscriber(locale: enUS, preset: .progressiveTranscription)
    print("en-US asset status:", await AssetInventory.status(forModules: [t]))
    print("DictationTranscriber installed:", await DictationTranscriber.installedLocales.map { $0.identifier(.bcp47) })
    print("microphone permission:", AVCaptureDevice.authorizationStatus(for: .audio).rawValue, "(0 未询问 1 受限 2 拒绝 3 允许)")
    print("default input:", AVCaptureDevice.default(for: .audio)?.localizedName ?? "无")
}

func install() async throws {
    let t = SpeechTranscriber(locale: enUS, preset: .progressiveTranscription)
    guard let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) else {
        print("nothing to install — already installed"); return
    }
    print("downloading on-device en-US speech model (system managed)…")
    try await req.downloadAndInstall()
    print("installed:", await AssetInventory.status(forModules: [t]))
}

// MARK: - run (audio file, real-time paced)

func runFile(_ o: RunOptions) async throws {
    let display = Display()
    let tag = o.tag.isEmpty ? URL(fileURLWithPath: o.audio).deletingPathExtension().lastPathComponent + "_\(o.engine)" + (o.customLM ? "_lm" : "") + (o.useContext ? "_ctx" : "_noctx") : o.tag
    let (session, drain) = try await makeSession(o, tag: tag, display: display)
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: o.audio))
    let srcFormat = file.processingFormat
    let audioSeconds = Double(file.length) / srcFormat.sampleRate
    let chunkFrames = AVAudioFrameCount(srcFormat.sampleRate * 0.1)

    let gain = AutoGain()
    try await session.begin()
    var framesSent: AVAudioFramePosition = 0
    while file.framePosition < file.length {
        guard let buf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkFrames) else { break }
        try file.read(into: buf, frameCount: chunkFrames)
        if buf.frameLength == 0 { break }
        session.feed(o.autoGain ? gain.process(buf) : buf)
        framesSent += AVAudioFramePosition(buf.frameLength)
        if o.realtime {
            let ahead = Double(framesSent) / srcFormat.sampleRate - session.wall()
            if ahead > 0 { try await Task.sleep(for: .seconds(ahead)) }
        }
    }
    let report = try await session.end(audioSeconds: audioSeconds)
    await drain()
    await display.line("")
    for l in report.lines { await display.line(l) }
}

// MARK: - live (microphone)

func live(_ o: RunOptions) async throws {
    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        print("第一次使用需要麦克风权限，请在弹出的系统对话框里点「允许」…")
    }
    try await MicCapture.ensurePermission()

    let display = Display()
    let tag = o.tag.isEmpty ? "live_" + timestampTag() : o.tag
    print("正在加载识别模型和翻译模型…")
    let (session, drain) = try await makeSession(o, tag: tag, display: display)
    let mic: AudioCapture
    if o.systemAudio {
        mic = SystemAudioCapture()
    } else {
        let m = MicCapture()
        m.autoGain = o.autoGain
        mic = m
    }

    try await session.begin()
    try mic.start(feeding: session, recordingBase: "\(o.outDir)/\(tag)", voiceProcessing: o.voiceProcessing)
    await display.line(bold("🎙 \(mic.deviceName)") + dim(" · \(Int(mic.sampleRate)) Hz · 降噪 \(o.voiceProcessing ? "开" : "关") · 翻译 \(o.translate ? "开" : "关")"))
    await display.line(dim("开始录音。灰色行是正在识别的临时文字；按 Ctrl-C 结束并保存。"))

    // Stop on Ctrl-C (second Ctrl-C quits immediately) or after --duration.
    let (stopStream, stopCont) = AsyncStream<Void>.makeStream()
    signal(SIGINT, SIG_IGN)
    let presses = Counter()
    let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    sig.setEventHandler {
        presses.add(1)
        if presses.value > 1 { exit(130) }
        stopCont.yield()
    }
    sig.resume()
    if let d = o.duration { Task { try? await Task.sleep(for: .seconds(d)); stopCont.yield() } }
    let ticker = Task {
        while !Task.isCancelled {
            await display.setHeader("⏺ \(clockString(session.wall())) \(mic.meter.bar)")
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    for await _ in stopStream { break }
    ticker.cancel()
    let seconds = mic.stop()
    await display.setHeader("")
    await display.line(dim("⏹ 已停止录音，正在收尾…（再按一次 Ctrl-C 直接退出）"))
    let report = try await session.end(audioSeconds: seconds, notes: ["录音文件 → \(mic.recordingPath)（可用 run 命令重放分析）"])
    await drain()
    await display.line("")
    for l in report.lines { await display.line(l) }
}

// MARK: - Entry

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    print("usage: LectureProbe check | install | live [选项] | run <音频> [选项]")
    exit(1)
}
args.removeFirst()

func list(_ s: String?) -> [String] { (s ?? "").split(separator: ",").map(String.init) }

var o = RunOptions()
if cmd == "live" { o.translate = true }
var it = args.makeIterator()
while let a = it.next() {
    switch a {
    case "--engine": o.engine = it.next() ?? o.engine
    case "--custom-lm": o.customLM = true
    case "--glossary": o.glossaries = list(it.next())
    case "--corrections": o.corrections = list(it.next())
    case "--no-correct": o.corrections = []
    case "--no-context": o.useContext = false
    case "--translate": o.translate = true
    case "--no-translate": o.translate = false
    case "--model": o.model = it.next() ?? o.model
    case "--fast": o.fast = true
    case "--no-fast": o.fast = false
    case "--no-realtime": o.realtime = false
    case "--out": o.outDir = it.next() ?? o.outDir
    case "--tag": o.tag = it.next() ?? o.tag
    case "--duration": o.duration = Double(it.next() ?? "")
    case "--vp": o.voiceProcessing = true
    case "--no-agc": o.autoGain = false
    case "--system": o.systemAudio = true
    default: o.audio = a
    }
}

do {
    switch cmd {
    case "check": await check()
    case "install": try await install()
    case "live": try await live(o)
    case "run":
        guard !o.audio.isEmpty else { throw ProbeError("缺少音频文件路径") }
        try await runFile(o)
    case "selftest-record":
        // Re-encode an audio file through the same recording path the mic uses (no mic needed).
        let src = try AVAudioFile(forReading: URL(fileURLWithPath: o.audio))
        let (rec, path) = try openRecording(base: "\(o.outDir)/selftest", format: src.processingFormat)
        while src.framePosition < src.length {
            let buf = AVAudioPCMBuffer(pcmFormat: src.processingFormat, frameCapacity: 4096)!
            try src.read(into: buf, frameCount: 4096)
            if buf.frameLength == 0 { break }
            try rec.write(from: buf)
        }
        rec.close()
        print("wrote", path)
    default: throw ProbeError("未知命令 \(cmd)")
    }
} catch {
    elog("错误：\(error)")
    exit(1)
}
