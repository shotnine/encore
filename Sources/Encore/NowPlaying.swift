import AVKit
import EncoreCore
import MediaPlayer
import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @Environment(\.dismiss) private var dismiss
    /// On the lyrics screen the controls fade away while it plays, leaving only the words.
    @State private var controlsShown = true
    @State private var wake = 0
    private var page: Player.Page { player.page }
    private var hidden: Bool { page == .lyrics && player.playing && !controlsShown }

    var body: some View {
        ZStack {
            if let r = player.current {
                LinearGradient(colors: Artwork.colors(Artwork.seed(r)), startPoint: .top, endPoint: .bottom)
                    .overlay(.black.opacity(0.35)).ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.8), value: r.id)
                VStack(spacing: 18) {
                    if page == .art {
                        Spacer(minLength: 0)
                        ArtworkView(seed: Artwork.seed(r), song: r.songID != nil, corner: 14)
                            .shadow(color: .black.opacity(0.4), radius: 24, y: 14)
                            .scaleEffect(player.playing ? 1 : 0.82)
                            .animation(.spring(duration: 0.45, bounce: 0.3), value: player.playing)
                            .onTapGesture { turn(.lyrics) }
                            .accessibilityHidden(false).accessibilityLabel("Show Lyrics").accessibilityAddTraits(.isButton)
                        Spacer(minLength: 0)
                        titleRow(r)
                    } else {
                        HStack(spacing: 12) {
                            ArtworkView(seed: Artwork.seed(r), song: r.songID != nil, corner: 6).frame(width: 54, height: 54)
                                .onTapGesture { turn(.art) }
                                .accessibilityHidden(false).accessibilityLabel("Show Cover").accessibilityAddTraits(.isButton)
                            titleRow(r, small: true)
                        }
                        .padding(.top, 12)
                        if page == .lyrics {
                            LyricsView(recording: r, clock: player.clock)
                                .simultaneousGesture(TapGesture().onEnded { showControls() })
                                // Scrolling back brings the controls up, reading on puts them away.
                                .simultaneousGesture(DragGesture(minimumDistance: 25).onChanged { v in
                                    if v.translation.height > 0 { showControls() } else if player.playing, controlsShown, canHide { withAnimation(.easeInOut(duration: 0.35)) { controlsShown = false } }
                                })
                        } else { QueueView() }
                    }
                    if !hidden {
                        VStack(spacing: 18) {
                            Scrubber(clock: player.clock, duration: r.duration)
                            controls
                            VolumeBar().frame(height: 26)
                            bottomBar
                        }
                        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in if page == .lyrics { wake += 1 } })
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 10)
            }
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .animation(.easeInOut(duration: 0.35), value: player.playing)
        // Restarts whenever the controls are used, so they don't leave from under a finger.
        .task(id: "\(page)\(player.playing)\(controlsShown)\(wake)") {
            guard page == .lyrics, player.playing, controlsShown, canHide else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.5)) { controlsShown = false } }
        }
        .onChange(of: player.current == nil) { _, none in if none { dismiss() } }
    }

    private var canHide: Bool { !UIAccessibility.isVoiceOverRunning && player.current?.words.isEmpty == false }

    private func showControls() {
        wake += 1
        if !controlsShown { withAnimation(.easeInOut(duration: 0.35)) { controlsShown = true } }
    }

    private func turn(_ p: Player.Page) {
        controlsShown = true
        withAnimation(.snappy) { player.page = p }
    }

    private func titleRow(_ r: Recording, small: Bool = false) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(library.title(r)).font(small ? .headline : .title2.bold()).lineLimit(1)
                Text(library.subtitle(r)).font(small ? .subheadline : .body).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            Spacer()
            Button { library.toggleFavorite(r.id) } label: { Image(systemName: r.favorite ? "star.fill" : "star").frame(width: 40, height: 40) }
                .accessibilityLabel(r.favorite ? "Undo Favorite" : "Favorite")
            Menu {
                Picker("Speed", selection: $player.speed) {
                    ForEach([0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5] as [Float], id: \.self) { Text("\($0.formatted())×").tag($0) }
                }
                .pickerStyle(.menu)
                Menu {
                    ForEach([10, 20, 30, 45, 60], id: \.self) { m in Button("\(m) minutes") { player.sleep(minutes: m) } }
                    if player.sleepAt != nil { Button("Turn Off") { player.sleep(minutes: nil) } }
                } label: { Label(player.sleepAt.map { "Sleep at \($0.formatted(date: .omitted, time: .shortened))" } ?? "Sleep Timer", systemImage: "moon.zzz") }
                Toggle(isOn: $player.skipSilence) { Label("Skip Silence", systemImage: "forward.frame") }
                Button { player.editSound(r) } label: { Label("Edit Recording…", systemImage: "waveform") }
                Button { player.record(for: r.songID) } label: { Label("Record Another Take", systemImage: "record.circle") }
                ShareLink(item: Files.url(r.path)) { Label("Share…", systemImage: "square.and.arrow.up") }
            } label: { Image(systemName: "ellipsis").frame(width: 40, height: 40) }
                .accessibilityLabel("More")
        }
        .font(.title3)
    }

    private var controls: some View {
        HStack {
            mode("shuffle", on: player.queue.shuffled, label: "Shuffle") { player.toggleShuffle() }
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.system(size: 30)).frame(width: 60, height: 60) }.accessibilityLabel("Previous")
            Button { player.toggle() } label: { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 44)).frame(width: 76, height: 70) }
                .accessibilityLabel(player.playing ? "Pause" : "Play")
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 30)).frame(width: 60, height: 60) }.accessibilityLabel("Next")
            Spacer()
            mode(player.queue.repeatMode == .one ? "repeat.1" : "repeat", on: player.queue.repeatMode != .off,
                 label: player.queue.repeatMode == .one ? "Repeat one" : player.queue.repeatMode == .all ? "Repeat all" : "Repeat off") { player.cycleRepeat() }
        }
        .buttonStyle(.plain)
    }

    private func mode(_ icon: String, on: Bool, label: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.headline).frame(width: 40, height: 40)
                .background(on ? Color.white.opacity(0.25) : .clear, in: Circle()).opacity(on ? 1 : 0.7)
        }
        .accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var bottomBar: some View {
        HStack {
            tab("quote.bubble", .lyrics, "Lyrics")
            Spacer()
            RoutePicker().frame(width: 44, height: 44)
            Spacer()
            tab("list.bullet", .queue, "Playing Next")
        }
        .padding(.horizontal, 30)
    }

    private func tab(_ icon: String, _ p: Player.Page, _ label: String) -> some View {
        Button { turn(page == p ? .art : p) } label: {
            Image(systemName: icon).font(.title3).frame(width: 44, height: 44)
                .background(page == p ? Color.white.opacity(0.25) : .clear, in: Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(page == p ? .isSelected : [])
    }
}

private struct Scrubber: View {
    @EnvironmentObject var player: Player
    @ObservedObject var clock: PlayClock
    let duration: Double
    @State private var dragging: Double?

    var body: some View {
        let t = dragging ?? clock.time
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Rectangle().fill(.white.opacity(dragging == nil ? 0.8 : 1)).frame(width: g.size.width * min(max(t / max(duration, 0.1), 0), 1))
                }
                .clipShape(Capsule())
                .frame(height: dragging == nil ? 7 : 12).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in dragging = min(max(v.location.x / g.size.width, 0), 1) * duration }
                    .onEnded { v in player.seek(min(max(v.location.x / g.size.width, 0), 1) * duration); dragging = nil })
            }
            .frame(height: 24)
            .animation(.snappy, value: dragging == nil)
            HStack { Text(clockText(t)); Spacer(); Text("-" + clockText(duration - t)) }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position").accessibilityValue("\(clockText(t)) of \(clockText(duration))")
        .accessibilityAdjustableAction { player.seek(clock.time + ($0 == .increment ? 10 : -10)) }
    }
}

