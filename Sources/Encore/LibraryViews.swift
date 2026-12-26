import EncoreCore
import SwiftUI

// MARK: - Songs

struct SongsView: View {
    @EnvironmentObject var library: Library
    enum Order: String, CaseIterable { case title = "Title", takes = "Most Takes", recent = "Newest Take" }
    @AppStorage("songOrder") private var order = Order.title

    private struct Entry: Identifiable { let song: Song; let takes: [Recording]; var id: UUID { song.id } }

    var body: some View {
        let bySong = Dictionary(grouping: library.recordings.filter { $0.songID != nil }, by: { $0.songID! })
        let entries = library.songs.map { Entry(song: $0, takes: bySong[$0.id] ?? []) }.sorted(by: before)
        ScrollView {
            if entries.isEmpty {
                ContentUnavailableView("No Songs Yet", systemImage: "music.note",
                                       description: Text("Once Encore has listened to your recordings, covers of the same song appear here together."))
                    .padding(.top, 80)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                ForEach(entries) { e in
                    NavigationLink { SongView(id: e.song.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ArtworkView(seed: e.song.id, corner: 10)
                            Text(e.song.title).font(.subheadline).lineLimit(1)
                            Text(e.takes.count == 1 ? "1 take" : "\(e.takes.count) takes").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .navigationTitle("Songs")
        .toolbar {
            Menu { Picker("Sort", selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } } }
            label: { Image(systemName: "arrow.up.arrow.down") }.accessibilityLabel("Sort")
        }
    }

    private func before(_ a: Entry, _ b: Entry) -> Bool {
        switch order {
        case .takes where a.takes.count != b.takes.count: return a.takes.count > b.takes.count
        case .recent:
            return (a.takes.map(\.date).max() ?? .distantPast) > (b.takes.map(\.date).max() ?? .distantPast)
        default:
            // Named songs first, then the ones still going by a phrase.
            if a.song.named != b.song.named { return a.song.named }
            return a.song.title.localizedStandardCompare(b.song.title) == .orderedAscending
        }
    }
}

struct SongView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var choosing = false
    @State private var editing = false

    var body: some View {
        let takes = library.takes(of: id)
        List {
            if let s = library.song(id) {
                VStack(spacing: 8) {
                    ArtworkView(seed: id, corner: 14).frame(width: 220).shadow(radius: 14, y: 8)
                    Text(s.title).font(.title2.bold()).multilineTextAlignment(.center).padding(.top, 8)
                    if !s.artist.isEmpty { Text("Originally by \(s.artist)").foregroundStyle(.pink) }
                    Text(summary(takes)).font(.caption).foregroundStyle(.secondary)
                    if !s.named {
                        Button("Name This Song") { choosing = true }.buttonStyle(.borderedProminent)
                    }
                    PlayButtons(list: takes).padding(.top, 8)
                    Button { player.record(for: id) } label: { Label("Record a New Take", systemImage: "record.circle").frame(maxWidth: .infinity) }
                        .buttonStyle(.bordered).tint(.red).controlSize(.large)
                }
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
            }
            ForEach(takes) { RecordingRow(recording: $0, list: takes, dateFirst: true) }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button { choosing = true } label: { Label("Choose Song…", systemImage: "magnifyingglass") }
                Button { editing = true } label: { Label("Edit Title and Lyrics…", systemImage: "pencil") }
            } label: { Image(systemName: "ellipsis") }.accessibilityLabel("More")
        }
        .sheet(isPresented: $choosing) { ChooseSongView(target: .song(id)) }
        .sheet(isPresented: $editing) { if let s = library.song(id) { EditSongView(song: s) } }
        // It was joined to another song, or its last take was moved.
        .onChange(of: library.song(id) == nil) { _, gone in if gone { dismiss() } }
    }

    private func summary(_ t: [Recording]) -> String {
        guard let a = t.last?.date, let b = t.first?.date else { return "" }
        let y = Calendar.current.component(.year, from: a), z = Calendar.current.component(.year, from: b)
        return "\(t.count == 1 ? "1 take" : "\(t.count) takes") · \(y == z ? String(y) : "\(y)–\(z)")"
    }
}

/// Picks which song a recording (or a whole group) is.
struct ChooseSongView: View {
    enum Target { case recordings([UUID]), song(UUID) }
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    let target: Target
    @State private var text = ""
    @State private var hits: [LyricsHit] = []
    @State private var searching = false
    @State private var message: String?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                let name = text.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    Section {
                        Button { choose(LyricsHit(title: name, artist: "", lyrics: "")) } label: { Label("Use “\(name)” without lyrics", systemImage: "plus") }
                        Button { search(name) } label: { Label("Search for lyrics", systemImage: "magnifyingglass") }
                    } footer: { Text("Searching sends what you typed to lrclib.net.") }
                }
                let mine = library.songs.filter { s in
                    if case .song(let id) = target, s.id == id { return false }
                    return name.isEmpty ? true : (s.title + " " + s.artist).localizedCaseInsensitiveContains(name)
                }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
                if searching { HStack { ProgressView(); Text("Searching…").foregroundStyle(.secondary) } }
                if let message { Text(message).foregroundStyle(.secondary) }
                if !hits.isEmpty {
                    Section("With lyrics") {
                        ForEach(Array(hits.enumerated()), id: \.offset) { _, h in
                            Button { choose(h) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(h.title)
                                    Text(h.artist).font(.caption).foregroundStyle(.secondary)
                                    Text(h.lyrics.split(separator: "\n").prefix(2).joined(separator: " / ")).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
                if !mine.isEmpty {
                    Section("Your songs") {
                        ForEach(mine) { s in
                            Button { move(to: s.id) } label: {
                                HStack {
                                    ArtworkView(seed: s.id, corner: 5).frame(width: 36)
                                    VStack(alignment: .leading) { Text(s.title); if !s.artist.isEmpty { Text(s.artist).font(.caption).foregroundStyle(.secondary) } }
                                }
                            }
                        }
                    }
                }
                Section { Button("Not a Song", role: .destructive) { move(to: nil) } }
            }
            .foregroundStyle(.primary)
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title and artist")
            .onSubmit(of: .search) { search(text) }
            .navigationTitle("Choose Song")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onDisappear { searchTask?.cancel() }
        }
    }

    private func search(_ q: String) {
        searchTask?.cancel()
        searching = true; message = nil; hits = []
        searchTask = Task {
            do {
                let found = try await LyricsService.shared.search(q)
                guard !Task.isCancelled else { return }
                // The same song is often listed many times.
                var seen: Set<String> = []
                hits = found.map { LyricsHit(title: SongPicker.clean(title: $0.title, artist: $0.artist), artist: $0.artist, lyrics: $0.lyrics) }
                    .filter { seen.insert(LyricsAlign.key($0.title + $0.artist)).inserted }
                if hits.isEmpty { message = "Nothing found. Try the title with the artist's name." }
            } catch { if Task.isCancelled { return }; message = error.localizedDescription }
            searching = false
        }
    }

    private func choose(_ h: LyricsHit) {
        switch target {
        case .recordings(let ids): library.assign(ids, to: h)
        case .song(let id): library.name(id, h); library.restartWork()
        }
        dismiss()
    }

    private func move(to song: UUID?) {
        switch target {
        case .recordings(let ids): library.assign(ids, to: song)
        case .song(let id): library.assign(library.takes(of: id).map(\.id), to: song)
        }
        dismiss()
    }
}

struct EditSongView: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    let song: Song
    @State private var title: String
    @State private var artist: String
    @State private var lyrics: String

    init(song: Song) {
        self.song = song
        _title = State(initialValue: song.title); _artist = State(initialValue: song.artist); _lyrics = State(initialValue: song.lyrics ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Title", text: $title); TextField("Artist", text: $artist) }
                Section { TextEditor(text: $lyrics).frame(minHeight: 320) } header: { Text("Lyrics") } footer: {
                    Text("Paste the lyrics, one line per line. Encore times them to each of your takes.")
                }
            }
            .navigationTitle("Edit Song").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { library.update(song: song.id, title: title, artist: artist, lyrics: lyrics); dismiss() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Recordings

struct RecordingsView: View {
    @EnvironmentObject var library: Library
    enum Show: String, CaseIterable { case all = "All", unsorted = "Unsorted", favorites = "Favorites" }
    @State private var show = Show.all

    var body: some View {
        let list = show == .all ? library.newest : show == .unsorted ? library.unsorted : library.newest.filter(\.favorite)
        let years = Dictionary(grouping: list) { Calendar.current.component(.year, from: $0.date) }
        List {
            Section {
                Picker("Show", selection: $show) { ForEach(Show.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                PlayButtons(list: list)
            }
            .listRowSeparator(.hidden)
            ForEach(years.keys.sorted(by: >), id: \.self) { y in
                Section(String(y)) { ForEach(years[y]!) { RecordingRow(recording: $0, list: list) } }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Recordings")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { RecordButton() }
            ToolbarItem(placement: .topBarTrailing) { Button { Importer.pick(library) } label: { Image(systemName: "plus") }.accessibilityLabel("Import") }
        }
        .refreshable { await library.scan() }
    }
}

// MARK: - Playlists

struct PlaylistsView: View {
    @EnvironmentObject var library: Library
    @State private var editing: Playlist?

    var body: some View {
        List {
            if library.playlists.isEmpty {
                ContentUnavailableView("No Playlists", systemImage: "music.note.list",
                                       description: Text("Make one by hand, or one that fills itself with recordings where certain words are sung."))
                    .listRowSeparator(.hidden)
            }
            ForEach(library.playlists) { p in
                NavigationLink { PlaylistView(id: p.id) } label: {
                    HStack(spacing: 12) {
                        ArtworkView(seed: p.id, corner: 8).frame(width: 56)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text(p.isSmart ? "Smart · \(library.items(of: p).count)" : "\(library.items(of: p).count) recordings").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions { Button("Delete", role: .destructive) { library.deletePlaylist(p.id) } }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Playlists")
        .toolbar { Button { editing = Playlist(name: "") } label: { Image(systemName: "plus") }.accessibilityLabel("New Playlist") }
        .sheet(item: $editing) { EditPlaylistView(playlist: $0) }
    }
}

struct PlaylistView: View {
    @EnvironmentObject var library: Library
    let id: UUID
    @State private var editing: Playlist?

    var body: some View {
        let p = library.playlists.first { $0.id == id }
        let list = p.map(library.items) ?? []
        List {
            if let p {
                VStack(spacing: 8) {
                    ArtworkView(seed: id, corner: 14).frame(width: 200).shadow(radius: 14, y: 8)
                    Text(p.name).font(.title2.bold())
                    if p.isSmart { Text("Recordings with " + p.phrases.map { "“\($0)”" }.joined(separator: " or ")).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    PlayButtons(list: list)
                }
                .frame(maxWidth: .infinity).listRowSeparator(.hidden)
                if p.isSmart {
                    ForEach(list) { RecordingRow(recording: $0, list: list) }
                } else {
                    ForEach(list) { RecordingRow(recording: $0, list: list) }
                        .onDelete { o in var q = p; q.items = list.map(\.id); q.items.remove(atOffsets: o); library.save(q) }
                        .onMove { f, t in var q = p; q.items = list.map(\.id); q.items.move(fromOffsets: f, toOffset: t); library.save(q) }
                }
            }
        }
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if p?.isSmart == false { EditButton() }
            Button { editing = p } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("Playlist Settings")
        }
        .sheet(item: $editing) { EditPlaylistView(playlist: $0) }
    }
}

struct EditPlaylistView: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    @State var playlist: Playlist
    @State private var phrase = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $playlist.name)
                Section {
                    ForEach(playlist.phrases, id: \.self) { Text($0) }.onDelete { playlist.phrases.remove(atOffsets: $0) }
                    HStack {
                        TextField("Words that are sung", text: $phrase).onSubmit(addPhrase)
                        Button("Add", action: addPhrase).disabled(phrase.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: { Text("Fill automatically") } footer: {
                    Text("With phrases here, the playlist holds every recording where one of them is heard, now and later. Misheard words are allowed for. Without any, you add recordings yourself.")
                }
            }
            .navigationTitle("Playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { addPhrase(); library.save(playlist); dismiss() }
                        .disabled(playlist.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func addPhrase() {
        let p = phrase.trimmingCharacters(in: .whitespaces)
        if !p.isEmpty, !playlist.phrases.contains(p) { playlist.phrases.append(p) }
        phrase = ""
    }
}

struct AddToPlaylistView: View {
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) private var dismiss
    let ids: [UUID]
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    TextField("New playlist", text: $name)
                    Button("Create") { library.save(Playlist(name: name, items: ids)); dismiss() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                ForEach(library.playlists.filter { !$0.isSmart }) { p in
                    Button { library.add(ids, to: p.id); dismiss() } label: {
                        HStack { ArtworkView(seed: p.id, corner: 5).frame(width: 36); Text(p.name).foregroundStyle(Color.primary) }
                    }
                }
            }
            .navigationTitle("Add to Playlist").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Search

struct SearchView: View {
    @EnvironmentObject var library: Library
    @State private var text = ""
    @State private var found: [(id: UUID, snippet: String?)] = []

    var body: some View {
        let list = found.compactMap { library.recording($0.id) }
        List {
            if text.isEmpty {
                ContentUnavailableView("Search Your Recordings", systemImage: "magnifyingglass", description: Text("Titles, memo names, or any words you sang."))
                    .listRowSeparator(.hidden)
            } else if found.isEmpty { ContentUnavailableView.search(text: text).listRowSeparator(.hidden) }
            ForEach(found, id: \.id) { f in
                if let r = library.recording(f.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        RecordingRow(recording: r, list: list)
                        if let s = f.snippet { Text("“…\(s)…”").font(.caption).italic().foregroundStyle(.secondary).lineLimit(2).padding(.leading, 58) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Search")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, names, lyrics")
        .task(id: text) {
            let q = TextMatch.tokens(text).joined(separator: " ")
            guard !q.isEmpty else { found = []; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let all = library.newest.map { (id: $0.id, name: library.title($0) + " " + $0.memoTitle + " " + (library.song($0.songID)?.artist ?? ""), words: $0.words.map(\.text)) }
            let hits = await Task.detached { () -> [(id: UUID, snippet: String?)] in
                all.compactMap { r in
                    if TextMatch.tokens(r.name).joined(separator: " ").contains(q) { return (r.id, nil) }
                    // Where in the words it is, to show the line around it.
                    var joined = "", starts: [Int] = []
                    for w in r.words { starts.append(joined.utf8.count); joined += LyricsAlign.key(w) + " " }
                    guard let at = joined.range(of: q) else { return nil }
                    let offset = joined.utf8.distance(from: joined.startIndex, to: at.lowerBound)
                    let i = starts.lastIndex { $0 <= offset } ?? 0
                    return (r.id, r.words[max(0, i - 3)..<min(r.words.count, i + 9)].joined(separator: " "))
                }
            }.value
            if !Task.isCancelled { found = hits }
        }
    }
}
