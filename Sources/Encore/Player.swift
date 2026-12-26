import AVFoundation
import Combine
import EncoreCore
import MediaPlayer
import SwiftUI

/// The playing position, apart from Player so only the views that show it redraw.
@MainActor
final class PlayClock: ObservableObject { @Published var time = 0.0 }

@MainActor
final class Player: ObservableObject {
    @Published private(set) var queue = PlayQueue()
    @Published private(set) var playing = false
    @Published var speed: Float = 1 { didSet { if playing { av.rate = speed }; av.defaultRate = speed; showNowPlaying() } }
    @Published private(set) var sleepAt: Date?
    @Published var skipSilence = UserDefaults.standard.bool(forKey: Pref.skipSilence) {
        didSet { UserDefaults.standard.set(skipSilence, forKey: Pref.skipSilence); findSilence() }
    }
    /// The recorder, while it's open. It has the sound to itself.
    @Published private(set) var studio: Studio?
    private var quiet: [ClosedRange<Double>] = []
    private var quietTask: Task<Void, Never>?
    private var watch: AnyCancellable?
    let clock = PlayClock()
    /// The full-screen player, and which side of it shows.
    enum Page { case art, lyrics, queue }
    @Published var showing = false
    @Published var page = Page.lyrics

    private let library: Library
    private let av = AVPlayer()
    private var loaded: UUID?
    private var seeking = 0
    private var counted = false
    private var resumeAfterInterruption = false
    private var sleepTask: Task<Void, Never>?

