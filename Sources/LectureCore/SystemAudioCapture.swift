import AudioToolbox
import CoreAudio
import Foundation
@preconcurrency import AVFoundation

private func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw ProbeError("\(what)失败（错误码 \(status)）。如果是第一次使用，请在系统弹窗里允许录制系统音频后重试。") }
}

/// Everything the Mac is playing (online lectures, recordings, videos) via a Core Audio process tap
/// (macOS 14.2+; no virtual audio driver). Playback is not muted. Needs NSAudioCaptureUsageDescription.
public final class SystemAudioCapture: AudioCapture, @unchecked Sendable {
    public let meter = LevelMeter()
    public let gain = AutoGain()              // unused: system audio is already at a good level
    public private(set) var recordingPath = ""
    public let deviceName = "电脑声音（系统音频）"
    public private(set) var sampleRate: Double = 48_000
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var file: AVAudioFile?
    private let frames = Counter()
    private let queue = DispatchQueue(label: "lecture.system-audio", qos: .userInitiated)

    public init() {}

    public func start(feeding session: Session, recordingBase: String, voiceProcessing: Bool = false) throws {
        // 1. A private stereo tap of all processes.
        let desc = CATapDescription(__stereoGlobalTapButExcludeProcesses: [])
        desc.uuid = UUID()
        desc.name = "课堂同传"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(desc, &tapID), "创建系统音频采集")

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(tapID, &addr, 0, nil, &size, &asbd), "读取系统音频格式")
        guard let format = AVAudioFormat(streamDescription: &asbd) else { throw ProbeError("系统音频格式不支持") }
        sampleRate = format.sampleRate

        // 2. A private aggregate device around the current output device, with the tap attached.
        let outputUID = try Self.defaultOutputUID()
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "课堂同传 系统声音",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "创建聚合音频设备")

        // 3. Read the tapped audio: record it raw and feed the recognizer.
        let (rec, path) = try openRecording(base: recordingBase, format: format)
        file = rec
        recordingPath = path
        let meter = self.meter, frames = self.frames
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, input, _, _, _ in
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil), buf.frameLength > 0 else { return }
            try? rec.write(from: buf)
            meter.update(buf)
            frames.add(Int(buf.frameLength))
            session.feed(buf)
        }, "注册系统音频回调")
        try check(AudioDeviceStart(aggregateID, procID), "开始采集系统音频")
    }

    @discardableResult
    public func stop() -> Double {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
        procID = nil
        file?.close()
        file = nil
        return Double(frames.value) / sampleRate
    }

    static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device), "读取默认输出设备")
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioDevicePropertyDeviceUID
        try check(AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &uid), "读取输出设备 ID")
        guard let s = uid?.takeRetainedValue() else { throw ProbeError("读取输出设备 ID 失败") }
        return s as String
    }
}
