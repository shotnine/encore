import EncoreCore
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player

    var body: some View {
        tabs
            .sheet(isPresented: $player.showing) { NowPlayingView().presentationDragIndicator(.visible) }
            .fullScreenCover(item: Binding(get: { player.studio }, set: { if $0 == nil { player.closeStudio() } })) { StudioView(studio: $0) }
            .alert("Encore", isPresented: Binding(get: { library.problem != nil }, set: { if !$0 { library.problem = nil } })) {
                Button("OK") {}
            } message: { Text(library.problem ?? "") }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 26, *) {
            tabView { $0 }
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory { MiniPlayer(open: open) }
        } else {
            tabView { page in
                AnyView(page.safeAreaInset(edge: .bottom) {
                    MiniPlayer(open: open)
                        .padding(.vertical, 8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal, 10).padding(.bottom, 4)
                })
            }
        }
    }

    private func open() { player.show() }

    private func tabView(_ wrap: @escaping (AnyView) -> AnyView) -> some View {
        TabView {
            wrap(AnyView(NavigationStack { HomeView() })).tabItem { Label("Home", systemImage: "house.fill") }
            wrap(AnyView(NavigationStack { SongsView() })).tabItem { Label("Songs", systemImage: "music.note") }
            wrap(AnyView(NavigationStack { RecordingsView() })).tabItem { Label("Recordings", systemImage: "waveform") }
            wrap(AnyView(NavigationStack { PlaylistsView() })).tabItem { Label("Playlists", systemImage: "music.note.list") }
            wrap(AnyView(NavigationStack { SearchView() })).tabItem { Label("Search", systemImage: "magnifyingglass") }
        }
    }
}

struct MiniPlayer: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    if let r = player.current {
                        ArtworkView(seed: Artwork.seed(r), song: r.songID != nil, corner: 6).frame(width: 32, height: 32)
                        Text(library.title(r)).font(.subheadline.weight(.medium)).lineLimit(1)
                    } else {
                        Text("Not Playing").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 34, height: 34) }
                .accessibilityLabel(player.playing ? "Pause" : "Play")
            Button { player.next() } label: { Image(systemName: "forward.fill").frame(width: 34, height: 34) }
                .accessibilityLabel("Next")
        }
        .buttonStyle(.plain)
        .font(.title3)
        .disabled(player.current == nil)
        .padding(.horizontal, 14)
    }
}

// MARK: - Shared pieces

/// Play and Shuffle, side by side.
struct PlayButtons: View {
    @EnvironmentObject var player: Player
    let list: [Recording]
    var body: some View {
        HStack(spacing: 12) {
            button("Play", "play.fill") { player.play(list) }
            button("Shuffle", "shuffle") { player.play(list, shuffle: true) }
        }
        .disabled(list.isEmpty)
    }
    private func button(_ t: String, _ icon: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Label(t, systemImage: icon).font(.headline).frame(maxWidth: .infinity, minHeight: 46) }
            .buttonStyle(.plain)
            .foregroundStyle(.pink)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct RecordingRow: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    let recording: Recording
    /// What plays when it's tapped: the whole list, from here.
    let list: [Recording]
    /// In a song every row has the same title, so the date leads.
    var dateFirst = false
    @State private var sheet: RowSheet?
    @State private var renaming = false
    @State private var newName = ""
    @State private var deleting = false

    enum RowSheet: Int, Identifiable { case song, playlist; var id: Int { rawValue } }

