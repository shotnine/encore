import EncoreCore
import SwiftUI

struct StudioView: View {
    @EnvironmentObject var library: Library
    @EnvironmentObject var player: Player
    @ObservedObject var studio: Studio
    @State private var discarding = false
    @State private var saving = false
    @State private var showLyrics = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                TextField("Name", text: $studio.session.title)
                    .font(.title2.bold()).multilineTextAlignment(.center).submitLabel(.done).padding(.horizontal)
                    .disabled(!studio.isNew)
                let song = library.song(studio.session.song ?? library.recording(studio.session.editing)?.songID)
                if let lyrics = song?.lyrics, showLyrics {
                    ScrollView { Text(lyrics).font(.title3.weight(.medium)).lineSpacing(7).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24) }
                    BigWave(studio: studio).frame(height: 110)
                } else {
                    BigWave(studio: studio).frame(maxHeight: 280)
                    Spacer(minLength: 0)
                }
                Text(timeText(studio.playhead)).font(.system(size: 40, weight: .semibold, design: .rounded).monospacedDigit())
                    .accessibilityLabel("Position \(clockText(studio.playhead))")
                Overview(studio: studio).frame(height: 54).padding(.horizontal, 24)
                if studio.selection != nil { trimBar } else { transport }
                Divider()
                bottom(hasLyrics: song?.lyrics != nil)
            }
            .padding(.vertical, 12)
            .overlay {
                if let b = studio.busy {
                    ProgressView(b).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .navigationTitle(studio.isNew ? "Record" : "Edit Recording").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if studio.changed { studio.stopRecording(); discarding = true } else { studio.discard(); player.closeStudio() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(studio.isNew ? "Done" : "Save") {
                        if studio.isNew { save(asNew: true) } else if studio.changed { studio.stopRecording(); saving = true } else { studio.discard(); player.closeStudio() }
                    }
                    .disabled(studio.busy != nil || (!studio.recording && studio.duration < 0.1))
                }
            }
            .confirmationDialog(studio.isNew ? "Delete this recording?" : "Discard your changes?", isPresented: $discarding, titleVisibility: .visible) {
                Button(studio.isNew ? "Delete Recording" : "Discard Changes", role: .destructive) { studio.discard(); player.closeStudio() }
            }
            .confirmationDialog("Save changes", isPresented: $saving, titleVisibility: .hidden) {
                Button("Save") { save(asNew: false) }
                Button("Save as New Recording") { save(asNew: true) }
            }
            .alert("Encore", isPresented: Binding(get: { studio.problem != nil }, set: { if !$0 { studio.problem = nil } })) { Button("OK") {} } message: { Text(studio.problem ?? "") }
        }
        .interactiveDismissDisabled()
    }

    private func save(asNew: Bool) { Task { if await studio.save(asNew: asNew) { player.closeStudio() } } }

    private func timeText(_ t: Double) -> String { clockText(t) + String(format: ".%02d", Int(max(t, 0) * 100) % 100) }

    private var transport: some View {
        HStack(spacing: 34) {
            Button { studio.move(to: studio.playhead - 15) } label: { Image(systemName: "gobackward.15").font(.title) }.accessibilityLabel("Back 15 seconds")
            Button { studio.togglePlaying() } label: { Image(systemName: studio.playing ? "pause.fill" : "play.fill").font(.system(size: 36)).frame(width: 48) }
                .accessibilityLabel(studio.playing ? "Pause" : "Play")
            Button { studio.move(to: studio.playhead + 15) } label: { Image(systemName: "goforward.15").font(.title) }.accessibilityLabel("Forward 15 seconds")
        }
        .buttonStyle(.plain)
        .disabled(studio.recording || studio.busy != nil || studio.duration == 0)
        .opacity(studio.recording ? 0.3 : 1).frame(height: 50)
    }

    private var trimBar: some View {
        let s = studio.selection ?? 0...0
        let whole = s.lowerBound < 0.01 && s.upperBound > studio.duration - 0.01
        return HStack {
            Button("Cancel") { studio.selection = nil }
            Spacer()
            Button("Keep Selection") { studio.trim() }.disabled(whole)
            Spacer()
            Button("Delete", role: .destructive) { studio.deleteSelection() }.disabled(whole)
        }
        .buttonStyle(.bordered).padding(.horizontal, 24).frame(height: 50)
    }

    private func bottom(hasLyrics: Bool) -> some View {
        HStack(alignment: .center) {
            HStack(spacing: 18) {
                Button { studio.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(studio.undoList.isEmpty).accessibilityLabel("Undo")
                Button { studio.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(studio.redoList.isEmpty).accessibilityLabel("Redo")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(studio.recording)
            Button { studio.toggleRecording() } label: {
                VStack(spacing: 6) {
                    ZStack {
                        Circle().strokeBorder(.secondary, lineWidth: 3)
                        RoundedRectangle(cornerRadius: studio.recording ? 7 : 30).fill(.red).padding(studio.recording ? 19 : 7)
                    }
                    .frame(width: 68, height: 68).animation(.snappy, value: studio.recording)
                    Text(studio.recording ? "Pause" : studio.duration == 0 ? "Record" : studio.atEnd ? "Resume" : "Replace").font(.caption.weight(.semibold)).foregroundStyle(.red)
                }
            }
            .buttonStyle(.plain).disabled(studio.busy != nil || studio.selection != nil)
            HStack(spacing: 18) {
                Button { studio.beginSelection() } label: { Image(systemName: "crop") }.disabled(studio.duration < 0.2 || studio.selection != nil).accessibilityLabel("Trim")
                Menu {
                    Toggle("Enhance Recording", isOn: Binding(get: { studio.session.enhance }, set: studio.setEnhance))
                    if studio.session.enhance {
                        Picker("Reverb", selection: Binding(get: { studio.session.reverb }, set: { studio.stopPlaying(); studio.session.reverb = $0 })) {
                            Text("None").tag(0.0); Text("A Little").tag(0.15); Text("Medium").tag(0.3); Text("A Lot").tag(0.5)
                        }
                    }
                    if hasLyrics { Toggle("Show Lyrics", isOn: $showLyrics) }
                } label: { Image(systemName: studio.session.enhance ? "wand.and.stars.inverse" : "wand.and.stars") }.accessibilityLabel("Enhance")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(studio.recording)
        }
        .font(.title2).padding(.horizontal, 24)
    }
}

/// The waveform close up, with the playhead fixed in the middle: drag it to move.
private struct BigWave: View {
    @ObservedObject var studio: Studio
    @State private var dragFrom: Double?
    private let perSecond: CGFloat = 80

    var body: some View {
        let peaks = studio.shownPeaks, head = studio.playhead, sel = studio.selection
        let liveFrom = studio.recording ? studio.session.pending?.at : nil
        Canvas { g, size in
            let mid = size.width / 2, h = size.height
            // One bar for every two readings: 25 a second.
            let bar = perSecond / 25
            let first = max(0, Int((head - Double(mid / perSecond)) * 25)), last = min(peaks.count / 2, Int((head + Double(mid / perSecond)) * 25) + 1)
            if first < last {
                for i in first..<last {
                    let t = Double(i) / 25
                    let v = CGFloat(max(peaks[i * 2], i * 2 + 1 < peaks.count ? peaks[i * 2 + 1] : 0)).squareRoot()
                    let x = mid + CGFloat(t - head) * perSecond, y = max(v * h * 0.92, 2)
                    let red = liveFrom.map { t >= $0 && t <= head } ?? false
                    let color: Color = red ? .red : sel.map { $0.contains(t) ? .yellow : .gray } ?? .primary.opacity(0.75)
                    g.fill(Path(roundedRect: CGRect(x: x, y: (h - y) / 2, width: bar * 0.6, height: y), cornerRadius: bar * 0.3), with: .color(color))
                }
            }
            g.fill(Path(CGRect(x: mid - 1, y: 0, width: 2, height: h)), with: .color(studio.recording ? .red : .blue))
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2)
            .onChanged { v in
                guard !studio.recording else { return }
                if dragFrom == nil { dragFrom = studio.playhead }
                studio.move(to: dragFrom! - Double(v.translation.width / perSecond))
            }
            .onEnded { _ in dragFrom = nil })
        .accessibilityElement().accessibilityLabel("Waveform").accessibilityValue(clockText(head))
        .accessibilityAdjustableAction { studio.move(to: studio.playhead + ($0 == .increment ? 1 : -1)) }
    }
}

/// The whole recording, with trim handles while selecting.
private struct Overview: View {
    @ObservedObject var studio: Studio
    @State private var grabbed: Grab?
    private enum Grab { case start, end, head }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height, total = max(studio.duration, 0.1)
            let peaks = studio.shownPeaks
            ZStack(alignment: .topLeading) {
                Canvas { g, size in
                    guard !peaks.isEmpty else { return }
                    let n = Int(size.width / 3)
                    for i in 0..<n {
                        let a = i * peaks.count / n, b = max((i + 1) * peaks.count / n, a + 1)
                        let v = CGFloat(peaks[a..<min(b, peaks.count)].max() ?? 0).squareRoot(), y = max(v * size.height * 0.85, 1.5)
                        let t = (Double(i) + 0.5) / Double(n) * total
                        let inside = studio.selection?.contains(t) ?? true
                        g.fill(Path(CGRect(x: CGFloat(i) * 3, y: (size.height - y) / 2, width: 2, height: y)), with: .color(.primary.opacity(inside ? 0.7 : 0.2)))
                    }
                }
                Rectangle().fill(studio.recording ? .red : .blue).frame(width: 2).offset(x: w * studio.playhead / total - 1)
                if let s = studio.selection {
                    let a = w * s.lowerBound / total, b = w * s.upperBound / total
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.yellow, lineWidth: 3).frame(width: max(b - a, 6)).offset(x: a)
                    handle(h).offset(x: a - 6)
                    handle(h).offset(x: b - 6)
                }
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle().inset(by: -14))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    guard !studio.recording, studio.duration > 0 else { return }
                    let t = min(max(v.location.x / w, 0), 1) * studio.duration
                    if grabbed == nil {
                        grabbed = .head
                        if let s = studio.selection {
                            let a = abs(v.startLocation.x - w * s.lowerBound / total), b = abs(v.startLocation.x - w * s.upperBound / total)
                            if min(a, b) < 30 { grabbed = a < b ? .start : .end }
                        }
                    }
                    if let s = studio.selection, grabbed != .head {
                        if grabbed == .start { studio.selection = min(t, s.upperBound - 0.1)...s.upperBound }
                        else { studio.selection = s.lowerBound...max(t, s.lowerBound + 0.1) }
                    }
                    // The close-up follows the handle, to place it exactly.
                    studio.move(to: t)
                }
                .onEnded { _ in grabbed = nil })
        }
        .accessibilityHidden(true)
    }

    private func handle(_ h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(.yellow).frame(width: 12, height: h)
            .overlay(Capsule().fill(.black.opacity(0.5)).frame(width: 2, height: h * 0.35))
    }
}

struct TrashView: View {
    @EnvironmentObject var library: Library
    @State private var emptying = false
    var body: some View {
        List {
            if library.trash.isEmpty { ContentUnavailableView("Nothing Here", systemImage: "trash") }
            ForEach(library.trash) { r in
                HStack {
                    VStack(alignment: .leading) {
                        Text(library.title(r)).lineLimit(1)
                        let left = max(0, Library.trashDays - Int(Date().timeIntervalSince(r.deleted ?? Date()) / 86400))
                        Text("\(r.date.formatted(date: .abbreviated, time: .omitted)) · \(clockText(r.duration)) · \(left) days left").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Recover") { library.recover(r.id) }.buttonStyle(.bordered)
                }
                .swipeActions { Button("Delete Forever", role: .destructive) { library.erase([r.id]) } }
            }
        }
        .navigationTitle("Recently Deleted").navigationBarTitleDisplayMode(.inline)
        .toolbar { if !library.trash.isEmpty { Button("Delete All") { emptying = true } } }
        .confirmationDialog("Delete all of these forever?", isPresented: $emptying, titleVisibility: .visible) {
            Button("Delete Forever", role: .destructive) { library.erase(library.trash.map(\.id)) }
        }
    }
}
