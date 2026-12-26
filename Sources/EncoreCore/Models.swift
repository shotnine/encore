import Foundation

/// One recognised word and when it was sung.
public struct SpokenWord: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    /// How sure the recognizer is (0…1); used to choose between languages.
    public var confidence: Double
    public init(text: String, start: Double, end: Double, confidence: Double = 1) {
        self.text = text; self.start = start; self.end = end; self.confidence = confidence
    }
}

public struct LyricLine: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

public enum TranscriptState: String, Codable, Sendable { case waiting, done, failed }

/// A voice memo the app holds a copy of.
public struct Recording: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    /// Path inside the app's Documents folder.
    public var path: String
    public var fingerprint: String
    /// The name it had in Voice Memos, if any.
    public var memoTitle: String
    /// A name typed in this app; wins over everything else.
    public var customTitle: String?
    public var date: Date
    public var added = Date()
    public var duration: Double
    public var state: TranscriptState = .waiting
    public var failure: String?
    public var words: [SpokenWord] = []
    public var songID: UUID?
    /// The song was chosen (or cleared) by hand: automatic sorting leaves it alone.
    public var songLocked = false
    /// Lyrics lined up with this recording. Empty when they couldn't be.
    public var lines: [LyricLine] = []
    /// The song `lines` was made for, so it's redone when the song changes.
    public var linedUpWith: UUID?
    /// The online lookup ran for this recording by itself (it isn't repeated).
    public var lookedUp = false
    public var favorite = false
    public var plays = 0
    public var lastPlayed: Date?
    // Optional, so libraries saved by earlier versions still load.
    /// The audio from before the first edit, kept in the app's own storage.
    public var original: String?
    /// What the file was when it came in, so bringing the same memo in again is noticed after an edit.
    public var importedPrint: String?
    public var recordedHere: Bool?
    public var deleted: Date?

    public init(path: String, fingerprint: String, memoTitle: String, date: Date, duration: Double) {
        self.path = path; self.fingerprint = fingerprint; self.memoTitle = memoTitle
        self.date = date; self.duration = duration
    }

    public var transcript: String { words.map(\.text).joined(separator: " ") }
}

/// A song that one or more recordings are covers of.
public struct Song: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var title: String
    public var artist = ""
    /// Full lyrics, when known.
    public var lyrics: String?
    /// False while the title is only a phrase from the recording.
    public var named = false
    /// The lookup ran and found nothing, so it isn't repeated at every launch.
    public var lookedUp = false
    public init(title: String) { self.title = title }
}

/// A hand-made playlist, or (with phrases) one that fills itself from what's sung.
public struct Playlist: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var items: [UUID] = []
    public var phrases: [String] = []
    public init(name: String, items: [UUID] = [], phrases: [String] = []) {
        self.name = name; self.items = items; self.phrases = phrases
    }
    public var isSmart: Bool { !phrases.isEmpty }
}

public enum MemoName {
    /// Voice Memos files are called "20231024 153012-1A2B3C4D.m4a": the date is in the name.
    public static func date(from name: String) -> Date? {
        let c = Array(name.utf8)
        guard c.count >= 15, c[8] == 32 || c[8] == 45 || c[8] == 95 else { return nil }
        func num(_ a: Int, _ n: Int) -> Int? {
            var v = 0
            for x in c[a..<(a + n)] { guard x >= 48, x <= 57 else { return nil }; v = v * 10 + Int(x) - 48 }
            return v
        }
        guard let y = num(0, 4), let mo = num(4, 2), let d = num(6, 2), let h = num(9, 2), let mi = num(11, 2), let s = num(13, 2),
              (1990...2100).contains(y), (1...12).contains(mo), (1...31).contains(d), h < 24, mi < 60, s < 60 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))
    }
}
