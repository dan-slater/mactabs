import SwiftUI
import AppKit
import AVFoundation

@main
struct MacTabsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var library = Library()
    @StateObject private var player = Player()
    @StateObject private var game = Game()
    @StateObject private var tuner = Tuner()

    init() {
        // One window that quits the app when closed, so restoring windows buys nothing, and an
        // app killed with no window open would otherwise relaunch with nothing on screen.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        WindowGroup("MacTabs") {
            ContentView(library: library, player: player, game: game, tuner: tuner)
                .frame(minWidth: 800, minHeight: 500)
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Import Tabs…") { Panels.importTabs(into: library) }.keyboardShortcut("o")
                Button("Choose Tabs Folder…") { Panels.chooseFolder(for: library) }.disabled(Library.pinned != nil)
            }
            CommandMenu("Play") {
                if library.charts.isEmpty { Text("No charts: put Artist - Title.chart.json in the tabs folder") }
                ForEach(library.charts, id: \.self) { url in
                    Button(Library.chartName(url)) { game.start(url, mic: !AppDelegate.testing) }
                }
                Divider()
                Button("Leave play mode") { game.stop() }.disabled(game.chart == nil)
                Divider()
                Button(tuner.open ? "Leave the tuner" : "Tuner") {
                    if tuner.open { tuner.stop() } else { game.stop(); tuner.start(tuning: player.tab?.meta["tuning"], mic: !AppDelegate.testing) }
                }
            }
        }
        Settings { SettingsView(library: library) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// `TABS_TEST_HIDDEN=1` (the fast test run): no Dock icon, no focus, an invisible window.
    static let hidden = ProcessInfo.processInfo.environment["TABS_TEST_HIDDEN"] != nil
    /// Driven by the test FIFO: play mode starts without the mic (notes come in through the FIFO).
    static let testing = ProcessInfo.processInfo.environment["TABS_TEST_FIFO"] != nil

    func applicationDidFinishLaunching(_ n: Notification) {
        if Self.hidden { NSApp.setActivationPolicy(.accessory); return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

struct ContentView: View {
    @ObservedObject var library: Library
    @ObservedObject var player: Player
    @ObservedObject var game: Game
    @ObservedObject var tuner: Tuner
    @StateObject private var voice: Voice
    @State private var selection: String?          // Song.id
    @State private var picked: [String: URL] = [:]  // which version of each song was last open
    @State private var query = ""
    @State private var monitor: Any?
    @State private var showDesign = false
    @State private var dropping = false

    init(library: Library, player: Player, game: Game, tuner: Tuner) {
        self.library = library
        self.player = player
        self.game = game
        self.tuner = tuner
        _voice = StateObject(wrappedValue: Voice(player: player))
    }

    var songs: [Song] { Song.group(library.tabs) }

    var filtered: [Song] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? songs : songs.filter { ($0.artist + " " + $0.title).localizedCaseInsensitiveContains(q) }
    }

    var currentSong: Song? { songs.first { $0.id == selection } }

    /// Open one version of a song; remembered per song so re-selecting the row comes back to it.
    func openVersion(_ tab: TabFile) {
        picked[tab.songKey] = tab.url
        if selection != tab.songKey { selection = tab.songKey }
        player.open(tab)
    }

    func openSong(_ id: String?) {
        guard let song = songs.first(where: { $0.id == id }) else { player.open(nil); return }
        let tab = song.versions.first { $0.url == picked[song.id] } ?? song.versions[0]
        player.open(tab)
    }

    /// The version a song's row stands for: the open one, else the last picked, else the first.
    func shown(_ song: Song) -> TabFile {
        song.versions.first { $0.url == player.tab?.url }
            ?? song.versions.first { $0.url == picked[song.id] } ?? song.versions[0]
    }

    func cycleVersion() {
        guard let song = currentSong, song.versions.count > 1 else { return }
        let i = song.versions.firstIndex { $0.url == player.tab?.url } ?? 0
        let next = song.versions[(i + 1) % song.versions.count]
        openVersion(next)
        player.flash("version: \(next.version)")
    }

    var body: some View {
        NavigationSplitView {
          VStack(spacing: 0) {   // the folder label sits under the list, never over a row
            List(filtered, selection: $selection) { song in
                SongRow(song: song)
                .tag(song.id)
                .contextMenu {
                    ForEach(song.versions) { v in
                        Button { openVersion(v) } label: {
                            if v.url == player.tab?.url { Label(v.version, systemImage: "checkmark") } else { Text(v.version) }
                        }
                    }
                    Divider()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(song.versions.map(\.url)) }
                }
            }
            .accessibilityIdentifier("tabList")
            Text(library.notice.isEmpty ? library.shortDir : library.notice)
                .font(.caption2).foregroundStyle(library.notice.isEmpty ? .tertiary : .secondary).padding(6)
                .lineLimit(3).help("The tabs folder. Drop .tab or .txt files anywhere in the window to add them.")
                .frame(maxWidth: .infinity)
          }
          .searchable(text: $query, placement: .sidebar, prompt: "Filter")
          .navigationSplitViewColumnWidth(min: 180, ideal: 240)
        } detail: {
            if tuner.open {
                TunerView(tuner: tuner, readout: tuner.readout, coach: tuner.coach)
            } else if game.chart != nil {
                PlayView(game: game)
            } else if let tab = player.tab {
              VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Spacer()
                            TabActions(tab: tab, song: currentSong, player: player, voice: voice, openVersion: openVersion,
                                       canPlay: library.chart(for: tab) != nil || tab.hasStaves, play: { play() }, tune: { tune() })
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(tab.title).font(.title2.weight(.semibold)).lineLimit(1)
                            if !tab.artist.isEmpty { Text(tab.artist).font(.title3).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                    .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 2)
                HSplitView {
                    ScrollText(player: player, text: tab.body)
                    if player.showChords { ChordPanel(body_: tab.body) }
                }
              }
                .overlay(alignment: .bottom) { hud(tab) }
                // The name is shown large in the pane, so the toolbar title stays empty.
                .navigationTitle("")
                .toolbar {
                    if DesignPanel.hasForks {
                        ToolbarItem(placement: .primaryAction) {
                            Button { showDesign.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                                .help("Design options (⌘,)")
                                .popover(isPresented: $showDesign, arrowEdge: .bottom) { DesignPanel() }
                        }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label(library.tabs.isEmpty ? "No tabs yet" : "No tab open", systemImage: "guitars")
                } description: {
                    Text(library.tabs.isEmpty ? "Drop .tab or .txt files here. They are copied into \(library.shortDir)."
                         : "Pick a song on the left, or drop more .tab or .txt files here.")
                } actions: {
                    Button("Import Tabs…") { Panels.importTabs(into: library) }
                    if library.tabs.isEmpty { Button("Add a sample song") { library.addSample() } }
                    if Library.pinned == nil { Button("Choose another folder…") { Panels.chooseFolder(for: library) } }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in library.add(urls); return true } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
        .onChange(of: library.toOpen) { _, tab in if let tab { openVersion(tab); library.toOpen = nil } }
        .onChange(of: selection) { _, id in
            if player.tab?.songKey != id { openSong(id) }
        }
        .onChange(of: library.tabs) { _, tabs in
            // The folder changed: pick up an edited body for the open tab without resetting playback.
            if let cur = player.tab, let fresh = tabs.first(where: { $0.url == cur.url }), fresh.modified != cur.modified {
                let speed = player.speed
                player.tab = fresh
                player.speed = speed
            } else if let cur = player.tab, !tabs.contains(where: { $0.url == cur.url }) {
                openSong(selection)   // the open version was renamed or deleted: fall back within the song
            }
            if selection == nil, let first = Song.group(tabs).first { selection = first.id }
        }
        .onAppear {
            // Voice commands, play mode and the tuner share the mic: starting one stops the others.
            game.beforeStart = { [voice, tuner] in if voice.listening { voice.stop() }; if tuner.open { tuner.stop() } }
            tuner.beforeStart = { [voice, game] in if voice.listening { voice.stop() }; game.stop() }
            installKeys()
            library.toOpen = nil   // the first song opens below; only later imports need this
            if selection == nil, let first = songs.first { selection = first.id }
            installTestHook()
            if AppDelegate.hidden {
                // Still laid out and drawn (the harness reads scroll state), just never seen or clicked.
                for w in NSApp.windows { w.alphaValue = 0; w.ignoresMouseEvents = true }
            }
        }
    }

    func hud(_ tab: TabFile) -> some View {
        HStack(spacing: 14) {
            Image(systemName: player.running ? "pause.fill" : "play.fill")
            Text(String(format: "%.2f l/s", player.speed)).monospacedDigit().accessibilityIdentifier("hudSpeed")
            if let cap = tab.meta["capo"], cap != "0" { Text("capo \(cap)") }
            if let tun = tab.meta["tuning"] { Text(tun) }
            if voice.listening {
                Label(voice.heard.isEmpty ? "listening" : voice.heard, systemImage: "mic.fill").foregroundStyle(.red)
            }
            if !player.status.isEmpty { Text(player.status).foregroundStyle(.orange).accessibilityIdentifier("hudStatus") }
            Spacer()
            Text((currentSong?.versions.count ?? 1) > 1 ? "space ↑↓ [ ] +− t c n v u" : "space ↑↓ [ ] +− t c v u").foregroundStyle(.tertiary)
        }
        .font(.system(.callout, design: .monospaced))
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hud")
    }

    func installKeys() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Let the search field keep its keystrokes.
            if let fr = NSApp.keyWindow?.firstResponder as? NSTextView, fr.isFieldEditor { return event }
            if event.modifierFlags.contains(.command) { return event }
            if tuner.open {
                if event.keyCode == 53 { tuner.stop(); return nil }      // esc
                switch event.charactersIgnoringModifiers ?? "" {
                case "k": tuner.coach.toggle()
                case "1", "2", "3", "4", "5", "6": tuner.lock(Int(event.charactersIgnoringModifiers!)!)
                default: return event
                }
                return nil
            }
            if game.chart != nil {
                switch event.keyCode {
                case 53: game.stop()                                    // esc
                case 49: game.togglePause()                             // space
                case 126: game.faster()
                case 125: game.slower()
                default:
                    switch event.charactersIgnoringModifiers ?? "" {
                    case "r": game.restart()
                    case "c": game.toggleCapo()
                    case "k": game.toggleCoach()
                    default: return event
                    }
                }
                return nil
            }
            switch event.keyCode {
            case 49: player.toggle()                                    // space
            case 126: player.faster()                                   // ↑
            case 125: player.slower()                                   // ↓
            default:
                switch event.charactersIgnoringModifiers ?? "" {
                case "+", "=": player.fontSize = min(40, player.fontSize + 1)
                case "-", "_": player.fontSize = max(10, player.fontSize - 1)
                case "]": player.nextSection(currentLine(), forward: true)
                case "[": player.nextSection(currentLine(), forward: false)
                case "t", "0": player.top()
                case "c": player.showChords.toggle()
                case "n": cycleVersion()
                case "v": voice.toggle()
                case "g": play()
                case "u": tune()
                default: return event
                }
            }
            return nil
        }
    }

    /// Test hook: `TABS_TEST_FIFO=/path` makes the app read command words from a FIFO
    /// ("faster", "slower", "go", "stop", "top", "next", "chords", "pdf <path>", "state") so the voice path and the player
    /// can be driven without a microphone. "state" appends a JSON line to `$TABS_TEST_FIFO.out`.
    func installTestHook() {
        guard let path = ProcessInfo.processInfo.environment["TABS_TEST_FIFO"] else { return }
        Thread.detachNewThread {
            // One long-lived reader; the harness keeps a writer fd open so lines stream in order.
            while let fh = FileHandle(forReadingAtPath: path) {
                var buf = Data()
                while true {
                    let chunk = fh.availableData
                    if chunk.isEmpty { break }              // writer closed → reopen
                    buf.append(chunk)
                    var lines = String(decoding: buf, as: UTF8.self).components(separatedBy: "\n")
                    buf = Data(lines.removeLast().utf8)      // keep any partial line
                for word in lines where !word.isEmpty {
                    let w = word
                    DispatchQueue.main.sync {
                        if w == "state" {
                            let sv = NSApp.windows.first?.contentView.flatMap { find(NSScrollView.self, in: $0) }
                            let y = sv?.contentView.bounds.origin.y ?? -1
                            // Rendered line fragments vs source lines: equal means nothing wrapped.
                            var frags = 0
                            if let tv = sv?.documentView as? NSTextView, let lm = tv.layoutManager {
                                lm.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: lm.numberOfGlyphs)) { _, _, _, _, _ in frags += 1 }
                            }
                            let srcLines = ((sv?.documentView as? NSTextView)?.string ?? "").components(separatedBy: "\n").count - 1
                            let s = "{\"running\":\(player.running),\"speed\":\(player.speed),\"y\":\(y),\"fragments\":\(frags),\"lines\":\(srcLines),\"fontSize\":\(player.fontSize),\"tab\":\"\(player.tab?.title ?? "")\",\"version\":\"\(player.tab?.version ?? "")\",\"chords\":\(player.showChords),\"fileScroll\":\(player.tab?.scroll ?? -1),\"link\":\"\(player.tab?.sourceURL?.absoluteString ?? "")\",\"songs\":\(songs.count),\"folder\":\"\(library.dir.path)\",\"notice\":\"\(library.notice)\",\"window\":\(NSApp.windows.first?.windowNumber ?? -1)}\n"
                            if let out = FileHandle(forWritingAtPath: path + ".out") { out.seekToEndOfFile(); out.write(s.data(using: .utf8)!) }
                            else { try? s.write(toFile: path + ".out", atomically: true, encoding: .utf8) }
                        } else if w.hasPrefix("shot ") {
                            // Render the window's view tree to a PNG (no Screen Recording permission needed).
                            if let view = NSApp.windows.first?.contentView,
                               let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                                view.cacheDisplay(in: view.bounds, to: rep)
                                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(w.dropFirst(5))))
                            }
                        } else if w.hasPrefix("pdf "), let tab = player.tab {
                            PDFExport.write(tab, to: URL(fileURLWithPath: String(w.dropFirst(4))))
                        } else if w.hasPrefix("play ") {
                            game.start(URL(fileURLWithPath: String(w.dropFirst(5))), mic: false)
                        } else if w.hasPrefix("note ") {
                            game.inject(w.dropFirst(5).split(separator: " ").compactMap { Int($0) })
                        } else if w.hasPrefix("feed ") {
                            let url = URL(fileURLWithPath: String(w.dropFirst(5)))
                            if tuner.open { tuner.feed(url) } else { game.feed(url) }
                        } else if w == "tuner" { tune()
                        } else if w.hasPrefix("lock ") { tuner.lock(Int(w.dropFirst(5)) ?? 0)
                        } else if w == "coach" { tuner.coach.start(bare: true)   // no camera, no speaker
                        } else if w == "coachoff" { tuner.coach.stop(); game.stopCoach()
                        } else if w.hasPrefix("object ") {   // "object <string> <cents> <sentence>": would the app cut it off?
                            let p = w.dropFirst(7).split(separator: " ", maxSplits: 2).map(String.init)
                            let s = (Tuner.objection(to: p[2], string: Int(p[0]) ?? 6, cents: Double(p[1]) ?? 0) ?? "fine") + "\n"
                            if let out = FileHandle(forWritingAtPath: path + ".out") { out.seekToEndOfFile(); out.write(Data(s.utf8)) }
                        } else if w.hasPrefix("look ") {     // "look dark": for the README pictures
                            NSApp.appearance = NSAppearance(named: w == "look dark" ? .darkAqua : .aqua)
                        } else if w.hasPrefix("frame ") {    // the picture the coach would get now, to a file
                            try? Camera.frame(nil, strip: tuner.strip, colour: tuner.stripColour).write(to: URL(fileURLWithPath: String(w.dropFirst(6))))
                        } else if w == "tunerstate" {
                            let s = tuner.stateJSON() + "\n"
                            if let out = FileHandle(forWritingAtPath: path + ".out") { out.seekToEndOfFile(); out.write(Data(s.utf8)) }
                            else { try? s.write(toFile: path + ".out", atomically: true, encoding: .utf8) }
                        } else if w.hasPrefix("pace ") {
                            game.speed = Double(w.dropFirst(5)) ?? game.speed
                        } else if w.hasPrefix("set ") {
                            // "set design.highway Tab strip": flip a Design fork from the harness.
                            let kv = w.dropFirst(4).split(separator: " ", maxSplits: 1).map(String.init)
                            if kv.count == 2 { UserDefaults.standard.set(kv[1], forKey: kv[0]) }
                        } else if w.hasPrefix("record ") {
                            // "record <seconds> <path>": the mic to a file, then a line in .out.
                            let p = w.dropFirst(7).split(separator: " ", maxSplits: 1).map(String.init)
                            if p.count == 2, let secs = Double(p[0]) {
                                AVCaptureDevice.requestAccess(for: .audio) { ok in
                                    DispatchQueue.main.async {
                                        guard ok else { try? "mic denied\n".write(toFile: path + ".out", atomically: true, encoding: .utf8); return }
                                        Listener.record(to: URL(fileURLWithPath: p[1]), seconds: secs) { msg in
                                            try? (msg + "\n").write(toFile: path + ".out", atomically: true, encoding: .utf8)
                                        }
                                    }
                                }
                            }
                        } else if w.hasPrefix("import ") {   // "import <path>|<path>": what a drop or File → Import does
                            library.add(w.dropFirst(7).split(separator: "|").map { URL(fileURLWithPath: String($0)) })
                        } else if w.hasPrefix("folder ") { library.use(URL(fileURLWithPath: String(w.dropFirst(7))))
                        } else if w == "pause" { game.togglePause()
                        } else if w == "gamecoach" { game.startCoach(bare: true)
                        } else if w == "playtab" { play()
                        } else if w == "leave" { game.stop(); if tuner.open { tuner.stop() }
                        } else if w == "capo" { game.toggleCapo()
                        } else if w == "voice" { voice.toggle()
                        } else if w == "game" {
                            let s = game.stateJSON() + "\n"
                            if let out = FileHandle(forWritingAtPath: path + ".out") { out.seekToEndOfFile(); out.write(Data(s.utf8)) }
                            else { try? s.write(toFile: path + ".out", atomically: true, encoding: .utf8) }
                        } else if w == "next" { cycleVersion()
                        } else if w == "chords" { player.showChords.toggle()
                        } else { voice.apply(w) }
                    }
                }
                }
            }
        }
    }

    /// Play the open song: its .chart.json if there is one, else the notes in its tab lines.
    func play() {
        if let url = library.chart(for: player.tab) { game.start(url, mic: !AppDelegate.testing); return }
        if let chart = player.tab?.staffChart { game.start(chart, mic: !AppDelegate.testing); return }
        player.flash(player.tab == nil ? "open a song first" : "no tab lines in this version to play (chords only)")
    }

    /// The tuner, set to the open song's tuning.
    func tune() { tuner.start(tuning: player.tab?.meta["tuning"], mic: !AppDelegate.testing) }

    func currentLine() -> Int {
        guard let win = NSApp.keyWindow, let sv = find(NSScrollView.self, in: win.contentView), let tv = sv.documentView as? NSTextView else { return 0 }
        let lineH = (tv.layoutManager?.defaultLineHeight(for: .monospacedSystemFont(ofSize: player.fontSize, weight: .regular)) ?? 24) + player.fontSize * 0.25
        return Int(max(0, sv.contentView.bounds.origin.y - tv.textContainerInset.height + 24) / lineH) + 1
    }

    func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let v = view as? T, (v as? NSScrollView)?.documentView is NSTextView { return v }
        for sub in view.subviews { if let f = find(type, in: sub) { return f } }
        return nil
    }
}

/// One sidebar row: title, artist, and a count badge when the song has several versions.
struct SongRow: View {
    let song: Song

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).lineLimit(1)
                if !song.artist.isEmpty { Text(song.artist).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if song.versions.count > 1 {
                Text("\(song.versions.count)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                    .help("\(song.versions.count) versions — right-click, or press n to cycle")
            }
        }
    }
}
