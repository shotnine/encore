import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import EncoreCore

/// Sections to run (fetch, sort, name, timing, basics, speed, edit); all of them by default. They don't depend on each
/// other, so they can run side by side. ENCORE_CACHE=<folder> keeps looked-up lyrics between runs.
let only = Set(CommandLine.arguments.dropFirst())
func on(_ s: String) -> Bool { only.isEmpty || only.contains(s) }

var failed = 0
func check(_ name: String, _ ok: Bool, _ note: String = "") {
    print(ok ? "ok   " : "FAIL ", name, note); if !ok { failed += 1 }
}

// Deterministic noise, so runs repeat.
struct RNG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 29) }
}

/// Wrong words: a wide mix of made-up ones, ordinary ones and near misses, like real mishearing.
func wrong(_ w: String, _ r: inout RNG) -> String {
    let syl = ["ba","ri","to","men","sal","ko","den","fi","lu","par","ti","gra","vel","mo","shen","wi","cro","na","pel","dus"]
    let plain = ["the","a","and","you","to","i","in","it","my","on","we","is","so","all","for","me"]
    switch Int.random(in: 0..<3, using: &r) {
    case 0: return plain.randomElement(using: &r)!
    case 1: return String(w.dropLast()) + "s"
    default: return (0..<Int.random(in: 1...3, using: &r)).map { _ in syl.randomElement(using: &r)! }.joined()
    }
}

/// What a recognizer might hear: some words wrong, some missing, over part of the song.
func mishear(_ lyrics: String, from: Double, to: Double, error: Double, seed: UInt64) -> [SpokenWord] {
    var r = RNG(s: seed)
    let all = lyrics.split(whereSeparator: \.isWhitespace).map(String.init)
    var t = 1.0, out: [SpokenWord] = []
    for w in all[Int(Double(all.count) * from)..<Int(Double(all.count) * to)] {
        t += 0.4
        let x = Double.random(in: 0..<1, using: &r)
        if x < error * 0.3 { continue }
        out.append(SpokenWord(text: x < error ? wrong(w, &r) : w, start: t, end: t + 0.35))
    }
    return out
}

func search(_ q: String) async -> [LyricsHit] {
    var c = URLComponents(string: "https://lrclib.net/api/search")!
    c.queryItems = [URLQueryItem(name: "q", value: q)]
    var r = URLRequest(url: c.url!); r.setValue("Encore", forHTTPHeaderField: "User-Agent")
    let cache = ProcessInfo.processInfo.environment["ENCORE_CACHE"].map {
        URL(fileURLWithPath: $0).appendingPathComponent(Data(q.utf8).map { String(format: "%02x", $0) }.joined().prefix(200) + ".json")
    }
    var d = cache.flatMap { try? Data(contentsOf: $0) } ?? Data()
    if d.isEmpty {
        r.timeoutInterval = 15
        for attempt in 0..<3 where d.isEmpty {
            if attempt > 0 { try? await Task.sleep(for: .seconds(attempt * 3)) }
            if let (got, resp) = try? await URLSession.shared.data(for: r) {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 { d = got } else { print("      lookup \"\(q)\": HTTP \(code)") }
            } else { print("      lookup \"\(q)\": no answer") }
        }
        if d.isEmpty { return [] }
        if let cache { try? d.write(to: cache, options: .atomic) }
    }
    guard let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
    return a.compactMap { x in
        guard let l = x["plainLyrics"] as? String, let t = x["trackName"] as? String, let n = x["artistName"] as? String else { return nil }
        return LyricsHit(title: t, artist: n, lyrics: l)
    }
}

// MARK: Sorting, on real lyrics fetched for the test (not stored here)

let wanted = ["hallelujah leonard cohen", "someone like you adele", "ne me quitte pas jacques brel", "let it be the beatles",
              "i'm yours jason mraz", "la vie en rose edith piaf", "stand by me ben e king", "creep radiohead"]
