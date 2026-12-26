import AVFoundation
import EncoreCore
import Speech

enum ListenError: LocalizedError {
    case notAllowed, unavailable, noSound, modelDownload
    var errorDescription: String? {
        switch self {
        case .notAllowed: return "Encore isn't allowed to use speech recognition. Turn it on in Settings → Encore."
        case .unavailable: return "On-device speech recognition isn't available for this language."
        case .noSound: return "This recording has no sound that can be read."
        case .modelDownload: return "The speech model couldn't be downloaded. Connect to the internet and try again (it's only needed once)."
        }
    }
    /// Problems with the setup rather than with one recording: no use trying the next one.
    var stopsEverything: Bool { self != .noSound }
}

/// Turns a recording into timed words, always on the phone. (From VertVid's captions.)
enum Listener {
    typealias Progress = @MainActor (Double, String) -> Void
    /// Pieces short enough for the older recognizer (it stops after about a minute), overlapping so a
    /// word on a cut is heard whole once.
    static let chunk = 50.0
    static let overlap = 2.0

    static let languages: [String] = SFSpeechRecognizer.supportedLocales().map(\.identifier).sorted {
        (Locale.current.localizedString(forIdentifier: $0) ?? $0) < (Locale.current.localizedString(forIdentifier: $1) ?? $1)
    }

    static func transcribe(_ url: URL, duration: Double, locales: [Locale], progress: @escaping Progress) async throws -> [SpokenWord] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Listen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var heard: [[SpokenWord]] = []
        if #available(iOS 26, *), let modern = await ModernListener.locales(for: locales) {
            // Layered and video recordings can't be opened as a plain audio file: flatten those first.
            var source = url
            if (try? AVAudioFile(forReading: url)) == nil {
                source = dir.appendingPathComponent("all.m4a")
                try await export(url, from: 0, to: duration, into: source)
            }
            heard = try await ModernListener.transcribe(source, locales: modern, total: duration, progress: progress)
        } else {
            for (i, locale) in locales.enumerated() {
                heard.append(try await older(url, total: duration, locale: locale, dir: dir) { p, text in
                    progress((Double(i) + p) / Double(locales.count), text)
                })
            }
        }
        return heard.count == 1 ? heard[0] : merge(heard)
    }

    // MARK: Choosing the language phrase by phrase

    /// A new phrase starts after a pause this long (in any of the transcripts).
    static let phraseGap = 0.45
    /// Phrases longer than this are split at their longest pause, so a switch mid-verse is caught.
    static let maxPhrase = 7.0

    /// Picks, for each phrase, the transcript the recognizer was surest of. A model hearing the
    /// other language gives low confidence (or nothing), so the right one wins.
    static func merge(_ heard: [[SpokenWord]]) -> [SpokenWord] {
        let all = heard.flatMap { $0 }.sorted { $0.start < $1.start }
        guard !all.isEmpty else { return [] }
        // Phrases: stretches where some transcript has a word, split at pauses.
        var phrases: [(start: Double, end: Double)] = []
        var cur = (start: all[0].start, end: all[0].end)
        for w in all.dropFirst() {
            if w.start - cur.end > phraseGap { phrases.append(cur); cur = (w.start, w.end) }
            else { cur.end = max(cur.end, w.end) }
        }
        phrases.append(cur)
        phrases = phrases.flatMap { split($0, words: all) }

        func mid(_ w: SpokenWord) -> Double { (w.start + w.end) / 2 }
        var out: [SpokenWord] = []
        for p in phrases {
            var best: [SpokenWord] = []
            var bestScore = -1.0
            for words in heard {
                let inside = words.filter { mid($0) >= p.start && mid($0) <= p.end }
                guard !inside.isEmpty else { continue }
                // Mean confidence, weighted by how long each word lasts.
                let dur = inside.map { max($0.end - $0.start, 0.05) }
                let score = zip(inside, dur).map { $0.confidence * $1 }.reduce(0, +) / dur.reduce(0, +)
                if score > bestScore { bestScore = score; best = inside }
            }
            out += best
        }
        return out
    }

    /// Splits a long phrase at its longest pause until each piece is short enough.
    private static func split(_ p: (start: Double, end: Double), words: [SpokenWord]) -> [(start: Double, end: Double)] {
        guard p.end - p.start > maxPhrase else { return [p] }
        let inside = words.filter { $0.start >= p.start && $0.end <= p.end }.sorted { $0.start < $1.start }
        var cut: Double?
        var widest = -Double.infinity
        var reach = inside.first?.end ?? p.start
        for w in inside.dropFirst() {
            let gap = w.start - reach
            let at = (reach + w.start) / 2
            // Only cut away from the ends, so both halves have something in them.
            if gap > widest, at - p.start > 1, p.end - at > 1 { widest = gap; cut = at }
            reach = max(reach, w.end)
        }
        guard let c = cut else { return [p] }
        return split((p.start, c), words: words) + split((c, p.end), words: words)
    }

    /// iOS 17–25 (or a language the newer model lacks): SFSpeechRecognizer on overlapping pieces.
    private static func older(_ source: URL, total: Double, locale: Locale, dir: URL, progress: @escaping Progress) async throws -> [SpokenWord] {
        let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard status == .authorized else { throw ListenError.notAllowed }
        // On the phone only: voice memos can be private.
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition
        else { throw ListenError.unavailable }
        var words: [SpokenWord] = []
        var from = 0.0, n = 0
        while from < total - 0.05 {
            try Task.checkCancellation()
            let start = max(0, from - overlap), to = min(from + chunk, total)
            // The earlier piece keeps words before the middle of the overlap, this one the rest.
            let keepFrom = n == 0 ? 0 : from - overlap / 2
            let keepTo = to >= total ? Double.infinity : to - overlap / 2
            let part = dir.appendingPathComponent("\(locale.identifier)-\(n).m4a")
            try await export(source, from: start, to: to, into: part)
            words += try await recognize(part, recognizer: recognizer)
                .map { SpokenWord(text: $0.text, start: $0.start + start, end: $0.end + start, confidence: $0.confidence) }
                .filter { $0.start >= keepFrom && $0.start < keepTo }
            n += 1; from = to
            await progress(from / total, "Listening…")
        }
        return words
    }

    private static func export(_ source: URL, from: Double, to: Double, into url: URL) async throws {
        guard let s = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A) else { throw ListenError.noSound }
        s.outputURL = url
        s.outputFileType = .m4a
        s.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in s.exportAsynchronously { c.resume() } }
        if s.status != .completed { throw ListenError.noSound }
    }

    private static func recognize(_ url: URL, recognizer: SFSpeechRecognizer) async throws -> [SpokenWord] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = true
        return try await withCheckedThrowingContinuation { c in
            var done = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !done else { return }
                if let result, result.isFinal {
                    done = true
                    c.resume(returning: result.bestTranscription.segments.map {
                        SpokenWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration,
                                   confidence: Double($0.confidence))
                    })
                } else if let error {
                    done = true
                    // "No speech detected" just means a quiet stretch.
                    let ns = error as NSError
                    if ns.domain == "kAFAssistantErrorDomain", [1110, 203].contains(ns.code) { c.resume(returning: []) }
                    else { c.resume(throwing: error) }
                }
            }
        }
    }
}

