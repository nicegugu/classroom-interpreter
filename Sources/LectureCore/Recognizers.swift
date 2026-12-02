import Foundation
@preconcurrency import AVFoundation
import Speech

/// Speech-to-text engine: audio buffers in, partial / final English results out.
protocol Recognizer: AnyObject, Sendable {
    var results: AsyncThrowingStream<ASRResult, Error> { get }
    func start() async throws
    /// Any PCM format. Called from one thread at a time (the audio thread).
    func feed(_ buf: AVAudioPCMBuffer)
    /// No more audio: emit what's left, then end `results`.
    func finish() async throws
}

// MARK: - Apple on-device recognizer (SpeechAnalyzer)

final class AppleRecognizer: Recognizer, @unchecked Sendable {
    let results: AsyncThrowingStream<ASRResult, Error>
    private let analyzer: SpeechAnalyzer
    private let converter: AnalyzerInputConverter
    private let inputStream: AsyncStream<AnalyzerInput>
    private let inputCont: AsyncStream<AnalyzerInput>.Continuation

    init(_ o: RunOptions, glossary: Glossary) async throws {
        var lm: SFSpeechLanguageModel.Configuration? = nil
        if o.customLM { lm = try await buildCustomLM(terms: glossary.terms, dir: "\(o.outDir)/customlm") }
        let (module, results) = makeRecognizer(engine: o.engine, fast: o.fast, customLM: lm)
        let analyzer = SpeechAnalyzer(modules: [module], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        if o.useContext {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = glossary.terms
            try await analyzer.setContext(ctx)
        }
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        try await analyzer.prepareToAnalyze(in: format)
        converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])
        self.analyzer = analyzer
        self.results = results
        (inputStream, inputCont) = AsyncStream<AnalyzerInput>.makeStream()
    }

    func start() async throws { try await analyzer.start(inputSequence: inputStream) }

    func feed(_ buf: AVAudioPCMBuffer) {
        do { for input in try converter.convert(buf, at: nil) { inputCont.yield(input) } }
        catch { elog("audio convert error: \(error)") }
    }

    func finish() async throws {
        if let rest = try? converter.flush() { for input in rest { inputCont.yield(input) } }
        inputCont.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    }
}

// MARK: - Whisper (local whisper.cpp server)

