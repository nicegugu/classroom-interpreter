import LectureCore
import SwiftUI

/// The floating subtitle window's content. Always light text on a dark translucent plate, like video subtitles.
struct OverlayView: View {
    @ObservedObject var model: AppModel
    var onDrag: (Bool) -> Void = { _ in }    // true while dragging, false at the end
    var onHide: () -> Void = {}         // hide the overlay; the app keeps running in the background
    var onQuit: () -> Void = {}         // quit the app (saves first) and show the record in Finder

    // Note: no @State here — it's a macro, and the SwiftUI macro plugin only ships with Xcode.
    private var hovering: Bool { model.hovering }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(model.bgOpacity))
            content
                .padding(.horizontal, 18)
                .padding(.top, 24)
                .padding(.bottom, 12)
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    StatusBadge(model: model)
                    Spacer(minLength: 8)
                    if hovering && !model.locked { Toolbar(model: model, onHide: onHide, onQuit: onQuit) }
                }
                Spacer(minLength: 0)
                if let b = model.banner { BannerView(text: b, model: model) }
            }
            .padding(7)
        }
        .contentShape(Rectangle())
        .onHover { model.hovering = $0 }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in onDrag(true) }
                .onEnded { _ in onDrag(false) }
        )
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var content: some View {
        if case .starting(let msg) = model.phase {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(msg).font(.system(size: 14)).foregroundStyle(.white.opacity(0.8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.visibleLines.isEmpty && model.partial.isEmpty {
            Placeholder(model: model)
        } else {
            switch model.mode {
            case .card: CardView(model: model, chineseOnly: false)
            case .chineseOnly: CardView(model: model, chineseOnly: true)
            case .subtitle: SubtitleView(model: model)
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

    var body: some View {
        GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    lines
                        .frame(minHeight: geo.size.height, alignment: .bottomLeading)   // few lines → sit at the bottom
                        .padding(.trailing, 8)                                           // room for the scroller
                }
                .scrollIndicators(.automatic)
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
                .onChange(of: model.fontSize) { follow(proxy) }
                .overlay(alignment: .bottomTrailing) {
                    if !model.followLive {
                        Button {
                            model.followLive = true
                            proxy.scrollTo("bottom", anchor: .bottom)
                        } label: {
                            Label("回到最新", systemImage: "arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.22), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .padding(.trailing, 12)
                    }
                }
            }
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        if model.followLive { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private var lines: some View {
        let fs = model.fontSize
        return VStack(alignment: .leading, spacing: fs * 0.5) {
            ForEach(model.visibleLines) { line in
                VStack(alignment: .leading, spacing: 3) {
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

    var body: some View {
        let fs = model.fontSize
        let latest = model.visibleLines.last(where: { $0.zh != nil }) ?? model.visibleLines.last
        VStack(spacing: 6) {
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
    var body: some View {
        VStack(spacing: 6) {
            Text("课堂同传").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
            Text("术语表：\(model.course.name)").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
            Text("点右上角 ▶ 或按 ⌃⌥S 开始录音").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Chrome

struct StatusBadge: View {
    @ObservedObject var model: AppModel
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
        .font(.system(size: 11))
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
