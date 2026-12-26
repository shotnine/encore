import Foundation

/// A stretch of one source file.
public struct Segment: Codable, Equatable, Sendable {
    public var source: String
    public var start: Double
    public var end: Double
    public init(source: String, start: Double, end: Double) { self.source = source; self.start = start; self.end = end }
    public var length: Double { end - start }
}

/// A recording being edited: stretches of the files it's made from, in order. The files themselves
/// never change, so every edit can be undone.
public struct EditList: Codable, Equatable, Sendable {
    public private(set) var segments: [Segment] = []
    static let tiny = 0.001

    public init(_ segments: [Segment] = []) { self.segments = segments.filter { $0.length > Self.tiny } }

    public var duration: Double { segments.reduce(0) { $0 + $1.length } }

    public func slice(_ from: Double, _ to: Double) -> [Segment] {
        var out: [Segment] = [], t = 0.0
        for s in segments {
            let a = max(from, t), b = min(to, t + s.length)
            if b - a > Self.tiny { out.append(Segment(source: s.source, start: s.start + a - t, end: s.start + b - t)) }
            t += s.length
        }
        return out
    }

    /// Keeps only this part.
    public mutating func trim(_ from: Double, _ to: Double) { segments = slice(from, to) }

    /// Takes this part out and closes the gap.
    public mutating func delete(_ from: Double, _ to: Double) { self = EditList(joined(slice(0, from) + slice(to, .infinity))) }

    /// Records over what's there from `at`, going on past the end if it's longer. At the end, it adds on.
    public mutating func record(_ new: Segment, at: Double) {
        let at = min(max(at, 0), duration)
        self = EditList(joined(slice(0, at) + [new] + slice(at + new.length, .infinity)))
    }

    /// Neighbours that follow on from each other in the same file become one, so there's no false cut.
    private func joined(_ s: [Segment]) -> [Segment] {
        s.reduce(into: []) { out, x in
            if let l = out.last, l.source == x.source, abs(l.end - x.start) < Self.tiny { out[out.count - 1].end = x.end } else { out.append(x) }
        }
    }

    /// Times where two pieces meet.
    public var cuts: [Double] {
        var t = 0.0
        return segments.dropLast().map { t += $0.length; return t }
    }

    /// The waveform of the result, from each source's own.
    public func peaks(_ sources: [String: [Float]], rate: Double) -> [Float] {
        var out: [Float] = [], t = 0.0
        for s in segments {
            t += s.length
            // Count from the running total, so rounding doesn't build up over many pieces.
            let n = Int((t * rate).rounded()) - out.count
            let from = Int((s.start * rate).rounded()), p = sources[s.source] ?? []
            for i in 0..<max(n, 0) { out.append(p.indices.contains(from + i) ? p[from + i] : 0) }
        }
        return out
    }
}

/// Turns the sound down to nothing for a moment around each cut, so pieces meet without a click.
public struct Declick: Sendable {
    let cuts: [Int], fade: Int
    var next = 0
    public init(cuts: [Double], rate: Double) { self.cuts = cuts.map { Int($0 * rate) }; fade = max(Int(0.004 * rate), 1) }

    /// The level for this sample; call with rising positions.
    public mutating func gain(_ position: Int) -> Float {
        while next < cuts.count, position > cuts[next] + fade { next += 1 }
        guard next < cuts.count else { return 1 }
        return min(Float(abs(position - cuts[next])) / Float(fade), 1)
    }
}

public enum Silence {
    /// Quiet stretches worth skipping, in seconds, judged against how loud the recording is.
    public static func find(_ peaks: [Float], rate: Double, atLeast: Double = 1.5) -> [ClosedRange<Double>] {
        guard peaks.count > 10 else { return [] }
        let loud = peaks.sorted()[Int(Double(peaks.count) * 0.9)]
        guard loud > 0.003 else { return [] }
        let limit = max(loud * 0.05, 0.002)
        var out: [ClosedRange<Double>] = [], from: Int?
        for i in 0...peaks.count {
            if i < peaks.count, peaks[i] < limit { if from == nil { from = i }; continue }
            if let f = from, Double(i - f) / rate >= atLeast { out.append(Double(f) / rate...Double(i) / rate) }
            from = nil
        }
        return out
    }
}
