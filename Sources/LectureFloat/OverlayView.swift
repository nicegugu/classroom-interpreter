import LectureCore
import SwiftUI

/// The floating subtitle window's content. Always light text on a dark translucent plate, like video subtitles.
struct OverlayView: View {
    @ObservedObject var model: AppModel
    var onDrag: (Bool) -> Void = { _ in }    // true while dragging, false at the end
    var onHide: () -> Void = {}         // hide the overlay; the app keeps running in the background
    var onQuit: () -> Void = {}         // quit the app (saves first) and show the record in Finder
    var onResize: (Bool) -> Void = { _ in }  // bottom-right grip: true while dragging

    // Note: no @State here — it's a macro, and the SwiftUI macro plugin only ships with Xcode.
    private var hovering: Bool { model.hovering }

    /// Text and spacing shrink with the window below the default 720×220 (down to 55%), so a small window
    /// still shows whole lines instead of a clipped piece of one.
    static func scale(for size: CGSize) -> CGFloat {
        min(1, max(0.55, min(size.height / 220, size.width / 620)))
    }

    var body: some View {
        GeometryReader { geo in
            body(scale: Self.scale(for: geo.size))
        }
        .environment(\.colorScheme, .dark)
    }

    private func body(scale s: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(model.bgOpacity))
            content(scale: s)
                .padding(.horizontal, max(10, 18 * s))
                .padding(.top, max(21, 24 * s))
                .padding(.bottom, max(6, 12 * s))
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    let toolbar = hovering && !model.locked
                    if !toolbar { StatusBadge(model: model, scale: s) }   // the toolbar takes the row while it's shown
                    Spacer(minLength: 4)
                    if toolbar { Toolbar(model: model, onHide: onHide, onQuit: onQuit) }
                }
                Spacer(minLength: 0)
                ZStack(alignment: .bottomTrailing) {
                    HStack {
                        Spacer(minLength: 0)
                        if let b = model.banner { BannerView(text: b, model: model) }
                        Spacer(minLength: 0)
                    }
                    if hovering && !model.locked { ResizeGrip(onResize: onResize) }
                }
            }
            .padding(7)
            if model.showHelp { HelpView(model: model) }
        }
        .contentShape(Rectangle())
        .onHover { model.hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in onDrag(true) }
                .onEnded { _ in onDrag(false) }
        )
    }

    @ViewBuilder private func content(scale s: CGFloat) -> some View {
        let fs = model.fontSize * s
        if case .starting(let msg) = model.phase {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(msg).font(.system(size: max(11, 14 * s))).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.visibleLines.isEmpty && model.partial.isEmpty {
            Placeholder(model: model, scale: s)
        } else {
            switch model.mode {
            case .card: CardView(model: model, chineseOnly: false, fs: fs, compact: s < 0.8)
            case .chineseOnly: CardView(model: model, chineseOnly: true, fs: fs, compact: s < 0.8)
            case .subtitle: SubtitleView(model: model, fs: fs)
            }
        }
    }
}

// MARK: - Modes

struct ScrollState: Equatable {
    var offset: CGFloat
    var contentHeight: CGFloat
    var atBottom: Bool
}

