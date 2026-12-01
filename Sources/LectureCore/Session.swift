import Foundation
@preconcurrency import AVFoundation
import Speech

public struct RunOptions {
    public var engine = "speech"      // speech = SpeechTranscriber, dictation = DictationTranscriber
    public var customLM = false
    public var audio = ""
    public var glossaries = ["glossary.tsv"]
    public var corrections = ["corrections.tsv"]
    public var useContext = true
    public var translate = false
    public var model = "qwen2.5-coder:7b-instruct-q4_K_M"
    public var fast = true
    public var realtime = true
    public var outDir = "out"
    public var tag = ""
    public var duration: Double? = nil
    public var voiceProcessing = false
    public var autoGain = true            // microphone / file: lift a distant speaker (AutoGain)
    public var systemAudio = false        // live: capture what the Mac is playing instead of the microphone
    public init() {}
}

/// What a session reports while it runs. Delivered in order from background tasks.
public enum SessionEvent: Sendable {
    /// Text being spoken right now (not yet a complete sentence): pending final text + live partial.
    case partial(String)
    /// A final ASR chunk (after correction).
    case final(start: Double, text: String, lag: Double)
    /// A complete sentence, ready for translation. `filler` = "Okay?", "Yeah." etc.
    case sentence(id: Int, start: Double, en: String, filler: Bool)
    /// Translation for sentence `id`. zh == nil: skipped (filler / translation off) or unusable.
    case translation(id: Int, zh: String?, lag: Double?, skipped: Bool)
}

public struct SessionReport: Sendable {
    public let lines: [String]
    public let markdownPath: String
    public let transcriptPath: String
}

/// One recognition (+ translation) session: audio buffers in → events, transcript, translations, logs out.
public final class Session: @unchecked Sendable {
    struct Summary { var volatileLags: [Double] = []; var finalLags: [Double] = []; var transcript: [String] = []; var raw: [String] = [] }
    struct Line { let start: Double; let en: String; let zh: String?; let lag: Double?; let filler: Bool }
    struct Job: Sendable { let id: Int; let sentence: Segmenter.Sentence }

    public let options: RunOptions
    public let tag: String
    private let onEvent: @Sendable (SessionEvent) -> Void
    private let glossary: Glossary
    private let corrector: Corrector
    private let log: JSONLWriter
    private let asrResults: AsyncThrowingStream<ASRResult, Error>
    private let analyzer: SpeechAnalyzer
    private let converter: AnalyzerInputConverter
    private let translator: Translator?
    private let inputStream: AsyncStream<AnalyzerInput>
    private let inputCont: AsyncStream<AnalyzerInput>.Continuation
    private let jobStream: AsyncStream<Job>
    private let jobCont: AsyncStream<Job>.Continuation
    private let clock = ContinuousClock()
    private var t0 = ContinuousClock.now
    private var resultsTask: Task<Summary, Error>?
    private var translateTask: Task<[Line], Never>?

    public init(_ o: RunOptions, tag: String, onEvent: @escaping @Sendable (SessionEvent) -> Void) async throws {
        let glossary = try Glossary(paths: o.glossaries)
        try FileManager.default.createDirectory(atPath: o.outDir, withIntermediateDirectories: true)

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
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: [module])

        var translator: Translator? = nil
        if o.translate {
            let tr = Translator(model: o.model, glossary: glossary)
            do { try await tr.warmUp() } catch {
                throw ProbeError("连不上本地 Ollama（\(error.localizedDescription)）。请先打开 Ollama 应用再试。")
            }
            translator = tr
        }

