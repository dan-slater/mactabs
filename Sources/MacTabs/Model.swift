import AppKit
import Foundation
import NoteJudge

/// One `.tab` file: a `---` YAML-ish frontmatter block followed by monospace text.
struct TabFile: Identifiable, Hashable {
    let url: URL
    var meta: [String: String] = [:]
    var body: String = ""
    var modified: Date = .distantPast

    var id: URL { url }

    /// A play-mode chart read from this tab's ASCII staves (nil for chord sheets).
    var staffChart: Chart? {
        Chart.fromTab(body, title: title, artist: artist, tuning: meta["tuning"], capo: Int(meta["capo"] ?? "") ?? 0)
    }
    /// Cheap check for the icon row: at least one `e|---` style line.
    var hasStaves: Bool {
        body.range(of: #"(?m)^\s*[A-Ga-g][#b]?\s*\|+-{3,}"#, options: .regularExpression) != nil
    }
    var title: String { meta["title"] ?? url.deletingPathExtension().lastPathComponent }
    var artist: String { meta["artist"] ?? "" }
    var scroll: Double { Double(meta["scroll"] ?? "") ?? 1.0 }
    /// The web page the tab came from (the `source:` key), when it is a link.
    var sourceURL: URL? {
        guard let s = meta["source"]?.trimmingCharacters(in: .whitespaces),
              s.hasPrefix("http://") || s.hasPrefix("https://") else { return nil }
        return URL(string: s)
    }
    var sourceName: String {
        sourceURL?.host?.contains("ultimate-guitar.com") == true ? "Ultimate Guitar" : (sourceURL?.host ?? "")
    }

    /// Files with the same artist + title are versions of one song. The label comes from a
    /// `version:` key, else a trailing "(…)" in the file name, else the file name itself.
    var songKey: String { (artist + "\u{1F}" + title).lowercased().trimmingCharacters(in: .whitespaces) }
    var version: String {
        if let v = meta["version"], !v.isEmpty { return v }
        let name = url.deletingPathExtension().lastPathComponent
        if name.hasSuffix(")"), let open = name.lastIndex(of: "(") {
            let inner = name[name.index(after: open)..<name.index(before: name.endIndex)]
            if !inner.isEmpty { return String(inner) }
        }
        return name
    }

    /// Line indices of `[Section]` headers, for jumping.
    var sections: [Int] {
        body.components(separatedBy: "\n").enumerated().compactMap { i, line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("[") && t.hasSuffix("]") ? i : nil
        }
    }

    static func load(_ url: URL) -> TabFile? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var tab = TabFile(url: url)
        tab.modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let lines = text.components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if let hash = value.range(of: " #") { value = String(value[..<hash.lowerBound]).trimmingCharacters(in: .whitespaces) }
                tab.meta[key] = value
            }
            tab.body = lines[(end + 1)...].joined(separator: "\n")
        } else {
            tab.body = text
        }
        return tab
    }

    /// Rewrite the file with `scroll` updated (adds a frontmatter block if there is none).
    func saveScroll(_ value: Double) -> TabFile? {
        var meta = self.meta
        meta["scroll"] = String(format: "%.2f", value)
        let order = ["title", "artist", "version", "tuning", "capo", "bpm", "scroll", "source"]
        let keys = order.filter { meta[$0] != nil } + meta.keys.filter { !order.contains($0) }.sorted()
        let head = (["---"] + keys.map { "\($0): \(meta[$0]!)" } + ["---"]).joined(separator: "\n")
        guard (try? (head + "\n" + body).write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return TabFile.load(url)
    }
}

