import AppKit
import Carbon.HIToolbox
import Combine
import LectureCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let model = AppModel()
    private var panel: PanelController!
    private var terms: TermsWindowController!
    private var statusItem: NSStatusItem!
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Paths.installDefaults()
        panel = PanelController(model: model)
        panel.show()
        terms = TermsWindowController(model: model)
        model.openTermsWindow = { [weak self] in self?.terms.show() }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        HotKeys.register(id: 1, keyCode: kVK_ANSI_S) { [weak self] in self?.model.toggleRecording() }
        HotKeys.register(id: 2, keyCode: kVK_ANSI_F) { [weak self] in self?.panel.toggleVisible() }
        HotKeys.register(id: 3, keyCode: kVK_ANSI_L) { [weak self] in
            guard let self else { return }
            self.model.locked.toggle()
            if !self.model.locked { self.panel.show() }
        }
        HotKeys.register(id: 4, keyCode: kVK_ANSI_Equal) { [weak self] in self?.panel.scale(1.15) }
        HotKeys.register(id: 5, keyCode: kVK_ANSI_Minus) { [weak self] in self?.panel.scale(1 / 1.15) }

        model.$locked.sink { [weak self] in self?.panel.setLocked($0) }.store(in: &bag)
        model.$hideFromCapture.sink { [weak self] in self?.panel.setHideFromCapture($0) }.store(in: &bag)
        model.$phase.sink { [weak self] in self?.updateIcon($0) }.store(in: &bag)
    }

    /// Opening the app again (double-click, Spotlight, `open`) while it's already running.
    /// It has no Dock icon and its menu bar icon can hide behind the notch, so this must always bring the panel back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        model.locked = false
        panel.show()
        return true
    }

    /// Any quit (including logout/shutdown): never lose a lecture — finish recording and saving first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.isRecording || model.phase == .stopping else { return .terminateNow }
        Task {
            if model.isRecording { await model.stop() }
            while model.phase == .stopping { try? await Task.sleep(for: .milliseconds(100)) }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func updateIcon(_ phase: AppModel.Phase) {
        let name = phase == .recording ? "record.circle.fill" : "captions.bubble"
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "课堂同传")
        img?.isTemplate = phase != .recording
        statusItem.button?.image = img
        statusItem.button?.contentTintColor = phase == .recording ? .systemRed : nil
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let m = model

        let rec = item(m.isRecording ? "停止并保存" : "开始录音", #selector(toggleRecording), key: "s")
        rec.isEnabled = !m.isBusy
        menu.addItem(rec)
        if m.isRecording {
            menu.addItem(disabled("录音中 \(LectureCoreClock.string(m.elapsed)) · \(m.course.name)"))
        }
        let sources = [
            item("麦克风（线下上课）", #selector(setSource(_:)), on: !m.useSystemAudio, value: false),
            item("电脑声音（网课、录播、视频）", #selector(setSource(_:)), on: m.useSystemAudio, value: true),
        ]
        if m.isRecording || m.isBusy { sources.forEach { $0.isEnabled = false } }
        menu.addItem(submenu("音频来源：\(m.useSystemAudio ? "电脑声音" : "麦克风")", sources))
        menu.addItem(item("麦克风自动增益（离讲台远时更清楚）", #selector(toggleAutoGain), on: m.autoGain))
        let engines = [
            item("系统识别（快、省电）", #selector(setEngine(_:)), on: m.engine != "whisper", value: "speech"),
            item(WhisperServer.isInstalled ? "Whisper（更准，多占约 1GB 内存）" : "Whisper（未安装）",
                 #selector(setEngine(_:)), on: m.engine == "whisper", value: "whisper"),
        ]
        if m.isRecording || m.isBusy { engines.forEach { $0.isEnabled = false } }
        if !WhisperServer.isInstalled { engines[1].isEnabled = false }
        menu.addItem(submenu("识别引擎：\(m.engineName)", engines))
        menu.addItem(.separator())

        menu.addItem(item("显示悬浮窗", #selector(toggleVisible), key: "f", on: panel.isVisible))
        menu.addItem(item("锁定悬浮窗（鼠标穿透）", #selector(toggleLock), key: "l", on: m.locked))
        menu.addItem(submenu("悬浮窗大小", [
            item("放大", #selector(enlarge), key: "="),
            item("缩小", #selector(shrink), key: "-"),
            .separator(),
        ] + PanelController.SizePreset.allCases.enumerated().map { i, p in
            item(p.title, #selector(applyPreset(_:)), value: i)
        }))
        menu.addItem(submenu("显示样式", DisplayMode.allCases.map { mode in
            item(mode.title, #selector(setMode(_:)), on: m.mode == mode, value: mode.rawValue)
        }))
        menu.addItem(submenu("字号", [14, 16, 18, 20, 24, 28, 32, 40].map { size in
            item("\(size)", #selector(setFontSize(_:)), on: Int(m.fontSize) == size, value: size)
        }))
        menu.addItem(submenu("背景不透明度", [0.3, 0.45, 0.6, 0.75, 0.9].map { v in
            item("\(Int(v * 100))%", #selector(setOpacity(_:)), on: abs(m.bgOpacity - v) < 0.01, value: v)
        }))
        menu.addItem(item("显示英文原文", #selector(toggleEnglish), on: m.showEnglish))
        menu.addItem(item("共享屏幕时隐藏悬浮窗", #selector(toggleCapture), on: m.hideFromCapture))
        menu.addItem(.separator())

        var courseItems = Paths.courses().map { c in
            item(c.name, #selector(setCourse(_:)), on: m.courseID == c.id, value: c.id)
        }
        if m.isRecording { courseItems.forEach { $0.isEnabled = false } }
        courseItems.append(.separator())
        courseItems.append(item("打开术语表文件夹…", #selector(openTerms)))
        menu.addItem(submenu("课程术语表：\(m.course.name)", courseItems))
        menu.addItem(item("术语表管理（查看 / 导入）…", #selector(showTermsWindow)))
        menu.addItem(item("快捷键与按钮说明…", #selector(showHelp)))
        menu.addItem(.separator())

        let last = item("打开最近的记录", #selector(openLast))
        last.isEnabled = m.lastRecord != nil
        menu.addItem(last)
        menu.addItem(item("打开记录文件夹", #selector(openRecords)))
        menu.addItem(.separator())
        menu.addItem(item("退出并打开记录文件夹", #selector(quit), key: "q", modifiers: [.command]))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = [.control, .option],
                      on: Bool = false, value: Any? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { it.keyEquivalentModifierMask = modifiers }
        it.target = self
        it.state = on ? .on : .off
        it.representedObject = value
        return it
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        items.forEach { sub.addItem($0) }
        parent.submenu = sub
        return parent
    }

    @objc private func toggleRecording() { model.toggleRecording() }
    @objc private func toggleVisible() { panel.toggleVisible() }
    @objc private func setSource(_ s: NSMenuItem) { if let v = s.representedObject as? Bool { model.useSystemAudio = v } }
    @objc private func toggleAutoGain() { model.autoGain.toggle() }
    @objc private func setEngine(_ s: NSMenuItem) { if let v = s.representedObject as? String { model.engine = v } }

    func applicationWillTerminate(_ notification: Notification) { WhisperServer.shared.stop() }
    @objc private func enlarge() { panel.scale(1.15) }
    @objc private func shrink() { panel.scale(1 / 1.15) }
    @objc private func applyPreset(_ s: NSMenuItem) {
        if let i = s.representedObject as? Int { panel.apply(PanelController.SizePreset.allCases[i]) }
    }
    @objc private func showTermsWindow() { terms.show() }
    @objc private func showHelp() { model.locked = false; panel.show(); model.showHelp = true }
    @objc private func toggleLock() { model.locked.toggle(); if !model.locked { panel.show() } }
    @objc private func toggleEnglish() { model.showEnglish.toggle() }
    @objc private func toggleCapture() { model.hideFromCapture.toggle() }
    @objc private func setMode(_ s: NSMenuItem) { if let v = s.representedObject as? String, let m = DisplayMode(rawValue: v) { model.mode = m } }
    @objc private func setFontSize(_ s: NSMenuItem) { if let v = s.representedObject as? Int { model.fontSize = Double(v) } }
    @objc private func setOpacity(_ s: NSMenuItem) { if let v = s.representedObject as? Double { model.bgOpacity = v } }
    @objc private func setCourse(_ s: NSMenuItem) { if let v = s.representedObject as? String { model.courseID = v } }
    @objc private func openTerms() { model.openTermsFolder() }
    @objc private func openLast() { model.openLastRecord() }
    @objc private func openRecords() { model.openRecordsFolder() }
    @objc private func quit() { Task { await model.quitAndReveal() } }   // a menu click is deliberate: no second confirm
}
