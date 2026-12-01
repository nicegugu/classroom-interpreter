import AppKit
import SwiftUI

final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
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
                               onQuit: { [weak model] in model?.requestQuit() })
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

    private func drag(_ dragging: Bool) {
        guard dragging else { dragStart = nil; return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (panel.frame.origin, mouse) }
        guard let s = dragStart else { return }
        panel.setFrameOrigin(NSPoint(x: s.origin.x + mouse.x - s.mouse.x, y: s.origin.y + mouse.y - s.mouse.y))
    }
}
