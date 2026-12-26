import AVFoundation
import EncoreCore

var failed = 0
func check(_ n: String, _ ok: Bool, _ note: String = "") { print(ok ? "ok   " : "FAIL ", n, note); if !ok { failed += 1 } }

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("encore-check-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

/// The same kind of file the recorder writes: 48 kHz 16-bit PCM in a CAF.
func piece(_ name: String, _ seconds: Double, _ hz: Double, channels: Int = 1) throws -> URL {
    let u = dir.appendingPathComponent(name)
    let f = try AVAudioFile(forWriting: u, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
    let n = AVAudioFrameCount(seconds * 48000)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!
    b.frameLength = n
    for c in 0..<channels { for i in 0..<Int(n) { b.floatChannelData![c][i] = Float(0.2 * sin(2 * .pi * hz * Double(i) / 48000)) } }
    try f.write(from: b)
    return u
}

func describe(_ e: Error) -> String { let n = e as NSError; return "\(n.domain) \(n.code) \(n.localizedDescription) \(n.userInfo[NSUnderlyingErrorKey] ?? "")" }

let a = try piece("a.caf", 3.0137, 440), b = try piece("b.caf", 1.5, 880), s = try piece("s.caf", 2, 300, channels: 2)
let files = ["a": a, "b": b, "s": s]
var one = EditList(); one.record(Segment(source: "a", start: 0, end: 3.0137), at: 0)
var replaced = one; replaced.record(Segment(source: "b", start: 0, end: 1.5), at: 1)
var cut = replaced; cut.delete(0.5, 1.2)
var stereo = one; stereo.record(Segment(source: "s", start: 0, end: 2), at: stereo.duration)

for (name, list) in [("one piece", one), ("recorded over", replaced), ("cut", cut), ("mono + stereo", stereo)] {
    do {
        let (c, _) = try await AudioWork.composition(list, files: files)
        check("join: \(name)", abs(c.duration.seconds - list.duration) < 0.01, "\(c.duration.seconds) s")
        let item = AVPlayerItem(asset: c), p = AVPlayer(playerItem: item)
        for _ in 0..<50 where item.status == .unknown { _ = p; try await Task.sleep(for: .milliseconds(100)) }
        check("play: \(name)", item.status == .readyToPlay, item.error.map(describe) ?? "")
    } catch { check("join: \(name)", false, describe(error)) }
    for (how, enhance, lossless) in [("plain", false, false), ("lossless", false, true), ("enhanced", true, false)] {
        let out = dir.appendingPathComponent("out.m4a")
        do {
            try await AudioWork.render(list, files: files, to: out, title: "Test", enhance: enhance, reverb: enhance ? 0.3 : 0, lossless: lossless)
            let d = try await AVURLAsset(url: out).load(.duration).seconds
            let p = try await AudioWork.peaks(out)
            check("save \(how): \(name)", abs(d - list.duration) < 0.1 && (p.max() ?? 0) > 0.1, String(format: "%.3f s, loudest %.2f", d, p.max() ?? 0))
        } catch { check("save \(how): \(name)", false, describe(error)) }
    }
    // What was saved can be edited again.
    if name == "cut" {
        do {
            let out = dir.appendingPathComponent("out.m4a"), again = dir.appendingPathComponent("again.m4a")
            var l = EditList([Segment(source: "base", start: 0, end: try await AVURLAsset(url: out).load(.duration).seconds)]); l.trim(0.5, 1.5)
            try await AudioWork.render(l, files: ["base": out], to: again, title: nil, enhance: false, reverb: 0, lossless: false)
            check("edit a saved file", abs(try await AVURLAsset(url: again).load(.duration).seconds - 1) < 0.1)
        } catch { check("edit a saved file", false, describe(error)) }
    }
}
try? FileManager.default.removeItem(at: dir)
print(failed == 0 ? "All good" : "\(failed) failed")
exit(failed == 0 ? 0 : 1)
