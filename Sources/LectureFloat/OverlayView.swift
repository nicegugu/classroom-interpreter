import LectureCore
import SwiftUI

/// The floating subtitle window's content. Always light text on a dark translucent plate, like video subtitles.
struct OverlayView: View {
    @ObservedObject var model: AppModel
    var onDrag: (Bool) -> Void = { _ in }    // true while dragging, false at the end
    var onHide: () -> Void = {}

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
                    if hovering && !model.locked { Toolbar(model: model, onHide: onHide) }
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

/// Newest sentences at the bottom; older ones scroll off the top.
struct CardView: View {
    @ObservedObject var model: AppModel
    let chineseOnly: Bool

    var body: some View {
        let fs = model.fontSize
        VStack(alignment: .leading, spacing: fs * 0.5) {
            ForEach(model.visibleLines.suffix(8)) { line in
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
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .clipped()
        .shadow(color: .black.opacity(0.55), radius: 1.5, y: 1)
        .animation(.easeOut(duration: 0.18), value: model.visibleLines)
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

    var body: some View {
        HStack(spacing: 1) {
            button(model.isRecording ? "stop.fill" : "play.fill", model.isRecording ? "停止并保存 ⌃⌥S" : "开始录音 ⌃⌥S") { model.toggleRecording() }
                .disabled(model.isBusy)
            button("rectangle.3.group", "切换样式：\(model.mode.next.title)") { model.mode = model.mode.next }
            button("textformat.size.smaller", "字号减小") { model.fontSize = max(12, model.fontSize - 2) }
            button("textformat.size.larger", "字号增大") { model.fontSize = min(48, model.fontSize + 2) }
            button(model.showEnglish ? "character.bubble.fill" : "character.bubble", model.showEnglish ? "隐藏英文原文" : "显示英文原文") { model.showEnglish.toggle() }
            button("lock.open", "锁定：鼠标穿透（⌃⌥L 解锁）") { model.locked = true }
            button("xmark", "隐藏悬浮窗（⌃⌥F 显示）") { onHide() }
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
