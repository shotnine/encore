import AVFoundation
import Combine
import EncoreCore
import SwiftUI

enum Pref {
    static let language = "language", second = "secondLanguage", lookup = "lookup", asked = "lookupAsked", awake = "keepAwake"
    static let lossless = "lossless", stereo = "stereo", skipSilence = "skipSilence"
}

/// Every recording, song and playlist, and the work that sorts them: scan → listen → group → name → time the lyrics.
@MainActor
final class Library: ObservableObject {
    struct Saved: Codable { var recordings: [Recording]; var songs: [Song]; var playlists: [Playlist]; var trash: [Recording]? }

    @Published private(set) var recordings: [Recording] = [] { didSet { index = Dictionary(uniqueKeysWithValues: recordings.enumerated().map { ($1.id, $0) }) } }
    @Published private(set) var songs: [Song] = [] { didSet { songIndex = Dictionary(uniqueKeysWithValues: songs.enumerated().map { ($1.id, $0) }) } }
    @Published private(set) var playlists: [Playlist] = []
    /// Deleted in the last 30 days, newest first.
    @Published private(set) var trash: [Recording] = []
    /// What the playlists with phrases currently hold.
    @Published private(set) var smartItems: [UUID: [UUID]] = [:]

    @Published private(set) var activity: String?
    @Published private(set) var progress = 0.0
    @Published var problem: String?
    @Published private(set) var importing = false

    private var index: [UUID: Int] = [:]
    private var songIndex: [UUID: Int] = [:]
    private var features: [UUID: TextMatch.Features] = [:]
    private var saveTask: Task<Void, Never>?
    private var worker: Task<Void, Never>?
    private var smartTask: Task<Void, Never>?
    private var scanning = false, scanAgain = false
    /// False when the library file exists but couldn't be read: then it's never written over.
    private var canSave = true
    private static let file = Files.support.appendingPathComponent("library.json")

    init() {
        if let data = try? Data(contentsOf: Self.file) {
            if let s = try? JSONDecoder().decode(Saved.self, from: data) {
                recordings = s.recordings; songs = s.songs; playlists = s.playlists; trash = s.trash ?? []
                // didSet doesn't run inside init.
                index = Dictionary(uniqueKeysWithValues: recordings.enumerated().map { ($1.id, $0) })
                songIndex = Dictionary(uniqueKeysWithValues: songs.enumerated().map { ($1.id, $0) })
            } else {
                // Keep the unreadable file, and start again from the recordings themselves.
                let aside = Files.support.appendingPathComponent("library-unreadable-\(Int(Date().timeIntervalSince1970)).json")
                canSave = (try? FileManager.default.moveItem(at: Self.file, to: aside)) != nil
            }
        } else if FileManager.default.fileExists(atPath: Self.file.path) { canSave = false }
        refreshSmart()
    }

    // MARK: Looking things up

    func recording(_ id: UUID?) -> Recording? { id.flatMap { index[$0] }.map { recordings[$0] } }
    func song(_ id: UUID?) -> Song? { id.flatMap { songIndex[$0] }.map { songs[$0] } }
    func takes(of song: UUID) -> [Recording] { recordings.filter { $0.songID == song }.sorted { $0.date > $1.date } }
    var newest: [Recording] { recordings.sorted { $0.date > $1.date } }
    var unsorted: [Recording] { newest.filter { $0.songID == nil } }

    func title(_ r: Recording) -> String {
        if let t = r.customTitle, !t.isEmpty { return t }
        if let s = song(r.songID) { return s.title }
        if r.words.count >= 3 { return "“" + r.words.prefix(6).map(\.text).joined(separator: " ") + "…”" }
        return r.memoTitle
    }

    func subtitle(_ r: Recording) -> String {
        let day = r.date.formatted(date: .abbreviated, time: .omitted)
        return title(r) == r.memoTitle ? day : "\(day) · \(r.memoTitle)"
    }

    /// Lyrics with times: the real words when they lined up, otherwise what was heard.
    func lines(_ r: Recording) -> [LyricLine] { r.lines.isEmpty ? LyricsAlign.lines(heard: r.words) : r.lines }

    func items(of p: Playlist) -> [Recording] {
        (p.isSmart ? smartItems[p.id] ?? [] : p.items).compactMap(recording)
    }

    // MARK: Saving