/// Keeps one `whisper-server` running on 127.0.0.1 (model loaded once). Nothing leaves the machine.
/// Only runs while a Whisper session needs it (~1 GB of memory), so call `stop()` when the session ends.
public final class WhisperServer: @unchecked Sendable {
    public static let shared = WhisperServer()
    private let lock = NSLock()
    public static let port = 8178
    public static var modelPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LectureFloat/models/ggml-large-v3-turbo-q5_0.bin").path
    }
    static let binaryCandidates = ["/opt/homebrew/bin/whisper-server", "/usr/local/bin/whisper-server"]
    static let audioContext = "1024"                // ~20 s window: best accuracy in tests, no repeats; "0" = full 30 s
    private var process: Process?

    public static var isInstalled: Bool {
        binaryCandidates.contains { FileManager.default.isExecutableFile(atPath: $0) } && FileManager.default.fileExists(atPath: modelPath)
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(Self.port)")! }

    private func isUp() async -> Bool {
        var req = URLRequest(url: baseURL)
        req.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: req)) != nil
    }

    public func ensureRunning() async throws {
        if await isUp() { return }
        guard let bin = Self.binaryCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw ProbeError("没找到 whisper-server。请在终端运行 brew install whisper-cpp 后重试，或在菜单里换回「系统识别」。")
        }
        guard FileManager.default.fileExists(atPath: Self.modelPath) else {
            throw ProbeError("没找到 Whisper 模型：\(Self.modelPath)。请在菜单里换回「系统识别」。")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        // -mc 0: don't condition on previous text (stops repetition loops); -sns: drop non-speech tokens;
        // -ac 1024: encode a 20.5 s window instead of Whisper's fixed 30 s — our chunks are ≤ ~8.3 s (512 / 768 caused repeats),
        // and each request gets ~4× faster (≈0.37 s instead of ≈1.5 s on an M5).
        var args = ["-m", Self.modelPath, "--host", "127.0.0.1", "--port", "\(Self.port)", "-l", "en", "-mc", "0", "-sns"]
        let ac = ProcessInfo.processInfo.environment["LECTURE_WHISPER_AC"] ?? Self.audioContext
        if ac != "0" { args += ["-ac", ac] }
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        lock.lock(); process = p; lock.unlock()
        for _ in 0..<120 {                       // model load: a few seconds
            try await Task.sleep(for: .milliseconds(250))
            if await isUp() { return }
            if !p.isRunning { break }
        }
        throw ProbeError("Whisper 服务没能启动。请在菜单里换回「系统识别」。")
    }

    /// Stops the server this process started (a server someone else started is left alone). Safe from any thread.
    public func stop() {
        lock.lock(); let p = process; process = nil; lock.unlock()
        p?.terminate()
    }

    struct Segment {                                   // times in seconds from the chunk start
        let start: Double
        let end: Double
        let text: String
        var avgLogprob: Double = 0
        var noSpeechProb: Double = 0
        /// OpenAI Whisper's rule (no-speech > 0.6 with log-prob < -1) plus a floor for very unsure text:
        /// this is how noise and nearby chatter turn into "I'm going to go to the store".
        var looksLikeNoise: Bool { (noSpeechProb > 0.6 && avgLogprob < -1.0) || avgLogprob < -1.5 }
    }

    /// 16 kHz mono float samples → timed segments (Whisper's own phrase / sentence pieces).
    func transcribe(_ samples: [Float], prompt: String) async throws -> [Segment] {
        let boundary = "lecture-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("temperature", "0")
        field("response_format", "verbose_json")
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(Self.wav(samples))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var req = URLRequest(url: baseURL.appendingPathComponent("inference"))
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let (data, _) = try await URLSession.shared.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let segs = (obj?["segments"] as? [[String: Any]] ?? []).compactMap { s -> Segment? in
            guard let a = s["start"] as? Double, let b = s["end"] as? Double, let t = s["text"] as? String else { return nil }
            return Segment(start: a, end: b, text: t,
                           avgLogprob: s["avg_logprob"] as? Double ?? 0, noSpeechProb: s["no_speech_prob"] as? Double ?? 0)
        }
        if segs.isEmpty, let t = obj?["text"] as? String, !t.isEmpty {
            return [Segment(start: 0, end: Double(samples.count) / 16_000, text: t)]
        }
        return segs
    }

    static func wav(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(Data("RIFF".utf8)); u32(36 + bytes); d.append(Data("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(bytes)
        d.reserveCapacity(d.count + Int(bytes))
        for s in samples {
            let v = Int16(max(-1, min(1, s)) * 32767)
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }
}

/// Streams with Whisper by cutting speech at pauses: partial text about every second while someone is talking,
/// a final result when they pause (0.45 s) or after 8 s of continuous speech (cut at the quietest moment).
final class WhisperRecognizer: Recognizer, @unchecked Sendable {
    let results: AsyncThrowingStream<ASRResult, Error>
    private let resultsCont: AsyncThrowingStream<ASRResult, Error>.Continuation
    private struct Job { let samples: [Float]; let startSample: Int; let endSample: Int; let isFinal: Bool; let generation: Int }
    private let jobs: AsyncStream<Job>
    private let jobsCont: AsyncStream<Job>.Continuation
    private var worker: Task<Void, Never>?
    private let prompt: String
    private let queue = DispatchQueue(label: "lecture.whisper.vad")
    private let lock = NSLock()

    // Audio state — only touched on `queue`.
    private let rate = 16_000.0
    private let frame = 480                               // 30 ms
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var samples: [Float] = []                      // audio from `bufferStart` (absolute sample index)
    private var bufferStart = 0
    private var analyzed = 0                               // absolute index of the next frame to analyze
    private var noiseDB: Float = -60
    private var inSpeech = false
    private var uttStart = 0
    private var silenceFrames = 0
    private var lastPartialAt = 0

    // Shared with the worker.
    private var latestPartial = 0
    private var pendingFinals = 0
    private var lastFinalText = ""                         // for dropping words repeated across a cut
    private var lastEmittedEnd = 0                         // next chunk never starts before this sample (queue only)
    private var uttFrames: [(sample: Int, db: Float)] = [] // per-frame level of the current utterance, for smart cuts
    private let pauseToCut = 0.45                          // seconds of quiet that end a sentence
    private let maxUtterance = 8.0                         // then cut at the quietest moment of the last 1.5 s

    init(glossary: Glossary) async throws {
        try await WhisperServer.shared.ensureRunning()
        // Whisper's prompt window is ~224 tokens: keep the term list short.
        var p = ""
        for t in glossary.terms where p.count + t.count < 600 { p += (p.isEmpty ? "" : ", ") + t }
        prompt = p
        (results, resultsCont) = AsyncThrowingStream<ASRResult, Error>.makeStream()
        (jobs, jobsCont) = AsyncStream<Job>.makeStream()
    }

    func start() async throws {
        let jobs = self.jobs, cont = self.resultsCont, prompt = self.prompt
        worker = Task { [weak self] in
            for await job in jobs {
                guard let self else { break }
                if !job.isFinal {
                    // Only the newest partial matters, and never hold up a final.
                    self.lock.lock(); let stale = job.generation < self.latestPartial || self.pendingFinals > 0; self.lock.unlock()
                    if stale { continue }
                }
                let segs = (try? await WhisperServer.shared.transcribe(job.samples, prompt: prompt)) ?? []
                for r in self.process(job, segs) { cont.yield(r) }
            }
            cont.finish()
        }
    }

    /// One Whisper answer → one result. Chunks don't overlap; words Whisper still repeats across a cut are dropped.
    private func process(_ job: Job, _ segments: [WhisperServer.Segment]) -> [ASRResult] {
        lock.lock()
        if job.isFinal { pendingFinals -= 1 }
        let previous = lastFinalText
        lock.unlock()
        let seconds = Double(job.endSample - job.startSample) / rate
        if job.isFinal, ProcessInfo.processInfo.environment["LECTURE_WHISPER_DEBUG"] != nil {
            for s in segments { elog(String(format: "seg lp=%.2f ns=%.2f dur=%.1f %@", s.avgLogprob, s.noSpeechProb, s.end - s.start, s.text)) }
        }
        var text = WhisperRecognizer.clean(segments.filter { !$0.looksLikeNoise }.map(\.text).joined(), seconds: seconds)
        text = WhisperRecognizer.dropOverlap(previous: previous, next: text)
        if text.isEmpty { return [] }
        if job.isFinal { lock.lock(); lastFinalText = text; lock.unlock() }
        return [ASRResult(text: text, start: Double(job.startSample) / rate, end: Double(job.endSample) / rate, isFinal: job.isFinal)]
    }

    /// "…the order. The core idea" + "idea is self-attention" → "is self-attention". Also drops an exact repeat.
    static func dropOverlap(previous: String, next: String) -> String {
        func words(_ s: String) -> [String] { s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty } }
        let p = words(previous), n = words(next)
        guard !p.isEmpty, !n.isEmpty else { return next }
        if n == p || (n.count >= 6 && previous.lowercased().contains(next.lowercased())) { return "" }
        for k in stride(from: min(6, p.count, n.count), through: 1, by: -1) where Array(p.suffix(k)) == Array(n.prefix(k)) {
            if k == 1 && n[0].count <= 3 { break }       // a lone "the"/"and" repeating is usually real speech
            // Remove the first k words from `next`, keeping its original casing/punctuation for the rest.
            var remaining = Substring(next)
            for _ in 0..<k {
                guard let r = remaining.range(of: "[A-Za-z0-9']+", options: .regularExpression) else { break }
                remaining = remaining[r.upperBound...]
            }
            return remaining.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:"))
        }
        return next
    }

    func feed(_ buf: AVAudioPCMBuffer) {
        guard let mono = convert(buf) else { return }
        queue.async { self.ingest(mono) }
    }

    func finish() async throws {
        queue.sync {
            if inSpeech { emit(from: uttStart, to: bufferStart + samples.count, final: true) }
            inSpeech = false
        }
        jobsCont.finish()
        await worker?.value
    }

    // MARK: Audio

    private func convert(_ buf: AVAudioPCMBuffer) -> [Float]? {
        if converter == nil || converterInput != buf.format {
            converter = AVAudioConverter(from: buf.format, to: target)
            converterInput = buf.format
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buf.frameLength) * rate / buf.format.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        guard err == nil, let ch = out.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(out.frameLength)))
    }

    private func ingest(_ mono: [Float]) {
        samples.append(contentsOf: mono)
        let end = bufferStart + samples.count
        while analyzed + frame <= end {
            let i = analyzed - bufferStart
            var sum: Float = 0
            for k in i..<(i + frame) { sum += samples[k] * samples[k] }
            let db = 20 * log10(max(sqrt(sum / Float(frame)), 1e-7))
            noiseDB = db < noiseDB ? db : noiseDB + 0.01      // floor: snaps down, creeps up ~0.33 dB/s
            analyzed += frame

            if !inSpeech {
                if db > noiseDB + 9 {
                    inSpeech = true
                    uttStart = max(bufferStart, lastEmittedEnd, analyzed - frame - Int(0.3 * rate))   // 0.3 s pre-roll, no overlap
                    silenceFrames = 0
                    lastPartialAt = analyzed
                    uttFrames = []
                }
            } else {
                uttFrames.append((analyzed, db))
                silenceFrames = db < noiseDB + 5 ? silenceFrames + 1 : 0
                let uttLength = Double(analyzed - uttStart) / rate
                if Double(silenceFrames * frame) / rate >= pauseToCut {
                    let stop = analyzed - silenceFrames * frame + Int(0.15 * rate)
                    if Double(stop - uttStart) / rate >= 0.4 { emit(from: uttStart, to: stop, final: true) }
                    inSpeech = false
                    trim(before: stop - Int(0.3 * rate))
                } else if uttLength >= maxUtterance {
                    // No pause yet: cut at the quietest frame of the last 1.5 s (a breath / gap between words).
                    let window = uttFrames.filter { $0.sample >= analyzed - Int(1.5 * rate) && $0.sample <= analyzed - Int(0.2 * rate) }
                    let cut = window.min(by: { $0.db < $1.db })?.sample ?? analyzed
                    emit(from: uttStart, to: cut, final: true)
                    uttStart = cut
                    lastPartialAt = analyzed
                    uttFrames.removeAll { $0.sample <= cut }
                    trim(before: cut - Int(0.3 * rate))
                } else if uttLength >= 0.8 && Double(analyzed - lastPartialAt) / rate >= 1.5 {   // partials: display only
                    emit(from: uttStart, to: analyzed, final: false)
                    lastPartialAt = analyzed
                }
            }
        }
        if !inSpeech { trim(before: analyzed - Int(0.5 * rate)) }
    }

    private func emit(from a: Int, to b: Int, final: Bool) {
        let lo = max(a, bufferStart) - bufferStart, hi = min(b, bufferStart + samples.count) - bufferStart
        guard hi > lo else { return }
        let chunk = Array(samples[lo..<hi])
        if final { lastEmittedEnd = max(lastEmittedEnd, b) }
        lock.lock()
        if final { pendingFinals += 1 } else { latestPartial += 1 }
        let gen = latestPartial
        lock.unlock()
        jobsCont.yield(Job(samples: chunk, startSample: lo + bufferStart, endSample: b, isFinal: final, generation: gen))
    }

    private func trim(before index: Int) {
        let drop = min(max(0, index - bufferStart), samples.count)
        if drop > 0 { samples.removeFirst(drop); bufferStart += drop }
    }

    // MARK: Text

    /// Strip non-speech tags and Whisper's classic hallucinations on near-silent audio.
    static func clean(_ raw: String, seconds: Double) -> String {
        var t = raw.replacingOccurrences(of: "\n", with: " ")
        t = t.replacingOccurrences(of: "\\[[^\\]]*\\]|\\([^)]*\\)", with: " ", options: .regularExpression)   // [BLANK_AUDIO], (music)
        t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        let hallucinations: Set<String> = ["thank you", "thanks for watching", "thank you for watching", "you", "bye",
                                           "i'll see you next time", "see you next time", "please subscribe", "subtitles by the amara.org community"]
        if hallucinations.contains(lower) && seconds < 3 { return "" }
        return collapseRepeats(t)
    }

    /// Whisper's confident hallucinations on noise / nearby chatter repeat one sentence inside a chunk
    /// ("I'm going to go to the store. I'm going to go to the store."). A lecturer rarely says the same
    /// 4+ word sentence twice in a few seconds: keep the first copy; a chunk that is one sentence 3+ times is dropped.
    static func collapseRepeats(_ text: String) -> String {
        let sentences = text.replacingOccurrences(of: "([.!?])\\s+", with: "$1\n", options: .regularExpression)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard sentences.count >= 2 else { return text }
        func key(_ s: String) -> String {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        }
        var seen: [String: Int] = [:]
        var kept: [String] = []
        for s in sentences {
            let k = key(s)
            let isLong = k.split(separator: " ").count >= 4
            seen[k, default: 0] += 1
            if isLong && seen[k]! > 1 { continue }
            kept.append(s)
        }
        if seen.count == 1, let n = seen.values.first, n >= 3, key(sentences[0]).split(separator: " ").count >= 3 { return "" }
        return kept.joined(separator: " ")
    }
}
