import Foundation
@preconcurrency import AVFoundation
import Speech

public let enUS = Locale(identifier: "en-US")

// MARK: - Recognizer

struct ASRResult: Sendable { let text: String; let start: Double; let end: Double; let isFinal: Bool }

/// Build a custom language model from the glossary terms (only DictationTranscriber can use it).
func buildCustomLM(terms: [String], dir: String) async throws -> SFSpeechLanguageModel.Configuration {
    let base = URL(fileURLWithPath: dir, isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let asset = base.appendingPathComponent("ai_terms.bin")
    let data = SFCustomLanguageModelData(locale: enUS, identifier: "local.lecturetranslator.aiterms", version: "1.0")
    for term in terms {
        data.insert(phraseCount: .init(phrase: term, count: 100))
        for ctx in ["the \(term)", "use \(term)", "with \(term)", "\(term) is"] {
            data.insert(phraseCount: .init(phrase: ctx, count: 20))
        }
    }
    try await data.export(to: asset)
    let config = SFSpeechLanguageModel.Configuration(
        languageModel: base.appendingPathComponent("ai_terms.lm"),
        vocabulary: base.appendingPathComponent("ai_terms.vocab"),
        weight: 0.6)
    try await SFSpeechLanguageModel.prepareCustomLanguageModel(for: asset, configuration: config)
    return config
}

/// engine "speech" = SpeechTranscriber (default, better accuracy), "dictation" = DictationTranscriber.
func makeRecognizer(engine: String, fast: Bool, customLM: SFSpeechLanguageModel.Configuration?) -> (any SpeechModule, AsyncThrowingStream<ASRResult, Error>) {
    func pump<S: AsyncSequence & Sendable>(_ seq: S, _ map: @escaping @Sendable (S.Element) -> ASRResult) -> AsyncThrowingStream<ASRResult, Error> {
        AsyncThrowingStream { cont in
            Task {
                do {
                    for try await r in seq { cont.yield(map(r)) }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
        }
    }
    if engine == "dictation" {
        var hints: Set<DictationTranscriber.ContentHint> = []
        if let customLM { hints.insert(.customizedLanguage(modelConfiguration: customLM)) }
        let t = DictationTranscriber(locale: enUS, contentHints: hints, transcriptionOptions: [.punctuation],
                                     reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
        return (t, pump(t.results) { r in
            ASRResult(text: String(r.text.characters), start: r.range.start.seconds, end: r.range.end.seconds, isFinal: r.isFinal)
        })
    }
    var reporting: Set<SpeechTranscriber.ReportingOption> = [.volatileResults]
    if fast { reporting.insert(.fastResults) }
    let t = SpeechTranscriber(locale: enUS, transcriptionOptions: [], reportingOptions: reporting, attributeOptions: [.audioTimeRange])
    return (t, pump(t.results) { r in
        ASRResult(text: String(r.text.characters), start: r.range.start.seconds, end: r.range.end.seconds, isFinal: r.isFinal)
    })
}

// MARK: - Translator (local Ollama)

actor Translator {
    let model: String
    let glossary: Glossary
    private var history: [(en: String, zh: String)] = []
    private let url = URL(string: "http://127.0.0.1:11434/api/chat")!
    private let system = """
    你是一名大学技术课程的同声传译。把老师讲的英文句子翻译成自然、准确、简洁的简体中文。
    规则：
    1. 只输出这一句的译文，不要解释，不要加引号，不要重复之前句子的译文。
    2. 术语表中标注"保留英文"的词保持英文原样。
    3. 其余术语必须使用术语表给出的译法。
    4. 论文标题、模型名、产品名、人名、公司名保留英文原文（例如 Attention Is All You Need、GPT、Neo4j、OpenAI）。
    5. 去掉 um、uh、you know 等口头语。
    6. 原文来自课堂语音识别，常有听错的词，请结合上下文和术语表理解原意。
    7. 原文即使是半句话或明显听错，也按最可能的意思译出；绝对不要回复说明、道歉或提问。
    """

    init(model: String, glossary: Glossary) { self.model = model; self.glossary = glossary }

    func warmUp() async throws { _ = try await chat(messages: [["role": "user", "content": "待翻译：Hello everyone."]]) }

    /// Returns nil when the model produced something that isn't a translation (a reply, an apology…).
    func translate(_ sentence: String, hints: [String] = []) async throws -> String? {
        let hits = glossary.matches(in: sentence)
        let gl = hits.isEmpty ? "（无）" : hits.map { "\($0.term) → \($0.zh ?? "保留英文")" }.joined(separator: "；")
        var user = "术语表：\(gl)\n"
        if !hints.isEmpty {
            user += "可能的识别错误（结合上下文判断，确实是误识别才按正确词翻译）：\(hints.joined(separator: "；"))\n"
        }
        user += "待翻译：\(sentence)"
        // Previous sentences go in as earlier chat turns, so the model sees context but only translates the new line.
        var messages: [[String: String]] = []
        for h in history.suffix(1) {          // one previous turn is enough context; more makes every call slower
            messages.append(["role": "user", "content": "待翻译：\(h.en)"])
            messages.append(["role": "assistant", "content": h.zh])
        }
        messages.append(["role": "user", "content": user])
        guard let out = Translator.sanitize(try await chat(messages: messages), source: sentence) else { return nil }
        history.append((sentence, out))
        return out
    }

    static func sanitize(_ raw: String, source: String) -> String? {
        let lines = raw.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard var s = lines.last else { return nil }
        for prefix in ["译文：", "译文:", "翻译：", "翻译:"] where s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”「」 "))
        if s.isEmpty { return nil }
        // The model talking back instead of translating. "对不起" is fine when the speaker actually apologised.
        let speakerApologised = source.range(of: "sorry|apolog|excuse me|pardon", options: [.regularExpression, .caseInsensitive]) != nil
        var replies = ["我不太明白", "无法翻译", "请提供", "不清楚您", "不清楚你", "我不确定你", "您是想", "你是想"]
        if !speakerApologised { replies += ["对不起", "抱歉"] }
        if replies.contains(where: { s.contains($0) }) { return nil }
        return normalizeSpacing(s)
    }

    /// Chinese typography: one space between Han characters and Latin letters/digits.
    static func normalizeSpacing(_ s: String) -> String {
        var t = s
        for (p, r) in [("(\\p{Han})([A-Za-z0-9])", "$1 $2"), ("([A-Za-z0-9])(\\p{Han})", "$1 $2")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        return t
    }

    private func chat(messages: [[String: String]]) async throws -> String {
        let body: [String: Any] = [
            "model": model, "stream": false, "keep_alive": "30m",
            "options": ["temperature": 0, "num_predict": 160],
            "messages": [["role": "system", "content": system]] + messages,
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: req)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let msg = (obj?["message"] as? [String: Any])?["content"] as? String ?? ""
        return msg.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
