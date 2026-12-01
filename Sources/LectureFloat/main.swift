// 课堂同传 (LectureFloat) — menu bar app with a floating, always-on-top bilingual subtitle window.
//
//   ⌃⌥S  开始 / 停止并保存      ⌃⌥F  显示 / 隐藏悬浮窗      ⌃⌥L  锁定（鼠标穿透）/ 解锁
//
// `LectureFloat --snapshot <dir>` renders the overlay in each style to PNG files and exits (no window, no mic).

import AppKit
import LectureCore
import SwiftUI

enum LectureCoreClock { static func string(_ t: Double) -> String { clockString(t) } }

@MainActor
func renderSnapshots(to dir: String) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    func save(_ name: String, _ model: AppModel, size: CGSize = CGSize(width: 720, height: 220)) {
        let view = ZStack {
            LinearGradient(colors: [Color(white: 0.85), Color(red: 0.55, green: 0.65, blue: 0.8)], startPoint: .topLeading, endPoint: .bottomTrailing)
            OverlayView(model: model).padding(20)
        }
        .frame(width: size.width + 40, height: size.height + 40)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let tiff = r.nsImage?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { print("render failed:", name); return }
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
}

let args = CommandLine.arguments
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
