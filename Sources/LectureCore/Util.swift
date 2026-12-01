import Foundation
@preconcurrency import AVFoundation

public struct ProbeError: Error, CustomStringConvertible {
    public let description: String
    public init(_ s: String) { description = s }
}

public func elog(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

extension Duration {
    public var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

public func fmt(_ x: Double) -> String { String(format: "%.2f", x) }

/// 83.4 → "01:23", 3725 → "1:02:05"
public func clockString(_ t: Double) -> String {
    let s = max(0, Int(t))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

public func stats(_ xs: [Double]) -> String {
    guard !xs.isEmpty else { return "n=0" }
    let s = xs.sorted()
    let avg = s.reduce(0, +) / Double(s.count)
    let p90 = s[min(s.count - 1, Int(Double(s.count) * 0.9))]
    return "n=\(s.count) 平均 \(fmt(avg))s · p90 \(fmt(p90))s · 最慢 \(fmt(s.last!))s"
}

public func timestampTag() -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd_HHmmss"
    return f.string(from: Date())
}

final class JSONLWriter: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    init(path: String) throws {
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    }
    func write(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        lock.lock(); defer { lock.unlock() }
        handle.write(data); handle.write(Data("\n".utf8))
    }
}

/// Microphone input level, for a little meter in the UI.
public final class LevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var db: Float = -90
    public init() {}

    public func update(_ buf: AVAudioPCMBuffer) {
        guard let ch = buf.floatChannelData, buf.frameLength > 0 else { return }
        let n = Int(buf.frameLength)
        var sum: Float = 0
        for i in 0..<n { let v = ch[0][i]; sum += v * v }
        let d = 20 * log10(max(sqrt(sum / Float(n)), 1e-7))
        lock.lock(); db = d; lock.unlock()
    }

    /// 0…1 over the range -60…0 dBFS
    public var level: Double {
        lock.lock(); let d = db; lock.unlock()
        return Double(min(1, max(0, (d + 60) / 60)))
    }

    public var bar: String {
        let n = Int((level * 8).rounded())
        return String(repeating: "▮", count: n) + String(repeating: "▯", count: 8 - n)
    }
}

public final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var v = 0
    public init() {}
    public func add(_ x: Int) { lock.lock(); v += x; lock.unlock() }
    public var value: Int { lock.lock(); defer { lock.unlock() }; return v }
}