    init(library: Library) {
        self.library = library
        if let d = UserDefaults.standard.data(forKey: "queue"), let q = try? JSONDecoder().decode(PlayQueue.self, from: d),
           library.recording(q.current) != nil {
            queue = q
            load(at: UserDefaults.standard.double(forKey: "position"))
        }
        av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            let item = n.object as? AVPlayerItem
            MainActor.assumeIsolated { if let self, item === self.av.currentItem { self.finished() } }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                guard let self else { return }
                if type == .began { self.resumeAfterInterruption = self.playing; self.pause() }
                else if type == .ended, self.resumeAfterInterruption, options.contains(.shouldResume) { self.play() }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let gone = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            // Headphones unplugged: stop, rather than play out loud.
            MainActor.assumeIsolated { if gone { self?.pause() } }
        }
        remote()
        watch = library.reverted.sink { [weak self] id in self?.fileChanged(id) }
        if loaded != nil { findSilence() }
    }

    // MARK: Recorder

    func record(for song: UUID? = nil) { openStudio(Studio.Session(song: song, title: library.newName())) }
    func editSound(_ r: Recording) { openStudio(Studio.Session(editing: r.id, title: library.title(r))) }
    func continueLeftover() { if let s = Studio.leftover { openStudio(s) } }

    private func openStudio(_ s: Studio.Session) {
        guard studio == nil else { return }
        pause()
        let old = Studio.leftover
        let was = showing
        showing = false
        Task {
            // The full-screen player has to be gone before the recorder can come up.
            if was { try? await Task.sleep(for: .milliseconds(600)) }
            guard studio == nil else { return }
            // An unsaved recording is never thrown away for a new one.
            let new = Studio(library: library, session: old ?? s, recovered: old != nil)
            if old != nil { new.problem = "You have an unsaved recording from earlier. Save it or delete it first." }
            studio = new
        }
    }

    func closeStudio() {
        let edited = studio?.session.editing
        studio = nil
        if let edited { fileChanged(edited) }
    }

    /// The recording's sound was edited: load the new file.
    private func fileChanged(_ id: UUID) {
        guard loaded == id else { return }
        let t = clock.time, was = playing
        pause(); load(at: min(t, max((current?.duration ?? 0) - 1, 0)))
        if was { play() }
    }

    private func findSilence() {
        quietTask?.cancel(); quiet = []
        guard skipSilence, let r = current else { return }
        let u = Files.url(r.path)
        quietTask = Task {
            let q = await Task.detached { (try? await AudioWork.peaks(u)).map { Silence.find($0, rate: AudioWork.peakRate) } ?? [] }.value
            if !Task.isCancelled { quiet = q }
        }
    }

    var current: Recording? { library.recording(queue.current) }

    // MARK: Starting

    func play(_ list: [Recording], from: Recording? = nil, shuffle: Bool? = nil) {
        guard !list.isEmpty else { return }
        queue.play(list.map(\.id), startingAt: from?.id, shuffle: shuffle ?? false)
        load(); play()
    }

    /// A tapped recording: plays it with its lyrics on screen. One that's already on isn't started over.
    func open(_ r: Recording, in list: [Recording]) {
        if current?.id == r.id { if !playing { play() } } else { play(list, from: r, shuffle: queue.shuffled) }
        show()
    }

    /// Opens the full-screen player on the lyrics, or on the cover when there are none to show.
    func show() {
        guard let r = current else { return }
        page = r.words.isEmpty && library.song(r.songID)?.lyrics == nil ? .art : .lyrics
        showing = true
    }

    private func load(at time: Double = 0) {
        // Skip over anything whose file has gone.
        var tries = queue.items.count
        while tries > 0, !(current.map { FileManager.default.fileExists(atPath: Files.url($0.path).path) } ?? false) {
            tries -= 1
            guard queue.next(auto: false) else { tries = 0; break }
        }
        guard tries > 0, let r = current else { av.replaceCurrentItem(with: nil); loaded = nil; playing = false; clock.time = 0; showNowPlaying(); return }
        let item = AVPlayerItem(url: Files.url(r.path))
        item.audioTimePitchAlgorithm = .timeDomain
        av.replaceCurrentItem(with: item)
        loaded = r.id; counted = false
        clock.time = time
        if time > 0 { seek(time) }
        findSilence()
        showNowPlaying()
    }

    func play() {
        guard loaded != nil, studio == nil else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { library.problem = "Sound couldn't start: \(error.localizedDescription)"; return }
        if let d = current?.duration, clock.time >= d - 0.15 { seek(0) }
        av.defaultRate = speed
        av.play()
        playing = true
        showNowPlaying()
    }

    func pause() { av.pause(); playing = false; showNowPlaying(); saveState() }
    func toggle() { playing ? pause() : play() }

    func next() { if queue.next(auto: false) { change() } else { pause(); seek(0) } }
    func previous() {
        // Like Apple Music: the first tap goes back to the start.
        if clock.time > 3 || !queue.previous() { seek(0) } else { change() }
    }
    private func change() { let was = playing; load(); if was { play() } }

    private func finished() {
        if queue.repeatMode == .one { library.played(loaded ?? UUID()); counted = true; seek(0); av.play(); return }
        if queue.next(auto: true) { load(); play() } else { playing = false; seek(0); showNowPlaying() }
    }

    private func tick(_ t: Double) {
        guard seeking == 0, t.isFinite else { return }
        clock.time = t
        // Leave a breath at each end, so it doesn't sound cut.
        if playing, let q = quiet.first(where: { t > $0.lowerBound + 0.3 && t < $0.upperBound - 0.6 }) { seek(q.upperBound - 0.3) }
        if playing, !counted, let r = current, t > min(20, r.duration / 2) { counted = true; library.played(r.id) }
    }

    func seek(_ t: Double) {
        let to = max(0, min(t, current?.duration ?? t))
        clock.time = to
        seeking += 1
        av.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.seeking -= 1; self?.showNowPlaying() } }
        }
    }

    // MARK: Queue

    func toggleShuffle() { queue.setShuffle(!queue.shuffled) }
    func cycleRepeat() {
        queue.repeatMode = queue.repeatMode == .off ? .all : queue.repeatMode == .all ? .one : .off
    }
    func playNext(_ id: UUID) { let empty = queue.items.isEmpty; queue.playNext(id); if empty { load(); play() } }
    func playLast(_ id: UUID) { let empty = queue.items.isEmpty; queue.playLast(id); if empty { load(); play() } }
    func jump(_ offset: Int) { queue.jump(toUpNext: offset); load(); play() }
    func removeUpNext(_ o: IndexSet) { queue.removeUpNext(at: o) }
    func moveUpNext(_ f: IndexSet, _ t: Int) { queue.moveUpNext(from: f, to: t) }

    /// Before a recording is deleted.
    func forget(_ id: UUID) {
        if queue.remove(id) { let was = playing; av.pause(); playing = false; load(); if was { play() } }
    }

    func saveState() {
        if let d = try? JSONEncoder().encode(queue) { UserDefaults.standard.set(d, forKey: "queue") }
        UserDefaults.standard.set(clock.time, forKey: "position")
    }

    // MARK: Sleep timer

    func sleep(minutes: Int?) {
        sleepTask?.cancel()
        sleepAt = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        guard let minutes else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled { self?.pause(); self?.sleepAt = nil }
        }
    }

    // MARK: Lock screen and Control Center

    private func remote() {
        let c = MPRemoteCommandCenter.shared()
        func on(_ cmd: MPRemoteCommand, _ act: @escaping @MainActor (Player) -> Void) {
            cmd.addTarget { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self { act(self) } } }
                return .success
            }
        }
        on(c.playCommand) { $0.play() }
        on(c.pauseCommand) { $0.pause() }
        on(c.togglePlayPauseCommand) { $0.toggle() }
        on(c.nextTrackCommand) { $0.next() }
        on(c.previousTrackCommand) { $0.previous() }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let t = (e as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.seek(t) } }
            return .success
        }
    }

    private func showNowPlaying() {
        guard let r = current else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: library.title(r),
            MPMediaItemPropertyArtist: r.date.formatted(date: .long, time: .omitted),
            MPMediaItemPropertyPlaybackDuration: r.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.time,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? Double(speed) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let s = library.song(r.songID) { info[MPMediaItemPropertyAlbumTitle] = s.artist }
        if let image = Artwork.image(for: r) {
            // Called on a background queue by the system.
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