struct LyricsView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    let recording: Recording
    @ObservedObject var clock: PlayClock
    @State private var lines: [LyricLine] = []
    /// While the user is reading elsewhere, the lyrics don't scroll away under them.
    @State private var holdUntil = Date.distantPast

    var body: some View {
        let song = library.song(recording.songID)
        let now = lines.lastIndex { $0.start <= clock.time + 0.15 }
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 26) {
                    if lines.isEmpty {
                        if let l = song?.lyrics {
                            Text("These couldn't be timed to this take.").font(.footnote).opacity(0.6)
                            Text(l).font(.title3.weight(.semibold)).lineSpacing(8)
                        } else {
                            Text(recording.state == .waiting ? "Encore hasn't listened to this one yet." : "No words were recognised in this recording.")
                                .font(.title3).opacity(0.7)
                        }
                    }
                    ForEach(lines.indices, id: \.self) { i in
                        Button { player.seek(lines[i].start); holdUntil = .distantPast } label: {
                            Text(lines[i].text).font(.system(size: 32, weight: .bold)).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .scaleEffect(i == now ? 1 : 0.96, anchor: .leading)
                                .opacity(i == now ? 1 : 0.38)
                                .blur(radius: i == now || Date() < holdUntil ? 0 : 0.8)
                                .animation(.easeOut(duration: 0.25), value: now)
                        }
                        .buttonStyle(.plain).id(i)
                    }
                    if !lines.isEmpty, recording.lines.isEmpty {
                        Text(song?.lyrics == nil ? "As heard by speech recognition." : "As heard: the song's lyrics couldn't be timed to this take.").font(.footnote).opacity(0.6)
                    }
                }
                .padding(.top, 40).padding(.bottom, 260)
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                         .init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .simultaneousGesture(DragGesture().onChanged { _ in holdUntil = Date().addingTimeInterval(4) })
            .onChange(of: now) { _, n in
                if let n, Date() >= holdUntil { withAnimation(.easeInOut(duration: 0.45)) { proxy.scrollTo(n, anchor: UnitPoint(x: 0, y: 0.3)) } }
            }
            .task(id: "\(recording.id)\(recording.lines.count)\(recording.words.count)") {
                lines = library.lines(recording)
                try? await Task.sleep(for: .milliseconds(80))
                if let n = lines.lastIndex(where: { $0.start <= clock.time }) { proxy.scrollTo(n, anchor: UnitPoint(x: 0, y: 0.3)) }
            }
        }
    }
}

private struct QueueView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    var body: some View {
        List {
            Section {
                ForEach(Array(player.queue.upNext.enumerated()), id: \.element) { i, id in
                    if let r = library.recording(id) {
                        Button { player.jump(i) } label: {
                            HStack(spacing: 10) {
                                ArtworkView(seed: Artwork.seed(r), song: r.songID != nil, corner: 5).frame(width: 40, height: 40)
                                VStack(alignment: .leading) {
                                    Text(library.title(r)).lineLimit(1)
                                    Text(library.subtitle(r)).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onMove(perform: player.moveUpNext)
                .onDelete(perform: player.removeUpNext)
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            } header: { Text(player.queue.upNext.isEmpty ? "Nothing up next" : "Playing Next").font(.headline).foregroundStyle(.white) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView(); v.tintColor = .white; v.activeTintColor = .systemPink; return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}

private struct VolumeBar: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView { let v = MPVolumeView(); v.tintColor = .white; return v }
    func updateUIView(_ v: MPVolumeView, context: Context) {}
}
