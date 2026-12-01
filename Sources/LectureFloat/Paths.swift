import Foundation

struct Course: Identifiable, Hashable {
    let id: String      // "" = general AI glossary only; otherwise the file stem under terms/glossaries
    let name: String
}

/// ~/Library/Application Support/LectureFloat/{terms, Records}
enum Paths {
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("LectureFloat", isDirectory: true)
    static var terms: URL { support.appendingPathComponent("terms", isDirectory: true) }
    static var courseDir: URL { terms.appendingPathComponent("glossaries", isDirectory: true) }
    static var records: URL { support.appendingPathComponent("Records", isDirectory: true) }

    /// Copy the bundled glossaries/correction tables on first run. Never overwrites the user's edits.
    static func installDefaults() {
        let fm = FileManager.default
        try? fm.createDirectory(at: courseDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: records, withIntermediateDirectories: true)
        let candidates = [Bundle.main.resourceURL?.appendingPathComponent("defaults"), URL(fileURLWithPath: fm.currentDirectoryPath)]
        guard let src = candidates.compactMap({ $0 }).first(where: { fm.fileExists(atPath: $0.appendingPathComponent("glossary.tsv").path) }) else { return }
        let courseFiles = (try? fm.contentsOfDirectory(atPath: src.appendingPathComponent("glossaries").path)) ?? []
        for rel in ["glossary.tsv", "corrections.tsv"] + courseFiles.filter { $0.hasSuffix(".tsv") }.map({ "glossaries/" + $0 }) {
            let dst = terms.appendingPathComponent(rel)
            if !fm.fileExists(atPath: dst.path) { try? fm.copyItem(at: src.appendingPathComponent(rel), to: dst) }
        }
    }

    static let general = Course(id: "", name: "通用 AI 术语")

    static func courses() -> [Course] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: courseDir.path)) ?? []
        let list = files.filter { $0.hasSuffix(".tsv") && !$0.hasSuffix(".corrections.tsv") }.sorted().map { file -> Course in
            let id = String(file.dropLast(4))
            return Course(id: id, name: displayName(of: courseDir.appendingPathComponent(file)) ?? id)
        }
        return [general] + list
    }

    /// First line like "# 课程术语表：图数据库 / Graph Data Science（…" → "图数据库 / Graph Data Science"
    private static func displayName(of url: URL) -> String? {
        guard let first = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").first,
              let colon = first.firstIndex(where: { $0 == "：" || $0 == ":" }) else { return nil }
        var name = first[first.index(after: colon)...]
        if let paren = name.firstIndex(where: { $0 == "（" || $0 == "(" }) { name = name[..<paren] }
        let s = name.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    static func glossaries(for course: String) -> [String] {
        var paths = [terms.appendingPathComponent("glossary.tsv").path]
        if !course.isEmpty { paths.append(courseDir.appendingPathComponent(course + ".tsv").path) }
        return paths.filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func corrections(for course: String) -> [String] {
        var paths = [terms.appendingPathComponent("corrections.tsv").path]
        if !course.isEmpty { paths.append(courseDir.appendingPathComponent(course + ".corrections.tsv").path) }
        return paths.filter { FileManager.default.fileExists(atPath: $0) }
    }
}
