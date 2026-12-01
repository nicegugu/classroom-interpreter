import AppKit
import SwiftUI

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Titled windows are normally kept below the menu bar and inside the screen — an invisible wall when
    /// dragging a subtitle overlay. Let it go anywhere; `PanelController.show()` pulls it back if it's lost.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Buttons react on the first click even though the panel never activates the app.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Always-on-top, all-Spaces, over-fullscreen subtitle panel that never steals focus.
@MainActor
final class PanelController {
    let panel: OverlayPanel
    private var dragStart: (origin: NSPoint, mouse: NSPoint)?
    private var resizeStart: (frame: NSRect, mouse: NSPoint)?

    enum SizePreset: CaseIterable {
        case small, medium, large, fullWidth
        var title: String {
            switch self {
            case .small: "小（一两句）"
            case .medium: "中（默认）"
            case .large: "大（看更多内容）"
            case .fullWidth: "整屏宽字幕条"
            }
        }
    }

    init(model: AppModel) {
        panel = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 220),
                             styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(b)?.isHidden = true
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = NSSize(width: 320, height: 90)

        let root = OverlayView(model: model,
                               onDrag: { [weak self] dragging in self?.drag(dragging) },
                               onHide: { [weak self] in self?.hide() },
                               onQuit: { [weak model] in model?.requestQuit() },
                               onResize: { [weak self] dragging in self?.resize(dragging) })
        let host = FirstMouseHostingView(rootView: root)
        host.sizingOptions = []          // the window size is the user's, not SwiftUI's
        panel.contentView = host

        if !panel.setFrameUsingName("LectureFloatPanel") { moveToDefaultPosition() }
        panel.setFrameAutosaveName("LectureFloatPanel")
    }

    var isVisible: Bool { panel.isVisible }
    func hide() { panel.orderOut(nil) }
    func toggleVisible() { isVisible ? hide() : show() }

    func show() {
        ensureOnScreen()
        panel.orderFrontRegardless()
    }

    /// Bottom-center of the main screen.
    private func moveToDefaultPosition() {
        guard let vf = NSScreen.main?.visibleFrame else { return }
        let w = min(720, vf.width - 40), h = min(220, vf.height / 3)
        panel.setFrame(NSRect(x: vf.midX - w / 2, y: vf.minY + 60, width: w, height: h), display: true)
    }

    /// A remembered position can end up off-screen (external monitor unplugged, resolution changed).
    private func ensureOnScreen() {
        let f = panel.frame
        let visibleEnough = NSScreen.screens.contains { s in
            let i = s.visibleFrame.intersection(f)
            return i.width >= 120 && i.height >= 60
        }
        if !visibleEnough { moveToDefaultPosition() }
    }

    /// Locked = clicks go through to whatever is underneath.
    func setLocked(_ locked: Bool) { panel.ignoresMouseEvents = locked }

    /// Ask screen sharing / recording apps to leave the panel out (not every app honours this).
    func setHideFromCapture(_ hide: Bool) { panel.sharingType = hide ? .none : .readOnly }

    // MARK: Size

    /// Bottom-right grip: the top-left corner stays put.
    private func resize(_ dragging: Bool) {
        guard dragging else { resizeStart = nil; return }
        let mouse = NSEvent.mouseLocation
        if resizeStart == nil { resizeStart = (panel.frame, mouse) }
        guard let s = resizeStart else { return }
        let w = max(panel.minSize.width, s.frame.width + mouse.x - s.mouse.x)
        let h = max(panel.minSize.height, s.frame.height - (mouse.y - s.mouse.y))
        panel.setFrame(NSRect(x: s.frame.minX, y: s.frame.maxY - h, width: w, height: h), display: true)
    }

    /// ⌃⌥= / ⌃⌥-: grow or shrink around the bottom-center, so a subtitle bar stays where it is.
    func scale(_ factor: CGFloat) {
        let f = panel.frame
        let vf = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? f
        let w = min(vf.width, max(panel.minSize.width, f.width * factor))
        let h = min(vf.height, max(panel.minSize.height, f.height * factor))
        setFrameKeepingOnScreen(NSRect(x: f.midX - w / 2, y: f.minY, width: w, height: h))
    }

    func apply(_ preset: SizePreset) {
        let f = panel.frame
        let vf = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? f
        let size: CGSize = switch preset {
        case .small: CGSize(width: 520, height: 130)
        case .medium: CGSize(width: 720, height: 220)
        case .large: CGSize(width: min(1000, vf.width - 40), height: min(420, vf.height * 0.55))
        case .fullWidth: CGSize(width: vf.width - 40, height: 150)
        }
        let x = preset == .fullWidth ? vf.minX + 20 : f.midX - size.width / 2
        let y = preset == .fullWidth ? vf.minY + 20 : f.minY
        setFrameKeepingOnScreen(NSRect(origin: CGPoint(x: x, y: y), size: size))
        show()
    }

    private func setFrameKeepingOnScreen(_ target: NSRect) {
        var r = target
        if let vf = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            r.size.width = min(r.width, vf.width)
            r.size.height = min(r.height, vf.height)
            r.origin.x = min(max(r.minX, vf.minX), vf.maxX - r.width)
            r.origin.y = min(max(r.minY, vf.minY), vf.maxY - r.height)
        }
        panel.setFrame(r, display: true, animate: true)
    }

    private func drag(_ dragging: Bool) {
        guard dragging else { dragStart = nil; return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (panel.frame.origin, mouse) }
        guard let s = dragStart else { return }
        panel.setFrameOrigin(NSPoint(x: s.origin.x + mouse.x - s.mouse.x, y: s.origin.y + mouse.y - s.mouse.y))
    }
}