var texts: [String] = []
if only.isEmpty || !only.isSubset(of: ["basics", "speed", "edit"]) { await withTaskGroup(of: (Int, String?).self) { g in
    for (i, w) in wanted.enumerated() { g.addTask { (i, await search(w).first(where: { $0.lyrics.count > 300 })?.lyrics) } }
    var got: [Int: String] = [:]
    for await (i, l) in g { got[i] = l }
    texts = wanted.indices.compactMap { got[$0] }
} }
if only.isSubset(of: ["basics", "speed", "edit"]) && !only.isEmpty {
} else if only == ["fetch"] {
    print("      \(texts.count) of \(wanted.count) test lyrics ready")
} else if texts.count < wanted.count {
    failed += 1
    print("FAIL  sorting checks: only \(texts.count) of \(wanted.count) lyrics could be fetched")
} else {
    if on("sort") { for error in [0.2, 0.4, 0.55] {
        // Three takes of each song: all of it, the first 60 %, the last 60 %.
        var truth: [Int] = [], heard: [String] = []
        for (i, l) in texts.enumerated() {
            for (k, part) in [(0.0, 1.0), (0.0, 0.6), (0.4, 1.0)].enumerated() {
                truth.append(i)
                heard.append(mishear(l, from: part.0, to: part.1, error: error, seed: UInt64(i * 10 + k + 1)).map(\.text).joined(separator: " "))
            }
        }
        let f = heard.map(TextMatch.Features.init), lf = texts.map(TextMatch.Features.init)
        let groups = TextMatch.clusters(f)
        let mixed = groups.filter { Set($0.map { truth[$0] }).count > 1 }.count
        var right = 0, wrong = 0
        for (i, x) in f.enumerated() {
            let s = lf.map { TextMatch.score(heard: x, lyrics: $0) }
            let b = s.indices.max { s[$0] < s[$1] }!
            if s[b] >= TextMatch.lyricsThreshold { if b == truth[i] { right += 1 } else { wrong += 1 } }
        }
        let pct = Int(error * 100)
        print("      \(pct)% misheard: \(groups.count) groups for \(texts.count) songs, \(mixed) mixed; lyrics matched \(right)/\(f.count), \(wrong) wrong")
        check("no mixed groups at \(pct)%", mixed == 0)
        check("no wrong lyrics at \(pct)%", wrong == 0)
        if error <= 0.4 { check("lyrics found at \(pct)%", right == f.count) }
        if error <= 0.2 { check("groups complete at \(pct)%", groups.count == texts.count) }
    }

    }
    // MARK: Naming from the transcript alone
    if on("name") {
    let songs = texts
    let results = await withTaskGroup(of: [(Int, String, Bool)].self) { g in
        // Two at a time: the lyrics server turns away anyone faster.
        for lane in 0..<2 {
            g.addTask {
                var out: [(Int, String, Bool)] = []
                for i in stride(from: lane, to: songs.count, by: 2) {
                    let heard = mishear(songs[i], from: 0, to: 1, error: 0.25, seed: UInt64(100 + i)).map(\.text).joined(separator: " ")
                    var tried: [String] = []
                    let hit = try? await SongPicker.identify([heard]) { tried.append($0); return await search($0) }
                    out.append((i, "\(hit.map { "\($0.title) / \($0.artist)" } ?? "not found")  tried \(tried)", hit != nil))
                }
                return out
            }
        }
        var out: [(Int, String, Bool)] = []
        for await x in g { out += x }
        return out.sorted { $0.0 < $1.0 }
    }
    for r in results { print("      \(wanted[r.0]) → \(r.1)") }
    let named = results.filter(\.2).count
    // Songs whose title is hardly sung ("Creep") can't be found this way: the database has no lyric
    // search. They stay grouped under a phrase until they're named in the app.
    let misnamed = results.filter { r in r.2 && !wanted[r.0].split(separator: " ").prefix(2).allSatisfy { r.1.prefix { $0 != "/" }.lowercased().contains($0) || $0 == "leonard" } }
    check("songs named", named * 2 > texts.count, "\(named)/\(texts.count)")
    check("none named wrongly", misnamed.isEmpty, misnamed.map(\.1).joined(separator: "; "))

    }
    // MARK: Lyric timing
    if on("timing") {
    let l = texts[1]
    let sung = mishear(l, from: 0, to: 1, error: 0.3, seed: 9)
    if let lines = LyricsAlign.lines(script: l, heard: sung) {
        let words = l.split(whereSeparator: \.isWhitespace).count
        check("lines in order", zip(lines, lines.dropFirst()).allSatisfy { $0.start <= $1.start + 0.001 })
        // The word at position n was sung at 1.4 + 0.4 n.
        var n = 0, worst = 0.0
        for x in lines { worst = max(worst, abs(x.start - (1.4 + 0.4 * Double(n)))); n += x.text.split(separator: " ").count }
        check("line times close", worst < 2.5, "worst \(String(format: "%.2f", worst)) s over \(words) words")
    } else { check("lyrics timed", false) }
    check("wrong lyrics rejected", LyricsAlign.lines(script: texts[2], heard: sung) == nil)
    }
}