    var body: some View {
        let r = recording
        let isCurrent = player.current?.id == r.id
        HStack(spacing: 12) {
            Button { player.open(r, in: list) } label: {
                HStack(spacing: 12) {
                    ArtworkView(seed: Artwork.seed(r), song: r.songID != nil, corner: 6).frame(width: 46, height: 46)
                        .overlay {
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.4))
                                Image(systemName: player.playing ? "speaker.wave.2.fill" : "speaker.fill").foregroundStyle(.white)
                            }
                        }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dateFirst && r.customTitle == nil ? r.date.formatted(date: .long, time: .omitted) : library.title(r))
                            .foregroundStyle(isCurrent ? Color.pink : Color.primary).lineLimit(1)
                        HStack(spacing: 4) {
                            if r.favorite { Image(systemName: "star.fill").font(.caption2) }
                            Text(dateFirst ? r.memoTitle : library.subtitle(r)).lineLimit(1)
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if r.state == .waiting { Image(systemName: "ellipsis.bubble").font(.caption).foregroundStyle(.tertiary).accessibilityLabel("Not listened to yet") }
                    Text(clockText(r.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu { menu } label: { Image(systemName: "ellipsis").frame(width: 30, height: 40).contentShape(Rectangle()) }
                .foregroundStyle(.primary)
                .accessibilityLabel("More")
        }
        .contextMenu { menu }
        .swipeActions(edge: .leading) {
            Button { player.playNext(r.id) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }.tint(.indigo)
            Button { player.playLast(r.id) } label: { Label("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") }.tint(.orange)
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .song: ChooseSongView(target: .recordings([r.id]))
            case .playlist: AddToPlaylistView(ids: [r.id])
            }
        }
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { library.rename(r.id, newName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Leave it empty to go back to the song's name.") }
        .confirmationDialog("Delete this recording? It stays in Recently Deleted for 30 days.", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { player.forget(r.id); library.delete(r.id) }
        }
    }

    @ViewBuilder private var menu: some View {
        let r = recording
        Button { player.playNext(r.id) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
        Button { player.playLast(r.id) } label: { Label("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") }
        Button { library.toggleFavorite(r.id) } label: { Label(r.favorite ? "Undo Favorite" : "Favorite", systemImage: r.favorite ? "star.slash" : "star") }
        Button { sheet = .playlist } label: { Label("Add to Playlist…", systemImage: "text.badge.plus") }
        Divider()
        Button { sheet = .song } label: { Label("Choose Song…", systemImage: "music.note") }
        if r.songLocked { Button { library.unlock(r.id) } label: { Label("Sort Automatically", systemImage: "wand.and.stars") } }
        Button { newName = r.customTitle ?? ""; renaming = true } label: { Label("Rename…", systemImage: "pencil") }
        Button { player.editSound(r) } label: { Label("Edit Recording…", systemImage: "waveform") }
        if r.original != nil { Button { library.revert(r.id) } label: { Label("Undo All Edits", systemImage: "arrow.uturn.backward") } }
        Button { library.duplicate(r.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { library.listenAgain([r.id]) } label: { Label("Listen Again", systemImage: "ear") }
        ShareLink(item: Files.url(r.path)) { Label("Share…", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { deleting = true } label: { Label("Delete…", systemImage: "trash") }
    }
}

struct RecordButton: View {
    @EnvironmentObject var player: Player
    var body: some View {
        Button { player.record() } label: { Image(systemName: "record.circle.fill").foregroundStyle(.red) }.accessibilityLabel("Record")
    }
}

enum Importer {
    @MainActor static func pick(_ library: Library) {
        var types: [UTType] = [.audio, .mpeg4Audio, .mpeg4Movie]
        if let q = UTType("com.apple.quicktime-audio") { types.append(q) }
        FilePicker.present(types: types, multiple: true) { urls in Task { await library.importFiles(urls) } }
    }
}

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @AppStorage(Pref.lookup) private var lookup = false
    @AppStorage(Pref.asked) private var asked = false
    @State private var settings = false
    @State private var leftover = false
    @State private var dropping = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if leftover {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Unsaved recording", systemImage: "waveform.badge.exclamationmark").font(.headline)
                        Text("Encore closed before this was saved. Nothing was lost.").font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            Button("Continue") { player.continueLeftover() }.buttonStyle(.borderedProminent)
                            Button("Delete", role: .destructive) { dropping = true }.buttonStyle(.bordered)
                        }
                    }
                    .card().padding(.horizontal)
                }
                if library.recordings.isEmpty { ImportHelp().padding(.horizontal) } else { content }
            }
            .padding(.vertical)
        }
        .navigationTitle("Home")
        .onAppear { leftover = player.studio == nil && Studio.leftover != nil }
        .onChange(of: player.studio == nil) { _, closed in leftover = closed && Studio.leftover != nil }
        .confirmationDialog("Delete the unsaved recording?", isPresented: $dropping, titleVisibility: .visible) {
            Button("Delete Recording", role: .destructive) { Studio.discardLeftover(); leftover = false }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { RecordButton() }
            ToolbarItem(placement: .topBarTrailing) { Button { Importer.pick(library) } label: { Image(systemName: "plus") }.accessibilityLabel("Import") }
            ToolbarItem(placement: .topBarTrailing) { Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings") }
        }
        .sheet(isPresented: $settings) { SettingsView() }
        .refreshable { await library.scan() }
    }

    @ViewBuilder private var content: some View {
        let covers = library.newest.filter { $0.songID != nil }
        VStack(alignment: .leading, spacing: 14) {
            if let a = library.activity {
                VStack(alignment: .leading, spacing: 8) {
                    Label(a, systemImage: "wand.and.stars").font(.subheadline.weight(.medium))
                    ProgressView(value: min(max(library.progress, 0), 1))
                    Text("This runs while Encore is open. You can play recordings in the meantime.").font(.caption).foregroundStyle(.secondary)
                }
                .card()
            }
            if !asked {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Find song names and lyrics?", systemImage: "text.magnifyingglass").font(.headline)
                    Text("Encore can look up its groups on LRCLIB, a free lyrics site. It sends short phrases that repeat in your recordings, which can include spoken memos. The sound never leaves your iPhone.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack {
                        Button("Turn On") { lookup = true; asked = true; library.startWork() }.buttonStyle(.borderedProminent)
                        Button("Not Now") { asked = true }.buttonStyle(.bordered)
                    }
                }
                .card()
            }
            PlayButtons(list: covers.isEmpty ? library.newest : covers)
        }
        .padding(.horizontal)

        shelf("Recently Recorded", Array(library.newest.prefix(12)))
        shelf("On This Day", onThisDay)
        shelf("Favorites", library.newest.filter(\.favorite))
        shelf("Most Played", Array(library.recordings.filter { $0.plays > 1 }.sorted { $0.plays > $1.plays }.prefix(12)))
        shelf("Not Heard in a While", Array(covers.filter { ($0.lastPlayed ?? .distantPast) < Date().addingTimeInterval(-90 * 86400) }.reversed().prefix(12)))
    }

    /// Recorded within three days of today's date, in an earlier year.
    private var onThisDay: [Recording] {
        let c = Calendar.current, now = Date()
        return library.newest.filter { r in
            let years = c.component(.year, from: now) - c.component(.year, from: r.date)
            guard years > 0 else { return false }
            return (years - 1...years + 1).contains { y in
                c.date(byAdding: .year, value: y, to: r.date).map { abs($0.timeIntervalSince(now)) < 3.5 * 86400 } ?? false
            }
        }
    }

    @ViewBuilder private func shelf(_ name: String, _ list: [Recording]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(name).font(.title2.bold()).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(list) { r in
                            Button { player.open(r, in: list) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    ArtworkView(seed: Artwork.seed(r), song: r.songID != nil, corner: 10).frame(width: 150, height: 150)
                                    Text(library.title(r)).font(.subheadline).lineLimit(1)
                                    Text(r.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(width: 150, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}

extension View {
    func card() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct ImportHelp: View {
    @EnvironmentObject var library: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Bring in your voice memos").font(.title2.bold())
            Text("iOS doesn't let apps open the Voice Memos library, so Encore plays its own copies. Your originals stay where they are.")
                .foregroundStyle(.secondary)
            step(1, "In Voice Memos, tap Select (or Edit) and choose recordings.")
            step(2, "Tap Share, then Save to Files.")
            step(3, "Choose On My iPhone → Encore, and tap Save.")
            step(4, "Come back here. Sorting starts by itself.")
            Text("For one recording, you can also tap Share and pick Encore. To bring in years of memos at once, use the computer script that comes with Encore.")
                .font(.footnote).foregroundStyle(.secondary)
            Text("Or tap the red button above to record something new.").font(.footnote).foregroundStyle(.secondary)
            Button { Importer.pick(library) } label: { Label("Import from Files", systemImage: "folder").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
            if library.importing { ProgressView("Importing…") }
        }
        .card()
    }
    private func step(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.headline).foregroundStyle(.pink).frame(width: 18)
            Text(t)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Pref.language) private var language = "en-US"
    @AppStorage(Pref.second) private var second = ""
    @AppStorage(Pref.lookup) private var lookup = false
    @AppStorage(Pref.asked) private var asked = false
    @AppStorage(Pref.awake) private var awake = true
    @AppStorage(Pref.lossless) private var lossless = false
    @AppStorage(Pref.stereo) private var stereo = false
    @State private var sizes: (recordings: Int64, originals: Int64, trash: Int64)?
    @State private var dropping = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Language", selection: $language) { choices }
                    Picker("Second language", selection: $second) { Text("None").tag(""); choices }
                    Button("Listen to Everything Again") { library.listenAgain(library.recordings.map(\.id)); dismiss() }
                } header: { Text("Languages you sing in") } footer: {
                    Text("With two languages, Encore picks the better match phrase by phrase. New recordings use these; listen again to redo the old ones.")
                }
                Section {
                    Toggle("Look up songs and lyrics", isOn: $lookup)
                } footer: { Text("Sends short repeated phrases from your recordings, never the sound, to lrclib.net. Listening itself always happens on this iPhone.") }
                Section { Toggle("Keep the screen on while listening", isOn: $awake) }
                Section {
                    Toggle("Lossless quality", isOn: $lossless)
                    Toggle("Stereo", isOn: $stereo)
                } header: { Text("Recording") } footer: { Text("Lossless files are several times larger. Stereo uses the iPhone's own microphones, held upright; on models without it, recordings are mono.") }
                Section {
                    if let s = sizes {
                        LabeledContent("Recordings", value: s.recordings.formatted(.byteCount(style: .file)))
                        if s.originals > 0 {
                            LabeledContent("Originals of edited recordings", value: s.originals.formatted(.byteCount(style: .file)))
                            Button("Delete Originals…", role: .destructive) { dropping = true }
                        }
                    }
                    NavigationLink { TrashView() } label: { LabeledContent("Recently Deleted", value: (sizes?.trash ?? 0).formatted(.byteCount(style: .file))) }
                } header: { Text("Storage") }
                Section("Library") {
                    LabeledContent("Recordings", value: "\(library.recordings.count)")
                    LabeledContent("Songs", value: "\(library.songs.count)")
                    LabeledContent("Waiting", value: "\(library.waiting)")
                    let failed = library.recordings.filter { $0.state == .failed }
                    if !failed.isEmpty { Button("Try \(failed.count) Failed Again") { library.listenAgain(failed.map(\.id)) } }
                }
                Section { ImportHelp().listRowInsets(EdgeInsets()) }
            }
            .task(id: library.trash.count) { sizes = await Task.detached { Library.sizes() }.value }
            .confirmationDialog("Edited recordings can't go back to how they were after this.", isPresented: $dropping, titleVisibility: .visible) {
                Button("Delete Originals", role: .destructive) { library.dropOriginals(); sizes?.originals = 0 }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: lookup) { _, on in asked = true; if on { library.startWork() } }
            .onAppear {
                // The phone's own spelling of the language ("en-US" or "en_US"), so the picker shows it.
                if !Listener.languages.contains(language) {
                    let want = language.replacingOccurrences(of: "_", with: "-")
                    if let m = Listener.languages.first(where: { $0.replacingOccurrences(of: "_", with: "-") == want }) { language = m }
                }
            }
        }
    }

    private var choices: some View {
        ForEach(Listener.languages, id: \.self) { Text(Locale.current.localizedString(forIdentifier: $0) ?? $0).tag($0) }
    }
}
