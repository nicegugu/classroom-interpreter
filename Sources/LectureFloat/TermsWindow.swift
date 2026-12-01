import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State for the terms window. (ObservableObject + @Published instead of @State: no SwiftUI macros without Xcode.)
@MainActor
final class TermsViewModel: ObservableObject {
    @Published var courses: [Course] = []
    @Published var courseID: String { didSet { if oldValue != courseID { load() } } }
    @Published var activeCourseID: String
    @Published var entries: [TermEntry] = []
    @Published var corrections: [CorrectionEntry] = []
    @Published var search = ""
    @Published var selection = Set<TermEntry.ID>()
    @Published var newEN = ""
    @Published var newZH = ""
    @Published var newCourseName = ""
    @Published var message: String?
    @Published var tab = 0
    private var header: [String] = []
    private let useForRecording: (String) -> Void

    init(courseID: String, useForRecording: @escaping (String) -> Void) {
        self.courseID = courseID
        self.activeCourseID = courseID
        self.useForRecording = useForRecording
        reloadCourses()
        load()
    }

    var filtered: [TermEntry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? entries : entries.filter { $0.en.localizedCaseInsensitiveContains(q) || $0.zh.localizedCaseInsensitiveContains(q) }
    }

    func reloadCourses() { courses = Paths.courses() }

    func load() {
        let g = TermsStore.loadGlossary(TermsStore.glossaryURL(course: courseID))
        header = g.header
        entries = g.entries
        corrections = TermsStore.loadCorrections(TermsStore.correctionsURL(course: courseID))
        selection = []
        message = nil
    }

    private func save(_ note: String) {
        let h = header.isEmpty ? ["# 术语表：英文<TAB>中文译法（\"=\" 表示保留英文）"] : header
        do {
            try TermsStore.saveGlossary(TermsStore.glossaryURL(course: courseID), header: h, entries: entries)
            message = "\(note) · 下次开始录音时生效"
        } catch {
            message = "保存失败：\(error.localizedDescription)"
        }
    }

    func add() {
        let en = newEN.trimmingCharacters(in: .whitespaces)
        let zh = newZH.trimmingCharacters(in: .whitespaces)
        guard !en.isEmpty else { return }
        let r = TermsStore.merge([TermEntry(en: en, zh: zh.isEmpty ? "=" : zh)], into: &entries)
        newEN = ""
        newZH = ""
        save(r.added > 0 ? "已添加「\(en)」" : r.updated > 0 ? "已更新「\(en)」的译法" : "「\(en)」已经在表里了")
    }

    func deleteSelected() {
        let n = selection.count
        entries.removeAll { selection.contains($0.id) }
        selection = []
        save("已删除 \(n) 条")
    }

    func importFile() {
        let panel = NSOpenPanel()
        panel.title = "导入术语"
        panel.message = "每行一个术语：英文 + Tab 或逗号 + 中文译法；只写英文表示保留英文。支持 .txt / .csv / .tsv"
        panel.allowedContentTypes = [.plainText, .commaSeparatedText, .tabSeparatedText, .utf8PlainText] + [UTType(filenameExtension: "tsv")].compactMap { $0 }
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        var total = (added: 0, updated: 0, skipped: 0)
        var unreadable: [String] = []
        for url in panel.urls {
            guard let text = TermsStore.readText(url) else { unreadable.append(url.lastPathComponent); continue }
            let r = TermsStore.merge(TermsStore.parseImport(text), into: &entries)
            total = (total.added + r.added, total.updated + r.updated, total.skipped + r.skipped)
        }
        var note = "导入完成：新增 \(total.added) 条，更新 \(total.updated) 条，跳过 \(total.skipped) 条重复"
        if !unreadable.isEmpty { note += "；读不了：\(unreadable.joined(separator: "、"))" }
        save(note)
    }