// MARK: A big library
if on("speed") {
    var r = RNG(s: 5)
    let vocab = (0..<3000).map { _ in wrong("x", &r) + String(Int.random(in: 0..<40, using: &r)) }
    let many = (0..<800).map { _ in (0..<200).map { _ in vocab.randomElement(using: &r)! }.joined(separator: " ") }
    let t0 = Date()
    let g = TextMatch.clusters(many.map(TextMatch.Features.init))
    let took = Date().timeIntervalSince(t0)
    check("800 recordings sorted in under 15 s", took < 15, "\(String(format: "%.1f", took)) s, \(g.count) groups")
}

// MARK: Recording and editing
if on("edit") {
    func seg(_ s: String, _ a: Double, _ b: Double) -> Segment { Segment(source: s, start: a, end: b) }
    var e = EditList()
    e.record(seg("a", 0, 10), at: 0)
    e.record(seg("b", 0, 5), at: e.duration)
    check("resume adds on", e.duration == 15 && e.cuts == [10])
    var x = e; x.record(seg("c", 0, 4), at: 3)
    check("replace keeps the length", x.segments == [seg("a", 0, 3), seg("c", 0, 4), seg("a", 7, 10), seg("b", 0, 5)] && x.duration == 15)
    x = e; x.record(seg("c", 0, 20), at: 12)
    check("replace runs past the end", x.duration == 32 && x.segments.count == 3)
    x = e; x.trim(2, 12); check("trim", x.segments == [seg("a", 2, 10), seg("b", 0, 2)])
    x.delete(1, 9); check("delete", x.segments == [seg("a", 2, 3), seg("b", 1, 2)] && x.duration == 2)
    x = e; x.delete(4, 4); check("empty delete changes nothing", x == e)
    x = e; x.delete(0, 99); check("delete all", x.segments.isEmpty && x.duration == 0)
    let old = try! JSONDecoder().decode(EditList.self, from: JSONEncoder().encode(e)); check("edit saved and loaded", old == e)
    let p = e.peaks(["a": [Float](repeating: 1, count: 500), "b": [Float](repeating: 0.5, count: 250)], rate: 50)
    check("waveform", p.count == 750 && p[499] == 1 && p[500] == 0.5)
    var many = EditList((0..<300).map { _ in seg("a", 0, 0.031) }); many.delete(0, 0.031)
    check("waveform length holds over many cuts", abs(Double(many.peaks(["a": [1, 1, 1]], rate: 50).count) / 50 - many.duration) < 0.021)
    var d = Declick(cuts: [1], rate: 1000)
    let g = (0..<2000).map { d.gain($0) }
    check("cut is silent, the rest untouched", g[1000] == 0 && g[900] == 1 && g[1100] == 1 && g[998] == 0.5)
    let quiet = [Float](repeating: 0.5, count: 100) + [Float](repeating: 0.001, count: 150) + [Float](repeating: 0.4, count: 100) + [Float](repeating: 0.001, count: 40) + [Float](repeating: 0.5, count: 60)
    check("long silence found, short one left", Silence.find(quiet, rate: 50) == [2...5])
    check("silent recording isn't skipped", Silence.find([Float](repeating: 0.0005, count: 900), rate: 50).isEmpty)

    // Enhance: a quiet take with rumble comes out louder, cleaner and never clipping.
    var fx = VoiceFX.cover; fx.reverb = 0; fx.gain = Loudness.voiceGain(level: -38)
    func level(_ f: Double, _ amp: Double) -> (rms: Double, peak: Double) {
        let chain = VoiceChain(rate: 48000, channels: 1, fx: fx)
        var buf = (0..<96000).map { Float(amp * sin(2 * .pi * f * Double($0) / 48000)) }
        buf.withUnsafeMutableBufferPointer { b in
            for o in stride(from: 0, to: 96000, by: 1024) { chain.process([b.baseAddress! + o], frames: min(1024, 96000 - o)) }
        }
        let t = buf[48000...]
        return ((t.reduce(0) { $0 + Double($1 * $1) } / Double(t.count)).squareRoot(), Double(t.map(abs).max()!))
    }
    let voice = level(440, 0.018), hum = level(30, 0.018), shout = level(440, 0.9)
    check("quiet voice raised", voice.rms > 0.08, String(format: "%.3f from 0.013", voice.rms))
    check("rumble cut", hum.rms < voice.rms * 0.1)
    check("never clips", shout.peak < 1)
}