/// The whole lecture so far, scrollable. Follows the newest line; scroll up to read back,
/// scroll to the bottom (or press "回到最新") to follow again.
struct CardView: View {
    @ObservedObject var model: AppModel
    let chineseOnly: Bool
    let fs: CGFloat            // effective font size (user setting × window scale)
    let compact: Bool          // small window: icon-only "回到最新"

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    lines
                        .frame(minHeight: geo.size.height, alignment: .bottomLeading)   // few lines → sit at the bottom
                        .padding(.trailing, 8)                                           // room for the scroller
                }
                .scrollIndicators(.automatic)
                .mask(alignment: .top) {                                     // a line cut off at the top fades out
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: max(6, fs * 0.6))
                        Rectangle()
                    }
                }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }   // start at the newest; later moves are ours (follow) or the user's
                .onScrollGeometryChange(for: ScrollState.self) { g in
                    ScrollState(offset: g.contentOffset.y, contentHeight: g.contentSize.height,
                                atBottom: g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 24)
                } action: { old, new in
                    if AppModel.debugScroll { print("scroll", old, "→", new, "follow", model.followLive) }
                    model.scrolledToBottom = new.atBottom
                    if new.atBottom {
                        if !model.followLive { model.followLive = true }        // back at the newest line → follow again
                    } else if abs(new.contentHeight - old.contentHeight) < 1 && new.offset < old.offset - 1 {
                        model.followLive = false                                 // content unchanged but moved up → user is reading back
                    }
                    // Content grew while following: keep following; onChange below scrolls to the new bottom.
                    // (Judged from positions, not scroll phases: a plain mouse wheel doesn't report phases.)
                }
                .onChange(of: model.visibleLines) { follow(proxy) }
                .onChange(of: model.partial) { follow(proxy) }
                .onChange(of: fs) { follow(proxy) }                 // font or window size changed
                .onChange(of: geo.size) { follow(proxy) }
                .overlay(alignment: .bottomTrailing) {
                    if !model.followLive {
                        Button {
                            model.followLive = true
                            proxy.scrollTo("bottom", anchor: .bottom)
                        } label: {
                            Group {
                                if compact { Image(systemName: "arrow.down") } else { Label("回到最新", systemImage: "arrow.down") }
                            }
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, compact ? 6 : 9)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.25)))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .help("回到最新，继续自动跟随")
                        .padding(.trailing, compact ? 22 : 30)       // clear of the resize grip in the corner
                    }
                }
            }
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        if model.followLive { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: fs * 0.5) {
            ForEach(model.visibleLines) { line in
                VStack(alignment: .leading, spacing: max(1, fs * 0.15)) {
                    let untranslated = line.done && line.zh == nil
                    if (model.showEnglish && !chineseOnly) || untranslated {
                        Text(line.en)
                            .font(.system(size: fs * 0.68))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    if let zh = line.zh {
                        Text(zh)
                            .font(.system(size: fs, weight: .medium))
                            .foregroundStyle(.white)
                    } else if !line.done {
                        Text(chineseOnly ? line.en : "…")
                            .font(.system(size: chineseOnly ? fs * 0.68 : fs))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !model.partial.isEmpty {
                Text(model.partial)
                    .font(.system(size: fs * 0.68))
                    .italic()
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Color.clear.frame(height: 1).id("bottom")
        }
        .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
    }
}

/// One sentence at a time, centered, like movie subtitles.
struct SubtitleView: View {
    @ObservedObject var model: AppModel
    let fs: CGFloat

    var body: some View {
        let latest = model.visibleLines.last(where: { $0.zh != nil }) ?? model.visibleLines.last
        VStack(spacing: fs * 0.3) {
            Text(latest?.zh ?? latest?.en ?? "…")
                .font(.system(size: fs * 1.1, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if model.showEnglish {
                Text(model.partial.isEmpty ? (latest?.en ?? "") : model.partial)
                    .font(.system(size: fs * 0.68))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
    }
}

struct Placeholder: View {
    @ObservedObject var model: AppModel
    let scale: CGFloat
    var body: some View {
        VStack(spacing: 6 * scale) {
            Text("课堂同传").font(.system(size: max(12, 17 * scale), weight: .semibold)).foregroundStyle(.white)
            Text("术语表：\(model.course.name) · 音频：\(model.useSystemAudio ? "电脑声音" : "麦克风") · 识别：\(model.engineName)")
                .font(.system(size: max(10, 12 * scale))).foregroundStyle(.white.opacity(0.6))
            Text("点右上角 ▶ 或按 ⌃⌥S 开始录音").font(.system(size: max(10, 12 * scale))).foregroundStyle(.white.opacity(0.6))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Chrome

struct StatusBadge: View {
    @ObservedObject var model: AppModel
    var scale: CGFloat = 1
    var body: some View {
        HStack(spacing: 6) {
            switch model.phase {
            case .recording:
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Text(clockString(model.elapsed)).monospacedDigit()
                LevelBar(level: model.level)
            case .stopping:
                ProgressView().controlSize(.mini)
                Text("正在保存…")
            default:
                EmptyView()
            }
            if model.locked { Image(systemName: "lock.fill").font(.system(size: 9)) }
        }
        .font(.system(size: max(9, 11 * scale)))
        .foregroundStyle(.white.opacity(0.65))
    }
}

struct LevelBar: View {
    let level: Double
    var body: some View {
        HStack(spacing: 1.5) {
            ForEach(0..<6, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Double(i) < level * 6 ? Color.green.opacity(0.85) : Color.white.opacity(0.2))
                    .frame(width: 3, height: 4 + CGFloat(i) * 1.4)
            }
        }
        .frame(height: 12, alignment: .bottom)
    }
}

struct Toolbar: View {
    @ObservedObject var model: AppModel
    let onHide: () -> Void
    let onQuit: () -> Void

    var body: some View {
        HStack(spacing: 1) {
            button(model.isRecording ? "stop.fill" : "play.fill", model.isRecording ? "停止并保存 ⌃⌥S" : "开始录音 ⌃⌥S") { model.toggleRecording() }
                .disabled(model.isBusy)
            button("rectangle.3.group", "切换样式：\(model.mode.next.title)") { model.mode = model.mode.next }
            button("textformat.size.smaller", "字号减小") { model.fontSize = max(12, model.fontSize - 2) }
            button("textformat.size.larger", "字号增大") { model.fontSize = min(48, model.fontSize + 2) }
            button(model.showEnglish ? "character.bubble.fill" : "character.bubble", model.showEnglish ? "隐藏英文原文" : "显示英文原文") { model.showEnglish.toggle() }
            button("character.book.closed", "术语表：查看 / 搜索 / 添加 / 导入") { model.openTermsWindow?() }
            button("keyboard", "快捷键与按钮说明") { model.showHelp.toggle() }
            button("lock.open", "锁定：鼠标穿透（⌃⌥L 解锁）") { model.locked = true }
            button("eye.slash", "隐藏悬浮窗，后台继续运行（按 ⌃⌥F 或再次打开 App 显示）") { onHide() }
            button("power", model.isRecording ? "退出软件（录音中：再点一次确认，会先保存），并打开记录所在文件夹" : "退出软件，并打开记录所在文件夹") { onQuit() }
        }
        .padding(3)
        .background(Color.black.opacity(0.55), in: Capsule())
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.9))
        .help(help)
    }
}

struct BannerView: View {
    let text: String
    @ObservedObject var model: AppModel
    var body: some View {
        HStack(spacing: 8) {
            Text(text).lineLimit(2)
            if model.lastRecord != nil && text.hasPrefix("已保存") {
                Button("打开") { model.openLastRecord() }.buttonStyle(.plain).foregroundStyle(.white).underline()
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.16), in: Capsule())
    }
}

/// Bottom-right handle: drag to resize the floating window (the window edges work too).
struct ResizeGrip: View {
    let onResize: (Bool) -> Void
    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white.opacity(0.75))
            .frame(width: 22, height: 22)
            .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: .bottomTrailing))
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { _ in onResize(true) }
                    .onEnded { _ in onResize(false) }
            )
            .help("拖动调整悬浮窗大小（也可以拖窗口边缘，或按 ⌃⌥= 放大、⌃⌥- 缩小）")
    }
}

/// Shortcuts and what every toolbar button does. Opened with the ⌨ button or from the menu bar.
struct HelpView: View {
    @ObservedObject var model: AppModel

    static let shortcuts: [(String, String)] = [
        ("⌃⌥S", "开始录音 / 停止并保存"),
        ("⌃⌥F", "显示 / 隐藏悬浮窗（隐藏后在后台继续运行、继续录音）"),
        ("⌃⌥L", "锁定 / 解锁悬浮窗（锁定后鼠标点击会穿透到下面的窗口）"),
        ("⌃⌥=", "放大悬浮窗"),
        ("⌃⌥-", "缩小悬浮窗"),
    ]
    static let buttons: [(String, String)] = [
        ("play.fill", "开始录音；录音中变成 ■，点一下停止并保存"),
        ("rectangle.3.group", "切换样式：双语卡片 → 字幕条 → 只显示中文"),
        ("textformat.size.smaller", "字号减小"),
        ("textformat.size.larger", "字号增大"),
        ("character.bubble", "显示 / 隐藏英文原文"),
        ("character.book.closed", "术语表：查看、搜索、添加、导入专业术语"),
        ("keyboard", "打开这张说明"),
        ("lock.open", "锁定（鼠标穿透），按 ⌃⌥L 解锁"),
        ("eye.slash", "隐藏悬浮窗，后台继续运行"),
        ("power", "退出：先保存，再在访达里选中最新的记录"),
    ]

    var body: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.06))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    section("快捷键", note: "在任何 App 里都能用 · ⌃ = Control，⌥ = Option")
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        ForEach(Self.shortcuts, id: \.0) { key, text in
                            GridRow {
                                Text(key).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                                Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                            }
                        }
                    }
                    section("工具栏按钮", note: "鼠标移到悬浮窗上出现，从左到右")
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        ForEach(Self.buttons, id: \.0) { symbol, text in
                            GridRow {
                                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 20)
                                Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                            }
                        }
                    }
                    section("其他", note: nil)
                    Text("拖动空白处移动悬浮窗 · 拖右下角 ↘ 或窗口边缘调整大小 · 双语卡片可以滚动回看，往上翻时点「回到最新」继续跟随")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button { model.showHelp = false } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 16))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .padding(9)
            .help("关闭说明")
        }
        .foregroundStyle(.white)
    }

    private func section(_ title: String, note: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold))
            if let note { Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)) }
        }
    }
}
