import AVFoundation
import EncoreCore
import SwiftUI

/// Recording a new take, or editing one. The sound goes to disk in pieces as it's recorded, and the
/// session is written down before each piece starts, so a crash or a flat battery loses nothing.
@MainActor
final class Studio: ObservableObject, Identifiable {
    struct Piece: Codable { var file: String; var at: Double }
    struct Session: Codable {
        var list = EditList()
        /// The recording being edited; nil for a new one.
        var editing: UUID?
        /// The song a new take is for.
        var song: UUID?
        var title: String
        var date = Date()
        /// Path of the edited recording's own file, or nil when it was mixed down into the session.
        var basePath: String?
        /// Being recorded right now (or when the app stopped unexpectedly).
        var pending: Piece?
        var pieces: [String] = []
        /// Something was recorded or edited, so there's something to lose.
        var touched = false
        var enhance = false
        var reverb = 0.0
    }

    @Published var session: Session
    @Published private(set) var recording = false
    @Published private(set) var playing = false
    @Published private(set) var busy: String?
    @Published private(set) var peaks: [Float] = []
    @Published private(set) var live: [Float] = []
    @Published var playhead = 0.0
    /// The part picked out for trimming.
    @Published var selection: ClosedRange<Double>?
    @Published var problem: String?
    @Published private(set) var undoList: [EditList] = []
    @Published private(set) var redoList: [EditList] = []

    let id = UUID()
    private let library: Library
    private var sourcePeaks: [String: [Float]] = [:]
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var preview: AVPlayer?
    private var observer: Any?
    private var enhanced: (key: String, url: URL)?
    private var work: Task<Void, Never>?
    private var tokens: [NSObjectProtocol] = []
    private var starting = false

    static let folder = Files.support.appendingPathComponent("Take", isDirectory: true)
    private static let file = folder.appendingPathComponent("take.json")
    static let base = "base"

    static var leftover: Session? {
        guard let s = (try? Data(contentsOf: file)).flatMap({ try? JSONDecoder().decode(Session.self, from: $0) }) else { return nil }
        return s.pending != nil || s.touched ? s : nil
    }
    static func discardLeftover() { try? FileManager.default.removeItem(at: folder) }