    func createCourse() {
        let name = newCourseName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let id = name.replacingOccurrences(of: "[/\\\\:*?\"<>|\\s]+", with: "-", options: .regularExpression)
        let g = TermsStore.glossaryURL(course: id), c = TermsStore.correctionsURL(course: id)
        if FileManager.default.fileExists(atPath: g.path) {
            courseID = id
            message = "已经有「\(name)」这门课了"
            return
        }
        do {
            try "# 课程术语表：\(name)（英文<TAB>中文，\"=\" 保留英文）\n".write(to: g, atomically: true, encoding: .utf8)
            try "# 课程纠错表：\(name)\n# 正则（不区分大小写）<TAB>替换为[<TAB>hint]\n".write(to: c, atomically: true, encoding: .utf8)
        } catch {
            message = "新建失败：\(error.localizedDescription)"
            return
        }
        newCourseName = ""
        reloadCourses()
        courseID = id
        message = "已新建课程「\(name)」，现在可以导入或添加术语"
    }

    func setActive() {
        useForRecording(courseID)
        activeCourseID = courseID
        message = "录音将使用「\(courses.first { $0.id == courseID }?.name ?? courseID)」的术语表"
    }

    func openCorrectionsInEditor() {
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([TermsStore.correctionsURL(course: courseID)], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }

    func openFolder() { NSWorkspace.shared.open(Paths.terms) }
}

struct TermsView: View {
    @ObservedObject var vm: TermsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Picker("课程", selection: $vm.courseID) {
                    ForEach(vm.courses) { c in
                        Text(c.id == vm.activeCourseID ? "\(c.name)（录音中使用）" : c.name).tag(c.id)
                    }
                }
                .frame(maxWidth: 340)
                Button("设为录音用") { vm.setActive() }
                    .disabled(vm.courseID == vm.activeCourseID)
                Spacer()
                TextField("新课程名称", text: $vm.newCourseName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                Button("新建课程") { vm.createCourse() }
                    .disabled(vm.newCourseName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Picker("", selection: $vm.tab) {
                Text("术语表（\(vm.entries.count)）").tag(0)
                Text("纠错表（\(vm.corrections.count)）").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 280)

            if vm.tab == 0 { termsTab } else { correctionsTab }

            if let m = vm.message {
                Text(m).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 480)
    }

    private var termsTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索英文或中文", text: $vm.search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                Spacer()
                Button("导入文件…") { vm.importFile() }
                Button("删除所选") { vm.deleteSelected() }
                    .disabled(vm.selection.isEmpty)
            }
            Table(vm.filtered, selection: $vm.selection) {
                TableColumn("英文术语") { (e: TermEntry) in Text(e.en) }
                TableColumn("中文译法") { (e: TermEntry) in
                    Text(e.zhDisplay).foregroundStyle(e.keepEnglish ? .secondary : .primary)
                }
            }
            HStack {
                TextField("英文术语，例如 attention", text: $vm.newEN)
                    .textFieldStyle(.roundedBorder)
                TextField("中文译法（留空 = 保留英文）", text: $vm.newZH)
                    .textFieldStyle(.roundedBorder)
                Button("添加") { vm.add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(vm.newEN.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("导入格式：每行一个术语，「英文 + Tab 或逗号 + 中文」，只写英文表示保留英文；也认 “→”。Excel 表格另存为 CSV 就能导入。同名术语会更新译法。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var correctionsTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("识别后纠错：把经常听错的写法自动改对。「提示」类规则不直接改原文，只提醒翻译模型「这个词可能是 X」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Table(vm.corrections) {
                TableColumn("听错的写法（正则表达式）") { (c: CorrectionEntry) in
                    Text(c.pattern).font(.system(.body, design: .monospaced))
                }
                TableColumn("改为") { (c: CorrectionEntry) in Text(c.replacement) }
                TableColumn("方式") { (c: CorrectionEntry) in Text(c.hintOnly ? "提示" : "直接替换") }
                    .width(70)
            }
            HStack {
                Button("用文本编辑打开纠错表") { vm.openCorrectionsInEditor() }
                Spacer()
                Button("打开术语文件夹") { vm.openFolder() }
            }
        }
    }
}

/// One terms window at a time; brings the (Dock-less) app forward so text fields get keyboard focus.
@MainActor
final class TermsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let model: AppModel

    init(model: AppModel) { self.model = model }

    func show() {
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let vm = TermsViewModel(courseID: model.courseID) { [weak model] id in model?.courseID = id }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 540),
                         styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "术语表 · 课堂同传"
        w.contentView = NSHostingView(rootView: TermsView(vm: vm))
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { window = nil }
}
