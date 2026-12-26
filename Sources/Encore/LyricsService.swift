import EncoreCore
import Foundation

/// LRCLIB, a free lyrics database. It searches by title and artist. One request at a time, spaced
/// out, because it turns away anyone faster.
actor LyricsService {
    static let shared = LyricsService()
    private var last = Date.distantPast

    enum Failure: LocalizedError {
        case busy, offline
        var errorDescription: String? {
            switch self {
            case .busy: return "The lyrics service is busy. Try again in a minute."
            case .offline: return "The lyrics service couldn't be reached. Check your connection."
            }
        }
    }

    private struct Row: Decodable { let trackName: String?; let artistName: String?; let plainLyrics: String? }

    func search(_ q: String, patient: Bool = false) async throws -> [LyricsHit] {
        var c = URLComponents(string: "https://lrclib.net/api/search")!
        c.queryItems = [URLQueryItem(name: "q", value: q)]
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var r = URLRequest(url: c.url!, timeoutInterval: 20)
        r.setValue("Encore", forHTTPHeaderField: "User-Agent")
        for attempt in 0..<(patient ? 4 : 2) {
            // Claim a slot before waiting, so callers that overlap still go one after another.
            let gap = patient ? 1.5 : 0.4
            let slot = max(Date(), last.addingTimeInterval(gap))
            last = slot
            try await Task.sleep(for: .seconds(max(0, slot.timeIntervalSinceNow)))
            let data: Data, response: URLResponse
            do { (data, response) = try await URLSession.shared.data(for: r) }
            catch { try Task.checkCancellation(); throw Failure.offline }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                return ((try? JSONDecoder().decode([Row].self, from: data)) ?? []).compactMap { row in
                    guard let t = row.trackName, let a = row.artistName, let l = row.plainLyrics, !l.isEmpty else { return nil }
                    return LyricsHit(title: t, artist: a, lyrics: l)
                }
            }
            guard code == 429 || code >= 500 else { return [] }
            try await Task.sleep(for: .seconds(patient ? Double(attempt + 1) * 8 : 2))
        }
        throw Failure.busy
    }
}