    init(library: Library, session: Session, recovered: Bool = false) {
        self.library = library
        self.session = session
        if !recovered { Self.discardLeftover() }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let began = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            // A phone call: finish the piece. Resume adds another.
            MainActor.assumeIsolated { if began { self?.stopRecording(); self?.stopPlaying() } }
        })
        tokens.append(nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording(); self?.stopPlaying() }
        })
        open(recovered: recovered)
    }

    deinit { for t in tokens { NotificationCenter.default.removeObserver(t) } }

    var isNew: Bool { session.editing == nil }
    var duration: Double { recording ? max(session.list.duration, playhead) : session.list.duration }
    var atEnd: Bool { playhead >= session.list.duration - 0.05 }
    var changed: Bool { session.touched || recording }

    private func url(_ name: String) -> URL {
        if name == Self.base { return session.basePath.map(Files.url) ?? Self.folder.appendingPathComponent("base.m4a") }
        return Self.folder.appendingPathComponent(name)
    }
    private var files: [String: URL] { Dictionary(uniqueKeysWithValues: Set(session.list.segments.map(\.source)).map { ($0, url($0)) }) }

    private func remember() {
        do { try JSONEncoder().encode(session).write(to: Self.file, options: .atomic) }
        catch { problem = "The recording session couldn't be saved: \(error.localizedDescription)" }
    }

    private func open(recovered: Bool) {
        busy = "Opening…"
        work = Task {
            defer { busy = nil }
            if let p = session.pending {
                // The app stopped while this piece was being recorded: put it where it belonged.
                session.pending = nil
                if let d = await Self.length(url(p.file)), d > 0.05 {
                    session.list.record(Segment(source: p.file, start: 0, end: d), at: p.at)
                    session.pieces.append(p.file)
                    session.touched = true
                }
            }
            if let id = session.editing, !recovered, let r = library.recording(id) {
                let u = Files.url(r.path)
                let tracks = (try? await AVURLAsset(url: u).loadTracks(withMediaType: .audio).count) ?? 0
                do {
                    if tracks > 1 {
                        session.basePath = nil
                        try await AudioWork.flatten(u, to: url(Self.base))
                    } else { session.basePath = r.path }
                    guard let d = await Self.length(url(Self.base)) else { throw AudioFailure.unreadable }
                    session.list = EditList([Segment(source: Self.base, start: 0, end: d)])
                } catch { problem = error.localizedDescription }
            }
            for name in Set(session.list.segments.map(\.source)) {
                do { let u = url(name); sourcePeaks[name] = try await Task.detached { try await AudioWork.peaks(u) }.value }
                catch { problem = "Part of this recording couldn't be read." }
            }
            playhead = recovered ? session.list.duration : 0
            refresh()
            remember()
            busy = nil
            // The red button starts right away, like Voice Memos. A take of a known song waits, so you can get ready.
            if isNew, session.song == nil, !recovered { startRecording() }
        }
    }

    private static func length(_ u: URL) async -> Double? {
        guard let d = try? await AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]).load(.duration).seconds, d.isFinite, d > 0 else { return nil }
        return d
    }

    private func refresh() { peaks = session.list.peaks(sourcePeaks, rate: AudioWork.peakRate) }

    /// What the waveform shows, with the piece being recorded in its place.
    var shownPeaks: [Float] {
        guard recording, let p = session.pending else { return peaks }
        let at = min(Int((p.at * AudioWork.peakRate).rounded()), peaks.count)
        return Array(peaks[..<at]) + live + peaks.dropFirst(at + live.count)
    }

    // MARK: Recording

    func toggleRecording() { recording ? stopRecording() : startRecording() }

    func startRecording() {
        guard !recording, !starting, busy == nil else { return }
        starting = true
        stopPlaying(); selection = nil
        Task {
            defer { starting = false }
            guard await AVAudioApplication.requestRecordPermission() else {
                problem = "Encore isn't allowed to use the microphone. Turn it on in Settings → Encore."; return
            }
            let free = (try? Self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
            guard free > 150_000_000 else { problem = "There isn't enough free space on this iPhone to record."; return }
            do {
                let s = AVAudioSession.sharedInstance()
                try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
                try s.setActive(true)
                let channels = UserDefaults.standard.bool(forKey: Pref.stereo) && Self.useStereo(s) ? 2 : 1
                let name = "piece-\(UUID().uuidString.prefix(8)).caf"
                // Uncompressed in a CAF: still readable if the app is stopped half-way.
                let r = try AVAudioRecorder(url: Self.folder.appendingPathComponent(name), settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                ])
                r.isMeteringEnabled = true
                let at = atEnd ? session.list.duration : playhead
                session.pending = Piece(file: name, at: at)
                remember()
                guard r.record() else { session.pending = nil; remember(); throw AudioFailure.write("the microphone didn't start") }
                recorder = r; live = []; recording = true; playhead = at
                let t = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.meter() } }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            } catch { problem = "Recording couldn't start: \(error.localizedDescription)" }
        }
    }

    private func meter() {
        guard let r = recorder, let p = session.pending else { return }
        guard r.isRecording else { stopRecording(); return }
        r.updateMeters()
        let level = min(pow(10, r.peakPower(forChannel: 0) / 20), 1)
        let t = r.currentTime, n = Int(t * AudioWork.peakRate)
        if n > live.count { live += Array(repeating: level, count: n - live.count) }
        playhead = p.at + t
    }

    func stopRecording() {
        guard recording, let r = recorder, let p = session.pending else { return }
        timer?.invalidate(); timer = nil
        r.stop()
        recorder = nil; recording = false
        let heard = live
        live = []
        let u = url(p.file)
        // Exact, and there straight away: the file has just been closed.
        let d = (try? AVAudioFile(forReading: u)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
        session.pending = nil
        guard d > 0.05 else { remember(); if heard.count > 5 { problem = "The last piece couldn't be saved." }; return }
        push()
        sourcePeaks[p.file] = heard
        session.list.record(Segment(source: p.file, start: 0, end: d), at: p.at)
        session.pieces.append(p.file)
        playhead = min(p.at + d, session.list.duration)
        refresh(); remember()
    }

    /// Both built-in microphones, when nothing else is plugged in. False if this iPhone can't.
    private static func useStereo(_ s: AVAudioSession) -> Bool {
        guard s.currentRoute.inputs.first?.portType == .builtInMic, let mic = s.currentRoute.inputs.first,
              let source = mic.dataSources?.first(where: { $0.supportedPolarPatterns?.contains(.stereo) == true && $0.orientation == .front })
                ?? mic.dataSources?.first(where: { $0.supportedPolarPatterns?.contains(.stereo) == true }) else { return false }
        do {
            try source.setPreferredPolarPattern(.stereo)
            try mic.setPreferredDataSource(source)
            try s.setPreferredInputOrientation(.portrait)
            return s.maximumInputNumberOfChannels >= 2
        } catch { return false }
    }

    // MARK: Listening

    func togglePlaying() { playing ? stopPlaying() : startPlaying() }

    private func startPlaying() {
        guard !recording, busy == nil, session.list.duration > 0 else { return }
        let from = atEnd ? 0 : playhead
        work = Task {
            do {
                let item: AVPlayerItem
                if session.enhance {
                    let key = "\(session.reverb)\(session.list)"
                    if enhanced?.key != key {
                        busy = "Enhancing…"
                        defer { busy = nil }
                        let u = Self.folder.appendingPathComponent("preview.m4a")
                        try await Self.render(session.list, files: files, to: u, title: nil, enhance: true, reverb: session.reverb, lossless: false)
                        enhanced = (key, u)
                    }
                    item = AVPlayerItem(url: enhanced!.url)
                } else { item = AVPlayerItem(asset: try await AudioWork.composition(session.list, files: files).0) }
                try Task.checkCancellation()
                try AVAudioSession.sharedInstance().setCategory(.playback)
                try AVAudioSession.sharedInstance().setActive(true)
                let p = AVPlayer(playerItem: item)
                preview = p
                await p.seek(to: CMTime(seconds: from, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                observer = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                    MainActor.assumeIsolated {
                        guard let self, self.playing else { return }
                        self.playhead = min(t.seconds, self.session.list.duration)
                        if t.seconds >= self.session.list.duration - 0.03 { self.stopPlaying() }
                    }
                }
                playhead = from; playing = true
                p.play()
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    func stopPlaying() {
        if let o = observer { preview?.removeTimeObserver(o); observer = nil }
        preview?.pause(); preview = nil; playing = false
    }

    func move(to t: Double) {
        guard !recording else { return }
        stopPlaying()
        playhead = min(max(t, 0), session.list.duration)
    }

    // MARK: Editing

    private func push() { session.touched = true; undoList.append(session.list); redoList = [] }

    private func apply(_ change: (inout EditList) -> Void) {
        stopPlaying(); push(); change(&session.list); settle()
    }
    private func settle() {
        selection = nil
        playhead = min(playhead, session.list.duration)
        refresh(); remember()
    }

    func beginSelection() {
        stopPlaying()
        selection = 0...session.list.duration
    }
    func trim() { if let s = selection { apply { $0.trim(s.lowerBound, s.upperBound) }; move(to: 0) } }
    func deleteSelection() { if let s = selection { apply { $0.delete(s.lowerBound, s.upperBound) }; move(to: s.lowerBound) } }
    func undo() { if let l = undoList.popLast() { stopPlaying(); redoList.append(session.list); session.list = l; settle() } }
    func redo() { if let l = redoList.popLast() { stopPlaying(); undoList.append(session.list); session.list = l; settle() } }
    func setEnhance(_ on: Bool) { stopPlaying(); session.enhance = on; session.touched = true; remember() }

    // MARK: Finishing

    private nonisolated static func render(_ l: EditList, files: [String: URL], to u: URL, title: String?, enhance: Bool, reverb: Double, lossless: Bool) async throws {
        try await Task.detached { try await AudioWork.render(l, files: files, to: u, title: title, enhance: enhance, reverb: reverb, lossless: lossless) }.value
    }

    /// True when it's safely in the library.
    func save(asNew: Bool) async -> Bool {
        stopRecording(); stopPlaying()
        guard busy == nil, session.list.duration > 0.1 else { problem = "There's nothing to save."; return false }
        busy = "Saving…"
        defer { busy = nil }
        remember()
        let title = session.title.trimmingCharacters(in: .whitespaces)
        let out = Self.folder.appendingPathComponent("finished.m4a")
        do {
            try await Self.render(session.list, files: files, to: out, title: title.isEmpty ? nil : title, enhance: session.enhance, reverb: session.reverb,
                                  lossless: UserDefaults.standard.bool(forKey: Pref.lossless))
            // Read it back before anything is replaced.
            guard let d = await Self.length(out), abs(d - session.list.duration) < 0.5 else { throw AudioFailure.write("the finished file is incomplete") }
            if let id = session.editing, !asNew { try library.replaceAudio(id, with: out, duration: d) }
            else { try library.addRecorded(out, title: title, date: isNew ? session.date : Date(), duration: d, song: session.song ?? library.recording(session.editing)?.songID) }
            Self.discardLeftover()
            return true
        } catch { problem = error.localizedDescription; return false }
    }

    func discard() { stopRecording(); stopPlaying(); work?.cancel(); Self.discardLeftover() }
}
