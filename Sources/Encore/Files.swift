import AVFoundation
import CryptoKit
import EncoreCore
import Foundation

/// What the backup script writes next to the files: Voice Memos' own names and dates.
struct MemoInfo: Codable { var title: String?; var date: Double? }

/// A file found in the app's folder, read off the main thread.
struct FoundFile: Sendable { var path: String; var fingerprint: String; var title: String; var date: Date; var duration: Double }

enum Files {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let support: URL = {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static let audioTypes: Set<String> = ["m4a", "qta", "mp3", "wav", "aac", "aif", "aiff", "caf", "flac", "mp4", "m4b"]
    static let sidecar = "voice-memos.json"

    static func url(_ path: String) -> URL { documents.appendingPathComponent(path) }

    static func audioPaths() -> [String] {
        guard let e = FileManager.default.enumerator(atPath: documents.path) else { return [] }
        return e.compactMap { $0 as? String }.filter { p in
            !p.split(separator: "/").contains { $0.hasPrefix(".") } && audioTypes.contains((p as NSString).pathExtension.lowercased())
        }
    }

    /// Size plus both ends of the file: enough to spot the same memo brought in twice.
    static func fingerprint(_ url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url), let size = try? h.seekToEnd(), size > 0 else { return nil }
        defer { try? h.close() }
        var sha = SHA256()
        sha.update(data: Data("\(size)".utf8))
        try? h.seek(toOffset: 0)
        if let d = try? h.read(upToCount: 131_072) { sha.update(data: d) }
        try? h.seek(toOffset: size > 131_072 ? size - 131_072 : 0)
        if let d = try? h.read(upToCount: 131_072) { sha.update(data: d) }
        return sha.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func readSidecar() -> [String: MemoInfo] {
        (try? Data(contentsOf: url(sidecar))).flatMap { try? JSONDecoder().decode([String: MemoInfo].self, from: $0) } ?? [:]
    }

    /// Reads name, date and length. Nil if the file isn't playable (or is still being copied).
    static func inspect(_ path: String, sidecar: [String: MemoInfo]) async -> FoundFile? {
        let u = url(path)
        guard let print = fingerprint(u) else { return nil }
        let asset = AVURLAsset(url: u)
        guard let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0.2,
              let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return nil }
        let meta = (try? await asset.load(.commonMetadata)) ?? []
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let i = AVMetadataItem.metadataItems(from: meta, filteredByIdentifier: id).first else { return nil }
            return try? await i.load(.stringValue)
        }
        let file = (path as NSString).lastPathComponent, stem = (file as NSString).deletingPathExtension
        let info = sidecar[file]
        var date = info?.date.map(Date.init(timeIntervalSince1970:)) ?? MemoName.date(from: stem)
        if date == nil, let item = try? await asset.load(.creationDate) { date = try? await item.load(.dateValue) }
        if date == nil { date = (try? u.resourceValues(forKeys: [.creationDateKey]))?.creationDate }
        var title = info?.title ?? stem
        if info?.title == nil, MemoName.date(from: stem) != nil { title = await text(.commonIdentifierTitle) ?? "Voice memo" }
        return FoundFile(path: path, fingerprint: print, title: title, date: date ?? Date(), duration: d)
    }

    /// Copies a file into the app's folder under a free name.
    static func bringIn(_ source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        // Already ours (saved straight into the app's folder): the scan picks it up.
        let home = documents.resolvingSymlinksInPath().path
        let s = source.resolvingSymlinksInPath().path
        if s.hasPrefix(home + "/"), !s.hasPrefix(home + "/Inbox/") { return }
        let stem = source.deletingPathExtension().lastPathComponent, ext = source.pathExtension
        var target = documents.appendingPathComponent(source.lastPathComponent)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            if fingerprint(target) == fingerprint(source) { return }
            target = documents.appendingPathComponent("\(stem) \(n).\(ext)"); n += 1
        }
        var failure: NSError?, copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &failure) { u in
            do { try FileManager.default.copyItem(at: u, to: target) } catch { copyError = error }
        }
        if let e = failure ?? copyError { throw e }
        if s.hasPrefix(home + "/Inbox/") { try? FileManager.default.removeItem(at: source) }
    }
}
