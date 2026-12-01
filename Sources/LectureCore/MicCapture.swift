import Foundation
@preconcurrency import AVFoundation

/// AAC .m4a (~40 MB/hour); falls back to uncompressed .caf if the encoder rejects the input format.
public func openRecording(base: String, format: AVAudioFormat) throws -> (AVAudioFile, String) {
    let aac: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: format.sampleRate,
        AVNumberOfChannelsKey: format.channelCount,
        AVEncoderBitRateKey: 96_000,
    ]
    if format.channelCount <= 2,
       let f = try? AVAudioFile(forWriting: URL(fileURLWithPath: base + ".m4a"), settings: aac,
                                commonFormat: format.commonFormat, interleaved: format.isInterleaved) {
        return (f, base + ".m4a")
    }
    let f = try AVAudioFile(forWriting: URL(fileURLWithPath: base + ".caf"), settings: format.settings,
                            commonFormat: format.commonFormat, interleaved: format.isInterleaved)
    return (f, base + ".caf")
}

/// Where lecture audio comes from. Implementations feed the session and save a raw recording.
public protocol AudioCapture: AnyObject, Sendable {
    var meter: LevelMeter { get }
    var gain: AutoGain { get }
    var recordingPath: String { get }
    var deviceName: String { get }
    var sampleRate: Double { get }
    func start(feeding session: Session, recordingBase: String, voiceProcessing: Bool) throws
    @discardableResult func stop() -> Double
}

/// Default microphone → (auto gain) → session, while saving the raw recording next to the transcript.
public final class MicCapture: AudioCapture, @unchecked Sendable {
    public let meter = LevelMeter()
    public let gain = AutoGain()
    public var autoGain = true
    public private(set) var recordingPath = ""
    public private(set) var deviceName = ""
    public private(set) var sampleRate: Double = 48_000
    private let engine = AVAudioEngine()
    private let frames = Counter()
    private var file: AVAudioFile?

    public init() {}

    public static func ensurePermission() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) { return }
            throw ProbeError("麦克风权限被拒绝。可在 系统设置 → 隐私与安全性 → 麦克风 里打开。")
        default:
            throw ProbeError("没有麦克风权限。请在 系统设置 → 隐私与安全性 → 麦克风 里打开后重试。")
        }
    }

    public func start(feeding session: Session, recordingBase: String, voiceProcessing: Bool = false) throws {
        let input = engine.inputNode
        if voiceProcessing { try input.setVoiceProcessingEnabled(true) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw ProbeError("找不到可用的麦克风输入。") }
        sampleRate = format.sampleRate
        let (rec, path) = try openRecording(base: recordingBase, format: format)
        file = rec
        recordingPath = path
        deviceName = AVCaptureDevice.default(for: .audio)?.localizedName ?? "默认麦克风"
        let meter = self.meter, frames = self.frames, gain = self.gain, useGain = autoGain
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buf, _ in
            try? rec.write(from: buf)                       // raw audio, for re-analysis later
            meter.update(buf)
            frames.add(Int(buf.frameLength))
            session.feed(useGain ? gain.process(buf) : buf)
        }
        engine.prepare()
        try engine.start()
    }

    /// Stops capture and closes the recording. Returns recorded seconds.
    @discardableResult
    public func stop() -> Double {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        file?.close()
        file = nil
        return Double(frames.value) / sampleRate
    }
}