// MARK: - iOS 26 speech model

@available(iOS 26, *)
enum ModernListener {
    /// The newer model's versions of these languages, or nil unless it has all of them.
    static func locales(for locales: [Locale]) async -> [Locale]? {
        guard SpeechTranscriber.isAvailable else { return nil }
        var out: [Locale] = []
        for l in locales {
            guard let m = await SpeechTranscriber.supportedLocale(equivalentTo: l) else { return nil }
            out.append(m)
        }
        return out
    }

    /// One transcript per language. All languages listen to the same pass over the sound.
    static func transcribe(_ url: URL, locales: [Locale], total: Double, progress: @escaping Listener.Progress) async throws -> [[SpokenWord]] {
        let transcribers = locales.map {
            SpeechTranscriber(locale: $0, transcriptionOptions: [], reportingOptions: [],
                              attributeOptions: [.audioTimeRange, .transcriptionConfidence])
        }
        // Each language's model is downloaded once, then works offline.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: transcribers) {
            await progress(0, "Downloading the speech model…")
            do { try await request.downloadAndInstall() } catch { throw ListenError.modelDownload }
        }
        try Task.checkCancellation()
        await progress(0, "Listening…")

        let analyzer = SpeechAnalyzer(modules: transcribers)
        let file = try AVAudioFile(forReading: url)
        let collectors = transcribers.enumerated().map { i, transcriber in
            Task { () throws -> [SpokenWord] in
                var words: [SpokenWord] = []
                for try await result in transcriber.results {
                    words += Self.words(in: result.text)
                    let done = result.range.end.seconds
                    // The first language reports progress for all of them.
                    if i == 0, done.isFinite, total > 0 { await progress(min(done / total, 1), "Listening…") }
                }
                return words
            }
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collectors.forEach { $0.cancel() }
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await withTaskCancellationHandler {
            var all: [[SpokenWord]] = []
            for c in collectors { all.append(try await c.value) }
            return all
        } onCancel: {
            collectors.forEach { $0.cancel() }
        }
    }

    /// Words with their times from a result's text. A piece without its own time (punctuation)
    /// joins the word before it; a timed piece holding several words shares its time between them.
    static func words(in text: AttributedString) -> [SpokenWord] {
        var out: [SpokenWord] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let parts = piece.split(whereSeparator: \.isWhitespace).map(String.init)
            guard !parts.isEmpty else { continue }
            guard let r = run.audioTimeRange, r.start.seconds.isFinite, r.end.seconds.isFinite else {
                if !out.isEmpty {
                    let last = out.removeLast()
                    let glue = piece.first?.isWhitespace == true ? " " : ""
                    out.append(SpokenWord(text: last.text + glue + parts.joined(separator: " "), start: last.start, end: last.end,
                                          confidence: last.confidence))
                }
                continue
            }
            let start = r.start.seconds, end = max(r.end.seconds, start)
            let step = (end - start) / Double(parts.count)
            let confidence = run.transcriptionConfidence ?? 1
            for (i, p) in parts.enumerated() {
                out.append(SpokenWord(text: p, start: start + step * Double(i), end: start + step * Double(i + 1),
                                      confidence: confidence))
            }
        }
        return out
    }
}