/// One sidebar row: every version of a song, in file-name order.
struct Song: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let versions: [TabFile]

    static func group(_ tabs: [TabFile]) -> [Song] {
        var order: [String] = []
        var byKey: [String: [TabFile]] = [:]
        for t in tabs {
            if byKey[t.songKey] == nil { order.append(t.songKey) }
            byKey[t.songKey, default: []].append(t)
        }
        return order.map { key in
            // The plain "<Artist> - <Title>.tab" comes first; "(…)" variants follow in name order.
            let vs = byKey[key]!.sorted {
                let a = $0.url.lastPathComponent, b = $1.url.lastPathComponent
                let ap = a.hasSuffix(").tab"), bp = b.hasSuffix(").tab")
                return ap != bp ? !ap : a.localizedStandardCompare(b) == .orderedAscending
            }
            return Song(id: key, title: vs[0].title, artist: vs[0].artist, versions: vs)
        }
    }
}

/// Watches the tabs folder and keeps the list fresh.
@MainActor
final class Library: ObservableObject {
    /// The folder picked in the app; `TABS_DIR` wins over it, `~/Tabs` is the default.
    static let folderKey = "library.folder"
    static let pinned = ProcessInfo.processInfo.environment["TABS_DIR"].map { URL(fileURLWithPath: $0) }

    @Published private(set) var dir: URL
    var shortDir: String { dir.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
    /// The tab the last import (or the sample) should open; the view shows it and clears this.
    @Published var toOpen: TabFile?
    /// One line about the last import or folder change, shown under the list for a while.
    @Published private(set) var notice = ""

    @Published private(set) var tabs: [TabFile] = []
    /// Play-mode charts in the same folder: `Artist - Title.chart.json`.
    @Published private(set) var charts: [URL] = []
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init() {
        let chosen = UserDefaults.standard.string(forKey: Self.folderKey).map { URL(fileURLWithPath: $0) }
        dir = Self.pinned ?? chosen ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Tabs")
        // First run: make the folder with one public-domain song in it. A chosen folder that has gone
        // (an unplugged disk) is left alone, and a sample someone deleted never comes back.
        if Self.pinned != nil || chosen == nil, !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            addSample()
        }
        reload()
        watch()
    }

    /// Read tabs from another folder from now on.
    func use(_ folder: URL) {
        dir = folder
        // A run pinned by TABS_DIR (the tests) must not change the saved choice.
        if Self.pinned == nil { UserDefaults.standard.set(folder.path, forKey: Self.folderKey) }
        reload()
        watch()
        say("reading \(shortDir)")
    }

    private func watch() {
        pending?.cancel()
        source?.cancel(); source = nil
        let fd = Darwin.open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        // A create event lands before the writer has finished the file, so an immediate read
        // sees an empty or half-written tab. Settle briefly, then read again once more later.
        src.setEventHandler { [weak self] in
            self?.pending?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.reload()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self?.reload() }
            }
            self?.pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let fresh = urls
            .filter { ["tab", "txt"].contains($0.pathExtension.lowercased()) }
            .compactMap(TabFile.load)
            .sorted { ($0.artist + $0.title).localizedCaseInsensitiveCompare($1.artist + $1.title) == .orderedAscending }
        if fresh != tabs { tabs = fresh }
        let ch = urls.filter { $0.lastPathComponent.lowercased().hasSuffix(".chart.json") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if ch != charts { charts = ch }
    }

