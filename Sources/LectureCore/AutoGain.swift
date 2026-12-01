import Foundation
@preconcurrency import AVFoundation

/// Slow automatic gain for a distant lecturer: lifts the *speech* level toward about -20 dBFS (at most +18 dB),
/// with a soft limiter. Silence and room noise are not boosted: gain only adapts on blocks clearly above the
/// estimated noise floor. Returns a processed copy, so the raw audio can still be recorded untouched.
public final class AutoGain: @unchecked Sendable {
    public var targetDB: Float = -20
    public var maxGainDB: Float = 18
    private let lock = NSLock()
    private var speechDB: Float = -35      // smoothed level of blocks that look like speech
    private var noiseDB: Float = -60       // slowly rising floor, snaps down to quieter blocks
    private var gainDB: Float = 0

    public init() {}

    /// Current gain and estimated speech level, for the UI.
    public var state: (gainDB: Float, speechDB: Float) { lock.lock(); defer { lock.unlock() }; return (gainDB, speechDB) }

    public func process(_ buf: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard let src = buf.floatChannelData, buf.frameLength > 0,
              let out = AVAudioPCMBuffer(pcmFormat: buf.format, frameCapacity: buf.frameLength),
              let dst = out.floatChannelData else { return buf }
        out.frameLength = buf.frameLength
        let frames = Int(buf.frameLength)
        let channels = Int(buf.format.channelCount)
        // Interleaved float keeps every sample in plane 0.
        let planes = buf.format.isInterleaved ? 1 : channels
        let perPlane = buf.format.isInterleaved ? frames * channels : frames

        var sum: Float = 0
        for i in 0..<perPlane { sum += src[0][i] * src[0][i] }
        let db = 20 * log10(max(sqrt(sum / Float(perPlane)), 1e-7))

        lock.lock()
        noiseDB = db < noiseDB ? db : noiseDB + 0.03            // ~0.35 dB/s rise at 4096-frame blocks
        if db > noiseDB + 8 { speechDB += (db - speechDB) * 0.05 } // speech-like block
        let wanted = min(maxGainDB, max(0, targetDB - speechDB))
        gainDB += (wanted - gainDB) * 0.04
        let g = pow(10, gainDB / 20)
        lock.unlock()

        for p in 0..<planes {
            for i in 0..<perPlane { dst[p][i] = tanhf(src[p][i] * g) }
        }
        return out
    }
}