    private func changed() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        saveTask?.cancel()
        guard canSave else { return }
        do { try JSONEncoder().encode(Saved(recordings: recordings, songs: songs, playlists: playlists, trash: trash)).write(to: Self.file, options: .atomic) }
        catch { problem = "The library couldn't be saved: \(error.localizedDescription)" }
    }

    private func edit(_ id: UUID, _ change: (inout Recording) -> Void) {
        guard let i = index[id] else { return }
        change(&recordings[i]); changed()
    }

    func editSong(_ id: UUID, _ change: (inout Song) -> Void) {
        guard let i = songIndex[id] else { return }
        change(&songs[i]); changed()
    }

    // MARK: Bringing recordings in

    func importFiles(_ urls: [URL]) async {
        importing = true
        let failures = await Task.detached { urls.compactMap { u -> String? in
            do { try Files.bringIn(u); return nil } catch { return "\(u.lastPathComponent): \(error.localizedDescription)" }
        } }.value
        importing = false
        if !failures.isEmpty { problem = "Couldn't import " + failures.prefix(3).joined(separator: "\n") }
        await scan()
    }

    /// Picks up files that appeared in the app's folder, however they got there.
    func scan() async {
        if scanning { scanAgain = true; return }
        scanning = true
        purgeTrash()
        repeat {
            scanAgain = false
            let paths = await Task.detached { Files.audioPaths() }.value
            let there = Set(paths)
            let known = Set(recordings.map(\.path))
            let fresh = paths.filter { !known.contains($0) }
            if !fresh.isEmpty {
                let sidecar = await Task.detached { Files.readSidecar() }.value
                var batch: [FoundFile] = []
                for (n, p) in fresh.enumerated() {
                    if let f = await Files.inspect(p, sidecar: sidecar) { batch.append(f) }
                    if batch.count == 25 || n == fresh.count - 1 { add(batch, there: there); batch = [] }
                }
            }
        } while scanAgain
        scanning = false
        startWork()
    }

    private func add(_ files: [FoundFile], there: Set<String>) {
        var byPrint = Dictionary(recordings.map { ($0.fingerprint, $0.id) }, uniquingKeysWith: { a, _ in a })
        for r in recordings { if let p = r.importedPrint, byPrint[p] == nil { byPrint[p] = r.id } }
        // Saved from the recorder, or restored, while this scan was running.
        let taken = Set(recordings.map(\.path))
        var new: [Recording] = []
        for f in files where !taken.contains(f.path) {
            if let id = byPrint[f.fingerprint] {
                // Renamed or moved in the Files app: follow it. Otherwise it's a second copy.
                if let r = recording(id), r.fingerprint == f.fingerprint, !there.contains(r.path) { edit(id) { $0.path = f.path } }
                continue
            }
            let r = Recording(path: f.path, fingerprint: f.fingerprint, memoTitle: f.title, date: f.date, duration: f.duration)
            byPrint[f.fingerprint] = r.id
            new.append(r)
        }
        if !new.isEmpty { recordings += new; changed() }
    }

    // MARK: The sorting work

    var waiting: Int { recordings.filter { $0.state == .waiting }.count }
    var lookupOn: Bool { UserDefaults.standard.bool(forKey: Pref.lookup) }

    var locales: [Locale] {
        let d = UserDefaults.standard
        let first = d.string(forKey: Pref.language) ?? "en-US", second = d.string(forKey: Pref.second) ?? ""
        return ([first] + (second.isEmpty || second == first ? [] : [second])).map(Locale.init(identifier:))
    }

    func startWork() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.work()
            self?.activity = nil
            self?.worker = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Settings changed: stop, then start again with the new ones.
    func restartWork() {
        let old = worker
        old?.cancel()
        Task { await old?.value; startWork() }
    }

    private func work() async {
        var sinceSort = 0
        while !Task.isCancelled, let r = newest.first(where: { $0.state == .waiting && FileManager.default.fileExists(atPath: Files.url($0.path).path) }) {
            UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.object(forKey: Pref.awake) as? Bool ?? true
            let left = waiting
            activity = "Listening · \(left) to go"
            progress = 0
            do {
                let words = try await Listener.transcribe(Files.url(r.path), duration: r.duration, locales: locales) { [weak self] p, text in
                    self?.progress = p
                    self?.activity = text == "Listening…" ? "Listening · \(left) to go" : text
                }
                try Task.checkCancellation()
                // Edited while it was being listened to: these words are for the old sound.
                guard recording(r.id)?.fingerprint == r.fingerprint else { continue }
                features[r.id] = nil
                edit(r.id) { $0.words = words; $0.state = .done; $0.failure = nil; $0.lines = []; $0.linedUpWith = nil; $0.lookedUp = false }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                if let e = error as? ListenError, e.stopsEverything { problem = e.localizedDescription; break }
                edit(r.id) { $0.state = .failed; $0.failure = error.localizedDescription }
            }
            sinceSort += 1
            if sinceSort >= 15 { sinceSort = 0; await sort() }
        }
        guard !Task.isCancelled else { return }
        activity = "Sorting…"; progress = 1
        await sort()
        if lookupOn { await nameSongs() }
        await lineUpLyrics()
        refreshSmart()
    }

    private func loadFeatures() async {
        let missing = recordings.filter { features[$0.id] == nil && $0.state == .done }.map { ($0.id, $0.transcript) }
        guard !missing.isEmpty else { return }
        let made = await Task.detached { missing.map { ($0.0, TextMatch.Features($0.1)) } }.value
        for (id, f) in made { features[id] = f }
    }

    /// Puts recordings with their songs. Choices made by hand are never changed.
    private func sort() async {
        await loadFeatures()
        let free = recordings.filter { r in
            guard !r.songLocked, let f = features[r.id], f.words >= TextMatch.minWords else { return false }
            // One that's settled in a named song stays there.
            return song(r.songID)?.named != true
        }.map { ($0.id, features[$0.id]!) }
        guard !free.isEmpty else { dropEmptySongs(); return }
        let withLyrics = songs.compactMap { s in s.lyrics.map { (s.id, $0) } }
        // Songs named by hand without lyrics are recognised by the takes already in them.
        let byTakes = songs.filter { $0.named && $0.lyrics == nil }.map { s in (s.id, takes(of: s.id).compactMap { features[$0.id] }) }

        let (matched, groups) = await Task.detached { () -> ([UUID: UUID], [[UUID]]) in
            let lyrics = withLyrics.map { ($0.0, TextMatch.Features($0.1)) }
            var matched: [UUID: UUID] = [:]
            for (id, f) in free {
                var best = (song: UUID?.none, score: 0.0)
                for (s, l) in lyrics {
                    let x = TextMatch.score(heard: f, lyrics: l)
                    if x >= TextMatch.lyricsThreshold, x > best.score { best = (s, x) }
                }
                if best.song == nil {
                    for (s, takes) in byTakes {
                        let x = takes.map { TextMatch.score(f, $0) }.max() ?? 0
                        if x >= TextMatch.recordingThreshold, x > best.score { best = (s, x) }
                    }
                }
                matched[id] = best.song
            }
            let rest = free.filter { matched[$0.0] == nil }
            return (matched, TextMatch.clusters(rest.map(\.1)).map { $0.map { rest[$0].0 } })
        }.value
        guard !Task.isCancelled else { return }

        // Work on copies, so the screen updates once. Skip anything the user changed meanwhile.
        var recs = recordings, all = songs, used: Set<UUID> = []
        func assign(_ id: UUID, _ s: UUID?) { if let i = index[id], !recs[i].songLocked { recs[i].songID = s } }
        for (r, s) in matched where songIndex[s] != nil { assign(r, s) }
        for g in groups {
            // A recording on its own isn't a song until it's named.
            guard g.count > 1 else { assign(g[0], nil); continue }
            // Keep the group's identity from last time, so it doesn't jump around on screen.
            let before = Dictionary(grouping: g.compactMap { recording($0)?.songID }.filter { song($0)?.named == false && !used.contains($0) }, by: { $0 })
            var id = before.max { $0.value.count < $1.value.count }?.key
            if id == nil {
                let texts = g.compactMap { recording($0)?.transcript }
                let s = Song(title: TextMatch.titlePhrases(texts, limit: 1).first.map { "“\($0)”" } ?? "Untitled song")
                all.append(s); id = s.id
            }
            used.insert(id!)
            for r in g { assign(r, id) }
        }
        songs = all
        if recs != recordings { recordings = recs }
        dropEmptySongs()
        changed()
    }

    private func dropEmptySongs() {
        let used = Set(recordings.compactMap(\.songID))
        if songs.contains(where: { !used.contains($0.id) }) { songs.removeAll { !used.contains($0.id) }; changed() }
    }

    /// Looks up names for groups without one, then for single recordings that repeat themselves like a song does.
    private func nameSongs() async {
        let groups = songs.filter { !$0.named && !$0.lookedUp }
        for (n, s) in groups.enumerated() {
            guard !Task.isCancelled, lookupOn else { return }
            activity = "Finding songs · \(groups.count - n) to go"
            guard await lookUp(takes(of: s.id).map(\.transcript), found: { self.name(s.id, $0) }) else { return }
            editSong(s.id) { $0.lookedUp = true }
        }
        let singles = recordings.filter { $0.songID == nil && !$0.songLocked && !$0.lookedUp && $0.words.count >= 20 && $0.duration < 720 }
        for (n, r) in singles.enumerated() {
            guard !Task.isCancelled, lookupOn else { return }
            // An earlier find may have claimed this one.
            guard let now = recording(r.id), now.songID == nil, !now.songLocked else { continue }
            activity = "Finding songs · \(singles.count - n) to go"
            var claimed = false
            guard await lookUp([r.transcript], found: { hit in
                self.assign([r.id], to: hit, byHand: false); claimed = true
            }) else { return }
            edit(r.id) { $0.lookedUp = true }
            if claimed { await sort() }
        }
        await sort()
    }

    /// False when the service can't be reached: stop, and try again next time.
    private func lookUp(_ texts: [String], found: (LyricsHit) -> Void) async -> Bool {
        do {
            if let hit = try await SongPicker.identify(texts, tries: texts.count > 1 ? 12 : 6, search: { try await LyricsService.shared.search($0, patient: true) }) { found(hit) }
            return true
        } catch { return false }
    }

    private func lineUpLyrics() async {
        for r in recordings where r.state == .done && r.linedUpWith != r.songID {
            guard !Task.isCancelled else { return }
            let lyrics = song(r.songID)?.lyrics, words = r.words, target = r.songID
            let lines = await Task.detached { lyrics.flatMap { LyricsAlign.lines(script: $0, heard: words) } ?? [] }.value
            if recording(r.id)?.songID == target, song(target)?.lyrics == lyrics { edit(r.id) { $0.lines = lines; $0.linedUpWith = target } }
        }
    }

    // MARK: Changes by hand

    private func sameSong(_ title: String, _ artist: String, except: UUID? = nil) -> Song? {
        songs.first { $0.id != except && $0.named && LyricsAlign.key($0.title) == LyricsAlign.key(title) && LyricsAlign.key($0.artist) == LyricsAlign.key(artist) }
    }

    private func forgetLines(_ song: UUID) {
        for r in takes(of: song) { edit(r.id) { $0.lines = []; $0.linedUpWith = nil } }
    }

    /// Gives a group its real name and lyrics; joins it to the same song if that's already here.
    func name(_ id: UUID, _ hit: LyricsHit) {
        if let other = sameSong(hit.title, hit.artist, except: id) {
            for r in takes(of: id) { edit(r.id) { $0.songID = other.id } }
            if other.lyrics == nil, !hit.lyrics.isEmpty { editSong(other.id) { $0.lyrics = hit.lyrics }; forgetLines(other.id) }
            dropEmptySongs()
            return
        }
        editSong(id) { $0.title = hit.title; $0.artist = hit.artist; $0.named = true; if !hit.lyrics.isEmpty { $0.lyrics = hit.lyrics } }
        forgetLines(id)
    }

    func assign(_ ids: [UUID], to hit: LyricsHit, byHand: Bool = true) {
        let s: Song
        if let have = sameSong(hit.title, hit.artist) { s = have } else {
            var new = Song(title: hit.title)
            new.artist = hit.artist; new.named = true; new.lyrics = hit.lyrics.isEmpty ? nil : hit.lyrics
            songs.append(new); s = new
        }
        assign(ids, to: s.id, byHand: byHand)
    }

    func assign(_ ids: [UUID], to song: UUID?, byHand: Bool = true) {
        for id in ids { edit(id) { $0.songID = song; $0.songLocked = byHand } }
        dropEmptySongs()
        if byHand { restartWork() }
    }

    /// Back to automatic sorting.
    func unlock(_ id: UUID) { edit(id) { $0.songLocked = false; $0.songID = nil; $0.lookedUp = false }; dropEmptySongs(); restartWork() }

    func update(song id: UUID, title: String, artist: String, lyrics: String) {
        let old = song(id)?.lyrics
        let text = lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        editSong(id) { $0.title = title; $0.artist = artist; $0.named = true; $0.lyrics = text.isEmpty ? nil : text }
        if old != song(id)?.lyrics { forgetLines(id) }
        restartWork()
    }

    func rename(_ id: UUID, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        edit(id) { $0.customTitle = n.isEmpty ? nil : n }
    }
    func toggleFavorite(_ id: UUID) { edit(id) { $0.favorite.toggle() } }
    func played(_ id: UUID) { edit(id) { $0.plays += 1; $0.lastPlayed = Date() } }
    func listenAgain(_ ids: [UUID]) { for id in ids { edit(id) { $0.state = .waiting; $0.failure = nil } }; restartWork() }

    // MARK: Recorded and edited here

    func newName() -> String {
        let used = recordings.compactMap { r in r.memoTitle.hasPrefix("New Recording ") ? Int(r.memoTitle.dropFirst(14)) : nil }
        return "New Recording \((used.max() ?? 0) + 1)"
    }

    private static let originals = Files.support.appendingPathComponent("Originals", isDirectory: true)
    private static let bin = Files.support.appendingPathComponent("Trash", isDirectory: true)

    /// A free path in the app's folder, named after a date like Voice Memos does.
    private func freePath(_ date: Date, _ ext: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd HHmmss"
        let stem = f.string(from: date)
        var name = "\(stem).\(ext)", n = 2
        while FileManager.default.fileExists(atPath: Files.url(name).path) { name = "\(stem)-\(n).\(ext)"; n += 1 }
        return name
    }

    func addRecorded(_ file: URL, title: String, date: Date, duration: Double, song: UUID?) throws {
        guard let print = Files.fingerprint(file) else { throw AudioFailure.unreadable }
        let path = freePath(date, file.pathExtension)
        try FileManager.default.moveItem(at: file, to: Files.url(path))
        var r = Recording(path: path, fingerprint: print, memoTitle: title.isEmpty ? newName() : title, date: date, duration: duration)
        r.recordedHere = true
        // A name that was typed stays on show; "New Recording 3" gives way to the song's.
        if !title.isEmpty, !title.hasPrefix("New Recording ") { r.customTitle = title }
        if let song, self.song(song) != nil { r.songID = song; r.songLocked = true }
        recordings.append(r)
        saveNow(); startWork()
    }

    /// Puts edited sound in place. The first time, the sound from before is kept so it can be brought back.
    func replaceAudio(_ id: UUID, with file: URL, duration: Double) throws {
        guard let r = recording(id), let print = Files.fingerprint(file) else { throw AudioFailure.unreadable }
        let fm = FileManager.default, old = Files.url(r.path)
        var kept = r.original
        if kept == nil {
            try fm.createDirectory(at: Self.originals, withIntermediateDirectories: true)
            let name = "\(id.uuidString).\(old.pathExtension)"
            try? fm.removeItem(at: Self.originals.appendingPathComponent(name))
            try fm.copyItem(at: old, to: Self.originals.appendingPathComponent(name))
            kept = name
        }
        let path = freePath(r.date, file.pathExtension)
        try fm.moveItem(at: file, to: Files.url(path))
        setAudio(id, path: path, print: print, duration: duration) { $0.original = kept; $0.importedPrint = $0.importedPrint ?? r.fingerprint }
        try? fm.removeItem(at: old)
        startWork()
    }

    /// Different sound for the same recording: it has to be listened to again.
    private func setAudio(_ id: UUID, path: String, print: String, duration: Double, _ more: (inout Recording) -> Void) {
        features[id] = nil
        edit(id) {
            $0.path = path; $0.fingerprint = print; $0.duration = duration
            $0.state = .waiting; $0.words = []; $0.lines = []; $0.linedUpWith = nil
            more(&$0)
        }
        saveNow()
        restartWork()
    }

    func revert(_ id: UUID) {
        guard let r = recording(id), let name = r.original else { return }
        let kept = Self.originals.appendingPathComponent(name)
        Task {
            do {
                guard let print = Files.fingerprint(kept), let d = try? await AVURLAsset(url: kept).load(.duration).seconds else { throw AudioFailure.unreadable }
                let path = freePath(r.date, kept.pathExtension)
                try FileManager.default.moveItem(at: kept, to: Files.url(path))
                setAudio(id, path: path, print: print, duration: d) { $0.original = nil }
                try? FileManager.default.removeItem(at: Files.url(r.path))
                reverted.send(id)
            } catch { problem = "Couldn't bring the original back: \(error.localizedDescription)" }
        }
    }
    /// Tells the player its file changed.
    let reverted = PassthroughSubject<UUID, Never>()

    func duplicate(_ id: UUID) {
        guard let r = recording(id) else { return }
        do {
            let path = freePath(r.date, Files.url(r.path).pathExtension)
            try FileManager.default.copyItem(at: Files.url(r.path), to: Files.url(path))
            var c = r
            c.id = UUID(); c.path = path; c.original = nil; c.added = Date(); c.plays = 0; c.lastPlayed = nil; c.favorite = false
            c.customTitle = title(r) + " copy"
            recordings.append(c); changed()
        } catch { problem = "Couldn't duplicate: \(error.localizedDescription)" }
    }

    // MARK: Recently Deleted

    static let trashDays = 30

    func recover(_ id: UUID) {
        guard let i = trash.firstIndex(where: { $0.id == id }) else { return }
        var r = trash[i]
        let from = Self.bin.appendingPathComponent(r.path)
        do {
            let path = freePath(r.date, from.pathExtension)
            try FileManager.default.moveItem(at: from, to: Files.url(path))
            r.path = path; r.deleted = nil
            // Its song may have gone with it: then it's sorted afresh.
            if song(r.songID) == nil { r.songID = nil; r.songLocked = false; r.lines = []; r.linedUpWith = nil; r.lookedUp = false }
            trash.remove(at: i); recordings.append(r)
            refreshSmart(); saveNow(); startWork()
        } catch { problem = "Couldn't recover: \(error.localizedDescription)" }
    }

    func erase(_ ids: [UUID]) {
        for r in trash where ids.contains(r.id) {
            try? FileManager.default.removeItem(at: Self.bin.appendingPathComponent(r.path))
            if let o = r.original { try? FileManager.default.removeItem(at: Self.originals.appendingPathComponent(o)) }
        }
        trash.removeAll { ids.contains($0.id) }
        changed()
    }

    private func purgeTrash() {
        let old = trash.filter { Date().timeIntervalSince($0.deleted ?? Date()) > Double(Self.trashDays) * 86400 }
        if !old.isEmpty { erase(old.map(\.id)) }
    }

    /// How much room things take, in bytes.
    nonisolated static func sizes() -> (recordings: Int64, originals: Int64, trash: Int64) {
        func size(_ u: URL) -> Int64 {
            let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey])
            return (e?.allObjects as? [URL] ?? []).reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        }
        let s = Files.support
        return (size(Files.documents), size(s.appendingPathComponent("Originals")), size(s.appendingPathComponent("Trash")))
    }

    func dropOriginals() {
        for r in recordings { if let o = r.original { try? FileManager.default.removeItem(at: Self.originals.appendingPathComponent(o)); edit(r.id) { $0.original = nil } } }
    }

    /// Moves Encore's copy to Recently Deleted. The one in Voice Memos isn't touched.
    func delete(_ id: UUID) {
        guard var r = recording(id) else { return }
        let u = Files.url(r.path)
        if FileManager.default.fileExists(atPath: u.path) {
            let name = "\(id.uuidString).\(u.pathExtension)"
            do {
                try FileManager.default.createDirectory(at: Self.bin, withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: u, to: Self.bin.appendingPathComponent(name))
            } catch { problem = "Couldn't delete: \(error.localizedDescription)"; return }
            r.path = name; r.deleted = Date()
            trash.insert(r, at: 0)
        }
        recordings.removeAll { $0.id == id }
        for i in playlists.indices { playlists[i].items.removeAll { $0 == id } }
        dropEmptySongs(); refreshSmart(); changed()
    }

    // MARK: Playlists

    func save(_ p: Playlist) {
        if let i = playlists.firstIndex(where: { $0.id == p.id }) { playlists[i] = p } else { playlists.append(p) }
        changed(); refreshSmart()
    }
    func deletePlaylist(_ id: UUID) { playlists.removeAll { $0.id == id }; changed() }
    func add(_ ids: [UUID], to playlist: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlist }) else { return }
        playlists[i].items += ids.filter { !playlists[i].items.contains($0) }
        changed()
    }

    private func refreshSmart() {
        smartTask?.cancel()
        let smart = playlists.filter(\.isSmart)
        guard !smart.isEmpty else { smartItems = [:]; return }
        let texts = newest.map { ($0.id, $0.transcript + " \n" + $0.memoTitle + " " + title($0)) }
        smartTask = Task { [weak self] in
            let found = await Task.detached { () -> [UUID: [UUID]] in
                let t = texts.map { ($0.0, TextMatch.tokens($0.1)) }
                return Dictionary(uniqueKeysWithValues: smart.map { p in
                    (p.id, t.filter { r in p.phrases.contains { TextMatch.contains(r.1, phrase: $0) } }.map(\.0))
                })
            }.value
            if !Task.isCancelled { self?.smartItems = found }
        }
    }
}