    private func say(_ text: String) {
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in if self?.notice == text { self?.notice = "" } }
    }

    // MARK: bringing files in

    static let sampleName = "Traditional - House of the Rising Sun"

    func addSample() {
        guard let url = Bundle.main.url(forResource: Self.sampleName, withExtension: "tab") else { return }
        add([url])
    }

    /// Copy tab files into the folder as UTF-8 `.tab` files (charts as they are). Nothing is ever
    /// overwritten: the same text again just opens the copy already there, a different text under
    /// the same name becomes "<name> (2).tab", which the list shows as a version of that song.
    func add(_ urls: [URL]) {
        var added: [URL] = [], known: [URL] = [], bad: [String] = []
        let fm = FileManager.default
        for url in urls {
            let file = url.lastPathComponent
            let isChart = file.lowercased().hasSuffix(".chart.json")
            guard isChart || ["tab", "txt"].contains(url.pathExtension.lowercased()),
                  let raw = try? Data(contentsOf: url), raw.count < 2_000_000 else { bad.append(file); continue }
            if url.deletingLastPathComponent().resolvingSymlinksInPath().path == dir.resolvingSymlinksInPath().path { known.append(url); continue }
            let ext = isChart ? ".chart.json" : ".tab"
            let stem = isChart ? String(file.dropLast(ext.count)) : url.deletingPathExtension().lastPathComponent
            let data: Data
            if isChart {
                guard (try? Chart(url: url))?.steps.isEmpty == false else { bad.append(file); continue }
                data = raw
            } else {
                guard let text = Self.decode(raw) else { bad.append(file); continue }
                data = Data(Self.titled(text, stem: stem).utf8)
            }
            var target = dir.appendingPathComponent(stem + ext), n = 2
            while fm.fileExists(atPath: target.path), (try? Data(contentsOf: target)) != data {
                target = dir.appendingPathComponent("\(stem) (\(n))\(ext)"); n += 1
            }
            if fm.fileExists(atPath: target.path) { known.append(target); continue }
            do { try data.write(to: target, options: .withoutOverwriting); added.append(target) } catch { bad.append(file) }
        }
        reload()
        if let first = (added + known).first(where: { $0.pathExtension == "tab" || $0.pathExtension == "txt" }) {
            toOpen = tabs.first { $0.url.lastPathComponent == first.lastPathComponent }
        }
        var parts: [String] = []
        if !added.isEmpty { parts.append("added \(added.count) file\(added.count == 1 ? "" : "s")") }
        if !known.isEmpty { parts.append("\(known.count) already here") }
        if !bad.isEmpty { parts.append("could not read \(bad.prefix(2).joined(separator: ", "))\(bad.count > 2 ? " and \(bad.count - 2) more" : "") (.tab, .txt or .chart.json)") }
        say(parts.joined(separator: ", "))
    }

    /// Tabs saved from the web are often not UTF-8. Nil for something that is not text.
    static func decode(_ d: Data) -> String? {
        let text: String?
        if d.starts(with: [0xFF, 0xFE]) || d.starts(with: [0xFE, 0xFF]) { text = String(data: d, encoding: .utf16) }
        else if d.contains(0) { return nil }
        else { text = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .windowsCP1252) ?? String(data: d, encoding: .isoLatin1) }
        guard var t = text else { return nil }
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        t = t.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : t
    }

    /// "Artist - Title.txt" with no frontmatter gets its artist and title from the name.
    static func titled(_ text: String, stem: String) -> String {
        guard !text.hasPrefix("---\n"), let dash = stem.range(of: " - ") else { return text }
        let artist = stem[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
        var title = stem[dash.upperBound...].trimmingCharacters(in: .whitespaces)
        if title.hasSuffix(")"), let open = title.range(of: " (", options: .backwards) { title = String(title[..<open.lowerBound]) }
        guard !artist.isEmpty, !title.isEmpty else { return text }
        return "---\ntitle: \(title)\nartist: \(artist)\n---\n" + text
    }

    static func chartName(_ url: URL) -> String { String(url.lastPathComponent.dropLast(".chart.json".count)) }

    /// The chart for a song, by file name: "Artist - Title" or just "Title".
    func chart(for tab: TabFile?) -> URL? {
        guard let tab else { return nil }
        let keys = [tab.artist.isEmpty ? tab.title : "\(tab.artist) - \(tab.title)", tab.title].map { $0.lowercased() }
        return charts.first { keys.contains(Self.chartName($0).lowercased()) }
    }
}

/// The two file dialogs (File menu, Settings, the empty library).
@MainActor
enum Panels {
    static func importTabs(into library: Library) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.message = "Pick .tab, .txt or .chart.json files to copy into \(library.shortDir)"
        p.prompt = "Import"
        if p.runModal() == .OK { library.add(p.urls) }
    }

    static func chooseFolder(for library: Library) {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.directoryURL = library.dir
        p.message = "MacTabs reads every tab in this folder. Nothing is moved."
        p.prompt = "Use This Folder"
        if p.runModal() == .OK, let url = p.url { library.use(url) }
    }
}
