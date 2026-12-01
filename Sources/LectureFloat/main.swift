// 课堂同传 (LectureFloat) — menu bar app with a floating, always-on-top bilingual subtitle window.
//
//   ⌃⌥S  开始 / 停止并保存      ⌃⌥F  显示 / 隐藏悬浮窗（隐藏后在后台继续运行）      ⌃⌥L  锁定（鼠标穿透）/ 解锁
//   ⌃⌥= / ⌃⌥-  放大 / 缩小悬浮窗
//   工具栏 ⏻ / 菜单「退出并打开记录文件夹」：保存后退出，并在访达里选中最新的记录
//   工具栏 📖：术语表窗口（查看 / 搜索 / 添加 / 导入）· ⌨：快捷键与按钮说明
//
// `LectureFloat --snapshot <dir>` renders the overlay in each style to PNG files and exits (no window, no mic).

import AppKit
import LectureCore
import SwiftUI

enum LectureCoreClock { static func string(_ t: Double) -> String { clockString(t) } }

@MainActor
func renderSnapshots(to dir: String) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    // Rendered in a real (off-screen) window: ImageRenderer can't draw AppKit-backed views such as ScrollView.
    func scrollView(in view: NSView) -> NSScrollView? {
        if let s = view as? NSScrollView { return s }
        for sub in view.subviews { if let s = scrollView(in: sub) { return s } }
        return nil
    }
    func save(_ name: String, _ model: AppModel, size: CGSize = CGSize(width: 720, height: 220), after: ((NSView) -> Void)? = nil) {
        let view = ZStack {
            LinearGradient(colors: [Color(white: 0.85), Color(red: 0.55, green: 0.65, blue: 0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            OverlayView(model: model).padding(20)
        }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))      // let SwiftUI lay out and scroll
        if let after { after(host); RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { print("render failed:", name); return }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { print("render failed:", name); return }
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        print("wrote", name + ".png")
    }
    let idle = AppModel()
    save("0_idle", idle)
    for mode in DisplayMode.allCases {
        let m = AppModel()
        m.mode = mode
        m.loadSample(partial: mode == .subtitle ? "" : "and if I run this I get this result, okay, so")
        save("\(mode == .card ? 1 : mode == .subtitle ? 2 : 3)_\(mode.rawValue)", m, size: mode == .subtitle ? CGSize(width: 720, height: 120) : CGSize(width: 720, height: 220))
    }
    // Long lecture: should show the newest lines at the bottom, older ones scrollable above.
    // (Each AppModel reads the shared preferences, so set the style explicitly.)
    let long = AppModel()
    long.mode = .card
    long.loadSample(partial: "and if I run this I get this result, okay, so", extra: 20)
    save("4_card_long_follow", long)
    // A new sentence arrives while following → view should move to it.
    save("5_card_long_new_line", long) { _ in
        long.loadSample(partial: "", extra: 21)
    }
    // User scrolls up → following stops, "回到最新" appears; a new sentence must NOT yank the view down.
    AppModel.debugScroll = true
    let reading = AppModel()
    reading.mode = .card
    reading.loadSample(partial: "", extra: 20)
    save("6_card_reading_back", reading) { host in
        guard let sv = scrollView(in: host) else { print("no NSScrollView found"); return }
        let doc = sv.documentView?.frame ?? .zero
        print("scrollview: doc", doc, "flipped", sv.documentView?.isFlipped ?? false, "clip before", sv.contentView.bounds.origin)
        let top = (sv.documentView?.isFlipped ?? true) ? 0 : max(0, doc.height - sv.contentView.bounds.height)
        // Scroll up in a few steps, like a wheel would.
        for step in 1...4 {
            let y = sv.contentView.bounds.origin.y + ((sv.documentView?.isFlipped ?? true) ? -60 : 60)
            sv.contentView.scroll(to: NSPoint(x: 0, y: step == 4 ? top : y))
            sv.reflectScrolledClipView(sv.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        print("clip after", sv.contentView.bounds.origin, "followLive", reading.followLive, "atBottom", reading.scrolledToBottom)
        print("--- new sentence arrives ---")
        reading.loadSample(partial: "", extra: 21)
    }
    print("after scrolling up: followLive =", reading.followLive)
    AppModel.debugScroll = false
    // Toolbar (shown on hover), while recording.
    let hover = AppModel()
    hover.mode = .card
    hover.loadSample(partial: "and if I run this I get this result, okay, so")
    hover.hovering = true
    save("7_toolbar_hover", hover)

    // Small windows: text and chrome must shrink with the window; reading back must still work.
    for (name, size) in [("10_small_min", CGSize(width: 320, height: 90)), ("11_small", CGSize(width: 420, height: 130))] {
        let s = AppModel()
        s.mode = .card
        s.loadSample(partial: "and if I run this I get this result, okay, so", extra: 20)
        save(name, s, size: size)
        let r = AppModel()
        r.mode = .card
        r.hovering = true
        r.loadSample(partial: "", extra: 20)
        save(name + "_readback", r, size: size) { host in
            if let sv = scrollView(in: host) {
                sv.contentView.scroll(to: NSPoint(x: 0, y: 40))
                sv.reflectScrolledClipView(sv.contentView)
            }
        }
    }

    // Shortcuts / buttons card.
    let help = AppModel()
    help.showHelp = true
    save("8_help", help, size: CGSize(width: 720, height: 420))

    // Terms window (graph course).
    let vm = TermsViewModel(courseID: "graph") { _ in }
    let termsHost = NSHostingView(rootView: TermsView(vm: vm))
    termsHost.frame = NSRect(x: 0, y: 0, width: 700, height: 540)
    let termsWindow = NSWindow(contentRect: termsHost.frame, styleMask: [.titled], backing: .buffered, defer: false)
    termsWindow.contentView = termsHost
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    if let rep = termsHost.bitmapImageRepForCachingDisplay(in: termsHost.bounds) {
        termsHost.cacheDisplay(in: termsHost.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("9_terms.png"))
        print("wrote 9_terms.png")
    }

    // Import parser: mixed formats + a GBK-encoded CSV like Excel on Chinese Windows writes.
    let sample = """
    英文,中文
    PageRank
    Louvain,=
    graph projection,图投影
    "betweenness centrality","介数中心性",备注
    node\t节点
    edge → 边
    只有中文没有英文
    # 注释行
    Cypher；Cypher 查询
    """
    for t in TermsStore.parseImport(sample) { print("import:", t.en, "|", t.zhDisplay) }
    let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    let gbkURL = URL(fileURLWithPath: dir).appendingPathComponent("gbk_test.csv")
    try? "community detection,社区检测\nshortest path,最短路径\n".data(using: gbk)?.write(to: gbkURL)
    for t in TermsStore.parseImport(TermsStore.readText(gbkURL) ?? "") { print("gbk import:", t.en, "|", t.zhDisplay) }
    var existing = [TermEntry(en: "graph", zh: "图"), TermEntry(en: "PageRank", zh: "=")]
    let r = TermsStore.merge([TermEntry(en: "Graph", zh: "图谱"), TermEntry(en: "pagerank", zh: "="), TermEntry(en: "edge", zh: "边")], into: &existing)
    print("merge:", r, existing.map { "\($0.en)=\($0.zh)" })

    // Window scaling (panel is never shown here).
    let pc = PanelController(model: AppModel())
    pc.panel.setFrame(NSRect(x: 300, y: 100, width: 700, height: 200), display: false)
    func fr(_ r: NSRect) -> String { "x\(Int(r.minX)) y\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }
    print("size start:", fr(pc.panel.frame))
    pc.scale(1.15); print("size ⌃⌥= :", fr(pc.panel.frame))
    pc.scale(1 / 1.15); pc.scale(1 / 1.15); print("size ⌃⌥-×2:", fr(pc.panel.frame))
    for _ in 0..<20 { pc.scale(1 / 1.15) }; print("size min  :", fr(pc.panel.frame), "(min 320×90)")
    for _ in 0..<30 { pc.scale(1.15) }; print("size max  :", fr(pc.panel.frame), "screen", fr(NSScreen.main?.visibleFrame ?? .zero))
}

/// Moves an invisible panel toward each screen edge the way dragging does, and prints where it actually lands.
@MainActor
func dragTest() {
    let pc = PanelController(model: AppModel())
    pc.panel.alphaValue = 0
    pc.panel.ignoresMouseEvents = true
    pc.panel.setFrame(NSRect(x: 300, y: 300, width: 600, height: 180), display: false)
    pc.panel.orderFrontRegardless()
    let vf = NSScreen.main!.visibleFrame, sf = NSScreen.main!.frame
    print("screen", sf, "visible", vf)
    let targets: [(String, NSPoint)] = [
        ("top edge (y so panel top = visible top + 40)", NSPoint(x: 300, y: vf.maxY - 180 + 40)),
        ("far top (half above screen)", NSPoint(x: 300, y: sf.maxY - 90)),
        ("left beyond edge", NSPoint(x: -200, y: 300)),
        ("right beyond edge", NSPoint(x: sf.maxX - 300, y: 300)),
        ("bottom beyond edge", NSPoint(x: 300, y: -100)),
    ]
    for (name, p) in targets {
        pc.panel.setFrameOrigin(p)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let o = pc.panel.frame.origin
        print(String(format: "%@: asked (%.0f, %.0f) → got (%.0f, %.0f) %@", name, p.x, p.y, o.x, o.y,
                     abs(o.x - p.x) > 1 || abs(o.y - p.y) > 1 ? "BLOCKED" : "ok"))
    }
    pc.panel.orderOut(nil)
}

let args = CommandLine.arguments
if args.contains("--dragtest") {
    MainActor.assumeIsolated { dragTest() }
    exit(0)
}
if let i = args.firstIndex(of: "--snapshot") {
    let dir = i + 1 < args.count ? args[i + 1] : "snapshots"
    MainActor.assumeIsolated { renderSnapshots(to: dir) }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
