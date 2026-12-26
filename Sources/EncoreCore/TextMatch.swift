import Foundation

/// Decides whether two pieces of text are the same song. Speech recognition of singing gets many
/// words wrong, so nothing here needs an exact match: texts are compared by the pairs of nearby
/// words they share, with pairs of common words ("and the") counting for little.
public enum TextMatch {
    static let common: Set<String> = Set("""
    a an the and or but if so to of in on at by for from with as is are was were be been am im its it this that these those
    i you he she we they me my your his her our their us them do dont did does not no yes oh ooh ah yeah la na hey uh mm hmm
    just like know go get got can cant will wont ill youre ive thats there what when where who how all up out down now
    le la les un une des de du et ou mais que qui je tu il elle on nous vous ils elles me te se ce cest est suis es pas ne
    dans sur pour avec sans mon ma mes ton ta tes son sa ses jai au aux en y a plus tout
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// A phrase ending on one of these is cut off.
    static let dangling: Set<String> = Set("a an the and or but if so to of in at by for from with as my your his her our their i le la les un une des de du et ou mon ma mes ton ta tes je tu il que qui".split(separator: " ").map(String.init))

    /// Word pairs, each as a hash whose lowest two bits say how much it counts. Sorted, so two
    /// texts are compared in one pass.
    public struct Features: Sendable {
        var pairs: [UInt64] = []
        var weight = 0.0
        public private(set) var words = 0
        public init(_ text: String) {
            let t = TextMatch.tokens(text)
            words = t.count
            let plain = t.map { common.contains($0) }
            var set: Set<UInt64> = []
            for i in t.indices {
                for j in (i + 1)..<(i + 3) where j < t.count && t[i] != t[j] {
                    var h: UInt64 = 0xcbf29ce484222325
                    for x in t[i].utf8 { h = (h ^ UInt64(x)) &* 0x100000001b3 }
                    h = (h ^ 0xff) &* 0x100000001b3
                    for x in t[j].utf8 { h = (h ^ UInt64(x)) &* 0x100000001b3 }
                    set.insert(h & ~3 | UInt64((plain[i] ? 0 : 1) + (plain[j] ? 0 : 1)))
                }
            }
            pairs = set.sorted()
            weight = pairs.reduce(0) { $0 + TextMatch.weight($1) }
        }
    }

    public static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { LyricsAlign.key(String($0)) }.filter { !$0.isEmpty }
    }

    static func weight(_ pair: UInt64) -> Double {
        let n = pair & 3
        return n == 2 ? 1 : n == 1 ? 0.5 : 0.08
    }

    /// Fewest words a recording needs before it's sorted by them.
    public static let minWords = 8

    static func shared(_ a: Features, _ b: Features) -> Double {
        var i = 0, j = 0, sum = 0.0
        while i < a.pairs.count, j < b.pairs.count {
            let x = a.pairs[i], y = b.pairs[j]
            if x == y { sum += weight(x); i += 1; j += 1 } else if x < y { i += 1 } else { j += 1 }
        }
        return sum
    }

    /// How much of what was heard is in these lyrics (0…1); 0 when there's too little to say.
    public static func score(heard: Features, lyrics: Features) -> Double {
        guard heard.words >= minWords, heard.weight > 0 else { return 0 }
        let s = shared(heard, lyrics)
        return s >= 2.5 ? s / heard.weight : 0
    }
    public static let lyricsThreshold = 0.16

    /// How alike two recordings are, against the shorter one.
    public static func score(_ a: Features, _ b: Features) -> Double {
        guard a.words >= minWords, b.words >= minWords else { return 0 }
        let s = shared(a, b)
        return s >= 3 ? s / max(min(a.weight, b.weight), 1) : 0
    }
    public static let recordingThreshold = 0.14

    /// Groups recordings that sound like the same song. Every index appears once.
    public static func clusters(_ f: [Features]) -> [[Int]] {
        // Closest pairs first. Two groups join only if they're alike on the whole, so one chance
        // resemblance can't chain different songs together.
        var pair = [[Double]](repeating: [Double](repeating: 0, count: f.count), count: f.count)
        var links: [(Int, Int, Double)] = []
        for i in f.indices {
            for j in f.indices where j > i {
                let s = score(f[i], f[j])
                pair[i][j] = s; pair[j][i] = s
                if s >= recordingThreshold { links.append((i, j, s)) }
            }
        }
        var group = Array(f.indices), members = f.indices.map { [$0] }
        for (i, j, _) in links.sorted(by: { $0.2 > $1.2 }) where group[i] != group[j] {
            let (a, b) = (group[i], group[j])
            var sum = 0.0
            for x in members[a] { for y in members[b] { sum += pair[x][y] } }
            guard sum / Double(members[a].count * members[b].count) >= recordingThreshold * 0.6 else { continue }
            for y in members[b] { group[y] = a }
            members[a] += members[b]
            members[b] = []
        }
        return members.filter { !$0.isEmpty }.map { $0.sorted() }.sorted { $0[0] < $1[0] }
    }

    /// Phrases likely to be the title: the ones repeated most, longer and less ordinary ones first.
    /// Keeps the original spelling, for display and for searching.
    public static func titlePhrases(_ texts: [String], limit: Int = 12) -> [String] {
        var count: [String: Int] = [:], spelling: [String: String] = [:]
        for text in texts {
            let raw = text.split(whereSeparator: \.isWhitespace)
                .map { String($0).trimmingCharacters(in: CharacterSet.alphanumerics.inverted) }.filter { !LyricsAlign.key($0).isEmpty }
            let keys = raw.map(LyricsAlign.key)
            for n in 1...6 where raw.count >= n {
                for i in 0...(raw.count - n) {
                    let k = keys[i..<(i + n)]
                    if n == 1, common.contains(k.first!) || k.first!.count < 5 { continue }
                    if k.allSatisfy({ common.contains($0) }) { continue }
                    let id = k.joined(separator: " ")
                    count[id, default: 0] += 1
                    if spelling[id] == nil { spelling[id] = raw[i..<(i + n)].joined(separator: " ") }
                }
            }
        }
        func value(_ id: String, _ c: Int) -> Double {
            let w = id.split(separator: " ").map(String.init)
            let solid = Double(w.filter { !common.contains($0) }.count)
            // Three to five words is the sweet spot; a phrase ending on "the" or "my" is a cut-off one.
            let length = [0.55, 0.85, 1.05, 1.1, 1.0, 0.9][w.count - 1]
            let cut = dangling.contains(w.last!) && w.count > 1 ? 0.6 : 1
            return Double(c - 1) * length * cut * (0.6 + 0.4 * solid / Double(w.count))
        }
        let ranked = count.filter { $0.value >= ($0.key.contains(" ") ? 2 : 3) }.map { ($0.key, value($0.key, $0.value)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        var out: [String] = [], seen: [Set<Substring>] = [], topics: [Set<Substring>: Int] = [:]
        for (id, _) in ranked {
            // A chorus sung over and over gives the same words starting at each one of them: keep one.
            // And at most two phrases about the same main words, so different ideas get their turn.
            let w = Set(id.split(separator: " ")), topic = w.filter { !common.contains(String($0)) }
            if seen.contains(w) || topics[topic, default: 0] >= 2 { continue }
            if topics.contains(where: { $0.value >= 2 && $0.key.count > 1 && topic.isSubset(of: $0.key) && topic.count > 1 }) { continue }
            seen.append(w); topics[topic, default: 0] += 1; out.append(id)
            if out.count == limit { break }
        }
        return out.map { spelling[$0] ?? $0 }
    }

    /// True when the phrase is sung somewhere in the text, allowing for misheard words.
    public static func contains(_ text: [String], phrase: String) -> Bool {
        let p = tokens(phrase)
        guard !p.isEmpty, text.count >= p.count else { return false }
        let need = p.count == 1 ? 0.85 : 0.76
        for i in 0...(text.count - p.count) {
            var sum = 0.0
            for j in p.indices {
                sum += LyricsAlign.similarity(p[j], text[i + j])
                if sum + Double(p.count - 1 - j) < need * Double(p.count) { break }
            }
            if sum >= need * Double(p.count) { return true }
        }
        return false
    }
}

/// A song from the lyrics database.
public struct LyricsHit: Sendable, Equatable {
    public var title: String, artist: String, lyrics: String
    public init(title: String, artist: String, lyrics: String) { self.title = title; self.artist = artist; self.lyrics = lyrics }
}

public enum SongPicker {
    /// Finds the song by looking up its likely titles and comparing full lyrics with what was heard.
    /// `search` asks the lyrics database, which only knows titles and artists, not lines.
    public static func identify(_ texts: [String], tries: Int = 12, search: (String) async throws -> [LyricsHit]) async throws -> LyricsHit? {
        let heard = texts.joined(separator: "\n")
        var hits: [LyricsHit] = []
        for p in TextMatch.titlePhrases(texts, limit: tries) {
            hits += try await search(p)
            if let b = best(hits, heard: heard), b.score > 0.35 { break }
        }
        guard let found = best(hits, heard: heard) else { return nil }
        // Once more by its title, to see who it's usually listed under.
        hits += try await search(found.hit.title)
        return best(hits, heard: heard)?.hit
    }

    /// Not the song's own listing: karaoke tracks, tributes and so on.
    static func isOdd(_ s: String) -> Bool {
        s.range(of: "karaoke|tribute|remix|instrumental|made famous|originally|soundtrack", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// "Adele - Hello (Official Music Video)" by Adele → "Hello".
    public static func clean(title: String, artist: String) -> String {
        var t = title.replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "’", with: "'")
        while let r = t.range(of: #"\s*[\(\[][^\)\]]*[\)\]]\s*$"#, options: .regularExpression), r.lowerBound > t.startIndex { t.removeSubrange(r) }
        let parts = t.components(separatedBy: " - ")
        if parts.count > 1 {
            let a = LyricsAlign.key(artist)
            if LyricsAlign.key(parts[0]) == a, !isOdd(parts[1]) { t = parts.dropFirst().joined(separator: " - ") }
            else { t = parts[0] }
        }
        t = t.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? title : t
    }

    /// The hit whose lyrics match what was heard, or nil. Many artists release the same song, so
    /// among equally good matches the title and artist listed most often win.
    public static func best(_ hits: [LyricsHit], heard: String) -> (hit: LyricsHit, score: Double)? {
        let f = TextMatch.Features(heard)
        let scored = hits.map { ($0, TextMatch.score(heard: f, lyrics: TextMatch.Features($0.lyrics))) }
        guard let top = scored.map(\.1).max(), top >= TextMatch.lyricsThreshold else { return nil }
        let close = scored.filter { $0.1 >= top * 0.88 }
        var titles: [String: Int] = [:], artists: [String: Int] = [:]
        for (h, _) in close {
            titles[LyricsAlign.key(clean(title: h.title, artist: h.artist)), default: 0] += 1
            artists[LyricsAlign.key(h.artist), default: 0] += 1
        }
        func votes(_ h: LyricsHit) -> Double {
            let odd = isOdd(h.title + " " + h.artist)
            let t = LyricsAlign.key(clean(title: h.title, artist: h.artist)), a = LyricsAlign.key(h.artist)
            return Double(titles[t]! + artists[a]!) - (odd || t == a ? 50 : 0)
        }
        var pick = close[0]
        for c in close.dropFirst() {
            let (v, p) = (votes(c.0), votes(pick.0))
            if v > p || (v == p && c.1 > pick.1) { pick = c }
        }
        var h = pick.0
        h.title = clean(title: h.title, artist: h.artist)
        h.artist = h.artist.replacingOccurrences(of: "&#39;", with: "'")
        return (h, pick.1)
    }
}
