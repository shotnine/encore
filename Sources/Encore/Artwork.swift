import EncoreCore
import SwiftUI

/// Covers made from the song: each one gets its own colours, always the same ones.
enum Artwork {
    static func colors(_ seed: UUID) -> [Color] {
        let b = seed.uuid
        let hue = Double(b.0) / 255, shift = 0.08 + Double(b.1) / 255 * 0.14
        return [Color(hue: hue, saturation: 0.62, brightness: 0.88),
                Color(hue: (hue + shift).truncatingRemainder(dividingBy: 1), saturation: 0.78, brightness: 0.42)]
    }

    static func seed(_ r: Recording) -> UUID { r.songID ?? r.id }

    @MainActor private static var cache: [UUID: UIImage] = [:]

    /// For the lock screen.
    @MainActor static func image(for r: Recording) -> UIImage? {
        let s = seed(r)
        if let i = cache[s] { return i }
        let renderer = ImageRenderer(content: ArtworkView(seed: s, song: r.songID != nil, corner: 0).frame(width: 600, height: 600))
        let i = renderer.uiImage
        cache[s] = i
        return i
    }
}

struct ArtworkView: View {
    let seed: UUID
    var song = true
    var corner: CGFloat = 8

    var body: some View {
        GeometryReader { g in
            ZStack {
                LinearGradient(colors: Artwork.colors(seed), startPoint: .topLeading, endPoint: .bottomTrailing)
                if song {
                    Image(systemName: "music.note").font(.system(size: g.size.width * 0.42, weight: .semibold))
                } else {
                    Image(systemName: "waveform").font(.system(size: g.size.width * 0.42, weight: .medium))
                }
            }
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: g.size.width, height: g.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .accessibilityHidden(true)
    }
}

func clockText(_ s: Double) -> String {
    guard s.isFinite else { return "0:00" }
    let t = Int(max(0, s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}