        self.options = o
        self.tag = tag
        self.onEvent = onEvent
        self.glossary = glossary
        self.corrector = try Corrector(paths: o.corrections)
        self.log = try JSONLWriter(path: "\(o.outDir)/\(tag).jsonl")
        self.asrResults = results
        self.analyzer = analyzer
        self.converter = converter
        self.translator = translator
        (inputStream, inputCont) = AsyncStream<AnalyzerInput>.makeStream()
        (jobStream, jobCont) = AsyncStream<Job>.makeStream()
    }

    /// "Okay?", "Yeah, right.", "Um..." — not worth a translation call (and they clog the queue).
    public static func isFiller(_ s: String) -> Bool {
        let fillers: Set<String> = ["okay", "ok", "yeah", "yes", "yep", "right", "so", "um", "uh", "umm", "alright", "all",
                                    "oh", "well", "good", "great", "no", "hmm", "mm", "sure", "thanks", "thank", "you", "wow", "nice", "cool"]
        let words = s.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        return words.isEmpty || (words.count <= 4 && words.allSatisfy(fillers.contains))
    }

    /// Seconds since `begin()`; audio time 0 corresponds to wall time 0.
    public func wall() -> Double { (clock.now - t0).seconds }

    public func begin() async throws {
        t0 = clock.now
        let corrector = self.corrector, log = self.log, onEvent = self.onEvent

        translateTask = Task { [jobStream, translator] in
            var lines: [Line] = []
            for await job in jobStream {
                let s = job.sentence
                let filler = Session.isFiller(s.text)
                guard let translator, !filler else {
                    lines.append(Line(start: s.audioStart, en: s.text, zh: nil, lag: nil, filler: filler))
                    if translator != nil { log.write(["type": "skipped", "text": s.text, "audioStart": s.audioStart]) }
                    onEvent(.translation(id: job.id, zh: nil, lag: nil, skipped: true))
                    continue
                }
                let tStart = self.wall()
                do {
                    let zh = try await translator.translate(s.text, hints: corrector.apply(s.text).hints)
                    let done = self.wall()
                    let lag = done - s.audioEnd
                    lines.append(Line(start: s.audioStart, en: s.text, zh: zh, lag: zh == nil ? nil : lag, filler: false))
                    onEvent(.translation(id: job.id, zh: zh, lag: zh == nil ? nil : lag, skipped: false))
                    log.write(["type": "translation", "text": s.text, "zh": zh ?? NSNull(), "audioStart": s.audioStart, "audioEnd": s.audioEnd, "wall": done, "lag": lag, "mtTime": done - tStart])
                } catch {
                    lines.append(Line(start: s.audioStart, en: s.text, zh: nil, lag: nil, filler: false))
                    onEvent(.translation(id: job.id, zh: nil, lag: nil, skipped: false))
                    elog("translate error: \(error)")
                }
            }
            return lines
        }

        resultsTask = Task { [asrResults, jobCont] in
            var seg = Segmenter()
            var sum = Summary()
            var nextID = 0
            func emit(_ sentences: [Segmenter.Sentence], at now: Double) {
                for s in sentences {
                    nextID += 1
                    log.write(["type": "sentence", "id": nextID, "text": s.text, "audioStart": s.audioStart, "audioEnd": s.audioEnd, "wall": now])
                    onEvent(.sentence(id: nextID, start: s.audioStart, en: s.text, filler: Session.isFiller(s.text)))
                    jobCont.yield(Job(id: nextID, sentence: s))
                }
            }
            for try await r in asrResults {
                let now = self.wall()
                let lag = now - r.end
                if r.isFinal {
                    let text = corrector.apply(r.text).text.trimmingCharacters(in: .whitespaces)
                    if text.isEmpty { onEvent(.partial(seg.pending)); continue }
                    sum.finalLags.append(lag)
                    sum.raw.append(r.text.trimmingCharacters(in: .whitespaces))
                    sum.transcript.append(text)
                    log.write(["type": "final", "raw": r.text, "text": text, "audioStart": r.start, "audioEnd": r.end, "wall": now, "lag": lag])
                    onEvent(.final(start: r.start, text: text, lag: lag))
                    emit(seg.add(text, audioStart: r.start, audioEnd: r.end), at: now)
                    onEvent(.partial(seg.pending))
                } else {
                    sum.volatileLags.append(lag)
                    let v = corrector.apply(r.text).text.trimmingCharacters(in: .whitespaces)
                    onEvent(.partial(seg.pending.isEmpty ? v : seg.pending + " " + v))
                    log.write(["type": "volatile", "text": r.text, "audioStart": r.start, "audioEnd": r.end, "wall": now, "lag": lag])
                }
            }
            if let s = seg.flush() { emit([s], at: self.wall()) }
            onEvent(.partial(""))
            jobCont.finish()
            return sum
        }

        try await analyzer.start(inputSequence: inputStream)
    }

    /// Any PCM format; converted to what the recognizer wants. Call from one thread at a time.
    public func feed(_ buf: AVAudioPCMBuffer) {
        do { for input in try converter.convert(buf, at: nil) { inputCont.yield(input) } }
        catch { elog("audio convert error: \(error)") }
    }

    /// Stop input, wait for the last sentences to be recognized and translated, write files.
    public func end(audioSeconds: Double, notes: [String] = []) async throws -> SessionReport {
        if let rest = try? converter.flush() { for input in rest { inputCont.yield(input) } }
        inputCont.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        let asrDone = wall()
        let sum = try await resultsTask?.value ?? Summary()
        let lines = await translateTask?.value ?? []
        let allDone = wall()

        let base = "\(options.outDir)/\(tag)"
        try sum.transcript.joined(separator: " ").write(toFile: base + ".txt", atomically: true, encoding: .utf8)
        try sum.raw.joined(separator: " ").write(toFile: base + ".raw.txt", atomically: true, encoding: .utf8)
        try markdown(lines).write(toFile: base + ".md", atomically: true, encoding: .utf8)

        var out = ["===== 汇总 (\(tag)) =====",
                   "音频 \(clockString(audioSeconds)) · 识别收尾 \(fmt(asrDone - audioSeconds))s · 全部结束 \(fmt(allDone - audioSeconds))s（相对音频结束）",
                   "英文临时字延迟 \(stats(sum.volatileLags))",
                   "英文定稿延迟   \(stats(sum.finalLags))"]
        if translator != nil { out.append("中文译文延迟   \(stats(lines.compactMap(\.lag)))  （从这句话说完算起）") }
        out.append("双语记录 → \(base).md")
        out.append("英文转录 → \(base).txt（纠错前：\(base).raw.txt）· 事件日志 → \(base).jsonl")
        out += notes
        return SessionReport(lines: out, markdownPath: base + ".md", transcriptPath: base + ".txt")
    }

    private func markdown(_ lines: [Line]) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var md = "# 课堂记录 · \(tag)\n\n生成时间：\(f.string(from: Date()))\n\n"
        for l in lines where !l.filler {
            md += "**[\(clockString(l.start))]** \(l.en)  \n"
            if let zh = l.zh { md += "\(zh)\n" }
            md += "\n"
        }
        return md
    }
}
