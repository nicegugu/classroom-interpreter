import Foundation
import LectureCore

let isTTY = isatty(STDOUT_FILENO) != 0
func dim(_ s: String) -> String { isTTY ? "\u{1B}[90m\(s)\u{1B}[0m" : s }
func bold(_ s: String) -> String { isTTY ? "\u{1B}[1m\(s)\u{1B}[0m" : s }

func terminalWidth() -> Int {
    var w = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &w) == 0, w.ws_col > 0 { return Int(w.ws_col) }
    return 100
}

/// Terminal output: committed lines scroll up, one grey status line (recording state + live partial text) stays at the bottom.
actor Display {
    private var statusVisible = false
    private var header = ""
    private var partial = ""

    func setHeader(_ s: String) { header = s; render() }

    func show(_ e: SessionEvent) {
        switch e {
        case .partial(let t):
            partial = t; render()
        case .final(let start, let text, let lag):
            line(bold("[\(clockString(start))]") + " \(text)  " + dim("定稿 \(fmt(lag))s"))
        case .sentence:
            break
        case .translation(_, let zh, let lag, let skipped):
            if skipped { return }
            line("        → \(zh ?? dim("（听不清，未翻译）"))  " + (lag.map { dim("译文 \(fmt($0))s") } ?? ""))
        }
    }

    func line(_ s: String) {
        if isTTY && statusVisible { write("\r\u{1B}[2K"); statusVisible = false }
        write(s + "\n")
        render()
    }

    private func render() {
        guard isTTY, !(header.isEmpty && partial.isEmpty) else {
            if isTTY && statusVisible { write("\r\u{1B}[2K"); statusVisible = false }
            return
        }
        let width = terminalWidth() - 1
        let avail = max(10, width - header.count - 1)
        let p = partial.count > avail ? "…" + String(partial.suffix(avail - 1)) : partial
        write("\r\u{1B}[2K" + dim(header.isEmpty ? p : header + " " + p))
        statusVisible = true
    }

    private func write(_ s: String) { FileHandle.standardOutput.write(Data(s.utf8)) }
}

/// Session + terminal printer wired together.
func makeSession(_ o: RunOptions, tag: String, display: Display) async throws -> (Session, () async -> Void) {
    let (stream, cont) = AsyncStream<SessionEvent>.makeStream()
    let printer = Task { for await e in stream { await display.show(e) } }
    let session = try await Session(o, tag: tag) { cont.yield($0) }
    return (session, { cont.finish(); await printer.value })
}