// MARK: Phrases, names, dates
if on("basics") {
let t = TextMatch.tokens("Well I've been afraid of changin' cause I built my life around you")
check("phrase found", TextMatch.contains(t, phrase: "afraid of changing"))
check("phrase absent", !TextMatch.contains(t, phrase: "yellow submarine"))
check("title cleaned", SongPicker.clean(title: "Adele - Hello (Official Music Video)", artist: "Adele") == "Hello")
check("bracketed title kept", SongPicker.clean(title: "(Untitled)", artist: "X") == "(Untitled)")
check("memo date", MemoName.date(from: "20231024 153012-1A2B3C4D.m4a") != nil && MemoName.date(from: "New Recording 12.m4a") == nil)

// MARK: Queue
let ids = (0..<6).map { _ in UUID() }
var q = PlayQueue()
q.play(ids, startingAt: ids[2], shuffle: false)
check("starts where asked", q.current == ids[2])
q.setShuffle(true)
check("shuffle keeps current", q.current == ids[2] && Set(q.items) == Set(ids) && q.upNext.count == 5)
q.setShuffle(false)
check("unshuffle restores", q.items == ids && q.current == ids[2])
q.playNext(ids[5]); check("play next", q.upNext.first == ids[5] && q.items.count == 6)
q.playNext(ids[0]); check("play next from before", q.current == ids[2] && q.upNext.first == ids[0] && q.items.count == 6)
q.moveUpNext(from: IndexSet(integer: 0), to: 2); check("move", Array(q.upNext)[1] == ids[0] && q.items.count == 6)
q.play(ids, startingAt: ids[5], shuffle: false)
check("ends", !q.next(auto: true))
q.repeatMode = .all; check("repeat all", q.next(auto: true) && q.current == ids[0])
q.repeatMode = .one; check("repeat one", q.next(auto: true) && q.current == ids[0])
check("skip leaves repeat one", q.next(auto: false) && q.current == ids[1])
check("remove current", q.remove(ids[1]) && q.current == ids[2])
}
print(failed == 0 ? "All good" : "\(failed) failed")
exit(failed == 0 ? 0 : 1)
