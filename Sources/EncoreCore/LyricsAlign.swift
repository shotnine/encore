import Foundation

/// Lines up pasted lyrics (or a script) with the words the speech recognizer heard, so the lyrics
/// show the real words at the time they're sung. Misheard words still anchor by similarity
/// (accents, case and punctuation are ignored); words the recognizer missed get times shared
/// out between the neighbours it did hear.
public enum LyricsAlign {
    struct Word { let text: String; let line: Int; var start = 0.0; var end = 0.0; var timed = false; var sure = false }

    /// Words from the lyrics, with the line each is on (blank lines don't count).
    static func words(in script: String) -> [Word] {
        var out: [Word] = []
        var line = 0
        for raw in script.components(separatedBy: .newlines) {
            let parts = raw.split(whereSeparator: \.isWhitespace).map(String.init).filter { !key($0).isEmpty }
            guard !parts.isEmpty else { continue }
            out += parts.map { Word(text: $0, line: line) }
            line += 1
        }
        return out
    }

    /// Lower case, no accents, letters and digits only: "T'aime," → "taime".
    public static func key(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// 0 (nothing alike) … 1 (same).
    public static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return a.isEmpty ? 0 : 1 }
        let x = Array(a), y = Array(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Below this, a pair isn't treated as the same word.
    static let minMatch = 0.45
    static let gap = -0.35

    /// Times the lyric words from the heard words. Returns only the words that belong in the recording:
    /// lyrics before the first heard word or after the last one are left out (the recording may hold
    /// only part of the song), and so is a long stretch nobody sang (a verse that was cut).
    static func align(script: String, heard: [SpokenWord]) -> [Word] {
        var lyr = words(in: script)
        let rec = heard.filter { !key($0.text).isEmpty }
        guard !lyr.isEmpty, !rec.isEmpty else { return [] }
        let lk = lyr.map { key($0.text) }, rk = rec.map { key($0.text) }
        let n = lyr.count, m = rec.count

        // Global alignment (Needleman–Wunsch) where a match scores by similarity. Free skips at
        // both ends of the lyrics, so the video can start and end mid-song.
        var score = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        var move = [[UInt8]](repeating: [UInt8](repeating: 0, count: m + 1), count: n + 1)   // 1 diag, 2 up (skip lyric), 3 left (skip heard)
        for j in 1...m { score[0][j] = score[0][j - 1] + gap; move[0][j] = 3 }
        for i in 1...n { score[i][0] = 0; move[i][0] = 2 }                                    // free leading lyrics
        for i in 1...n {
            for j in 1...m {
                let s = similarity(lk[i - 1], rk[j - 1])
                let diag = score[i - 1][j - 1] + (s >= minMatch ? s * 2 - 0.5 : -1)
                let up = score[i - 1][j] + (j == m ? 0 : gap)                                    // free trailing lyrics
                let left = score[i][j - 1] + gap
                if diag >= up, diag >= left { score[i][j] = diag; move[i][j] = 1 }
                else if up >= left { score[i][j] = up; move[i][j] = 2 }
                else { score[i][j] = left; move[i][j] = 3 }
            }
        }
        var i = n, j = m
        while i > 0, j > 0 {
            switch move[i][j] {
            case 1:
                if similarity(lk[i - 1], rk[j - 1]) >= minMatch {
                    lyr[i - 1].start = rec[j - 1].start; lyr[i - 1].end = rec[j - 1].end; lyr[i - 1].timed = true
                    lyr[i - 1].sure = similarity(lk[i - 1], rk[j - 1]) >= 0.8
                }
                i -= 1; j -= 1
            case 2: i -= 1
            default: j -= 1
            }
        }

        let anchors = lyr.indices.filter { lyr[$0].timed }
        guard let first = anchors.first, let last = anchors.last else { return [] }
        // Words on the same line as the first / last heard word are kept and placed next to it.
        var lo = first, hi = last
        while lo > 0, lyr[lo - 1].line == lyr[first].line { lo -= 1 }
        while hi < n - 1, lyr[hi + 1].line == lyr[last].line { hi += 1 }
        let typical = 0.35
        for k in stride(from: first - 1, through: lo, by: -1) {
            let next = lyr[k + 1].start
            lyr[k].end = next; lyr[k].start = max(0, next - typical)
        }
        if hi > last {
            for k in (last + 1)...hi {
                let prev = lyr[k - 1].end
                lyr[k].start = prev; lyr[k].end = prev + typical
            }
        }

        // Missed words between two heard ones share the time between them, by length.
        var keep = [Bool](repeating: true, count: n)
        for (a, b) in zip(anchors, anchors.dropFirst()) where b - a > 1 {
            let run = (a + 1)..<b
            let from = lyr[a].end, to = max(lyr[b].start, from)
            // A long run squeezed into almost no time was never sung here (e.g. a verse left out).
            if run.count >= 8, (to - from) / Double(run.count) < 0.12 { run.forEach { keep[$0] = false }; continue }
            let weights = run.map { Double(max(key(lyr[$0].text).count, 1)) + 1 }
            let total = weights.reduce(0, +)
            var t = from
            for (k, w) in zip(run, weights) {
                let d = (to - from) * w / total
                lyr[k].start = t; lyr[k].end = t + d; t += d
            }
        }
        return (lo...hi).filter { keep[$0] }.map { lyr[$0] }
    }

    /// Timed lines for the lyrics view, or nil when too little of the lyrics was recognised to trust the times.
    public static func lines(script: String, heard: [SpokenWord]) -> [LyricLine]? {
        let words = align(script: script, heard: heard)
        guard words.count >= 4, Double(words.filter(\.sure).count) / Double(words.count) >= 0.25 else { return nil }
        var out: [LyricLine] = []
        var last = -1
        for w in words {
            if w.line == last {
                out[out.count - 1].text += " " + w.text
                out[out.count - 1].end = w.end
            } else {
                out.append(LyricLine(text: w.text, start: w.start, end: w.end))
                last = w.line
            }
        }
        return out
    }

    /// Lines made from the recognised words alone: a new one at a pause, or when it gets long.
    public static func lines(heard: [SpokenWord]) -> [LyricLine] {
        var out: [LyricLine] = []
        var count = 0
        for w in heard {
            if let l = out.last, w.start - l.end <= 0.6, count < 8, w.end - l.start < 7 {
                out[out.count - 1].text += " " + w.text
                out[out.count - 1].end = max(l.end, w.end)
                count += 1
            } else {
                out.append(LyricLine(text: w.text, start: w.start, end: w.end))
                count = 1
            }
        }
        return out
    }
}
