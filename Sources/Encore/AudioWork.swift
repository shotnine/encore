import AVFoundation
import EncoreCore

enum AudioFailure: LocalizedError {
    case unreadable, write(String)
    var errorDescription: String? {
        switch self {
        case .unreadable: return "The sound in this recording couldn't be read."
        case .write(let s): return "The recording couldn't be saved: \(s)"
        }
    }
}

/// Reading, joining and writing sound. Nothing here changes a source file.
enum AudioWork {
    static let peakRate = 50.0

    /// The loudest sample in every 1/50 s.
    static func peaks(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AudioFailure.unreadable }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm(rate: 8000, channels: 1))
        reader.add(output)
        guard reader.startReading() else { throw AudioFailure.unreadable }
        var out: [Float] = [], top: Float = 0, n = 0
        while let b = output.copyNextSampleBuffer() {
            for x in samples(b) {
                top = max(top, abs(x)); n += 1
                if n == 160 { out.append(top); top = 0; n = 0 }
            }
        }
        guard reader.status == .completed else { throw AudioFailure.unreadable }
        if n > 0 { out.append(top) }
        return out
    }

    private static func pcm(rate: Double, channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
         AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]
    }

    private static func samples(_ b: CMSampleBuffer) -> [Float] {
        guard let block = CMSampleBufferGetDataBuffer(b) else { return [] }
        let bytes = CMBlockBufferGetDataLength(block)
        var x = [Float](repeating: 0, count: bytes / 4)
        x.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        return x
    }

    /// The edit as something AVFoundation can play.
    static func composition(_ list: EditList, files: [String: URL]) async throws -> (AVMutableComposition, channels: Int) {
        let comp = AVMutableComposition()
        guard let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw AudioFailure.unreadable }
        // A track doesn't keep its asset alive, and can't be inserted once the asset is gone: hold on to both.
        var sources: [String: (asset: AVURLAsset, track: AVAssetTrack, range: CMTimeRange)] = [:], channels = 1
        var at = CMTime.zero
        for s in list.segments {
            if sources[s.source] == nil {
                guard let u = files[s.source] else { throw AudioFailure.unreadable }
                let asset = AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                guard let t = try await asset.loadTracks(withMediaType: .audio).first else { throw AudioFailure.unreadable }
                let (formats, range) = try await t.load(.formatDescriptions, .timeRange)
                sources[s.source] = (asset, t, range)
                if let f = formats.first, let d = CMAudioFormatDescriptionGetStreamBasicDescription(f) {
                    channels = max(channels, min(Int(d.pointee.mChannelsPerFrame), 2))
                }
            }
            let source = sources[s.source]!
            let r = CMTimeRange(start: CMTime(seconds: s.start, preferredTimescale: 48000), end: CMTime(seconds: s.end, preferredTimescale: 48000))
                .intersection(source.range)
            guard r.duration > .zero else { continue }
            try track.insertTimeRange(r, of: source.track, at: at)
            at = at + r.duration
        }
        withExtendedLifetime(sources) {}
        guard at > .zero else { throw AudioFailure.unreadable }
        return (comp, channels)
    }

    private static func reader(_ comp: AVComposition, channels: Int) async throws -> (AVAssetReader, AVAssetReaderAudioMixOutput) {
        let r = try AVAssetReader(asset: comp)
        let o = AVAssetReaderAudioMixOutput(audioTracks: try await comp.loadTracks(withMediaType: .audio), audioSettings: pcm(rate: 48000, channels: channels))
        r.add(o)
        guard r.startReading() else { throw AudioFailure.unreadable }
        return (r, o)
    }

    /// Writes the edit to a new M4A. `reverb` only counts with `enhance`.
    static func render(_ list: EditList, files: [String: URL], to url: URL, title: String?, enhance: Bool, reverb: Double, lossless: Bool) async throws {
        let (comp, channels) = try await composition(list, files: files)
        var chain: VoiceChain?
        if enhance {
            // Listen through once for the level, so quiet takes come up and loud ones don't distort.
            let (r, o) = try await reader(comp, channels: channels)
            var windows: [Float] = [], sum: Float = 0, n = 0
            while let b = o.copyNextSampleBuffer() {
                try Task.checkCancellation()
                for x in samples(b) {
                    sum += x * x; n += 1
                    if n == 2400 * channels { windows.append((sum / Float(n)).squareRoot()); sum = 0; n = 0 }
                }
            }
            guard r.status == .completed else { throw AudioFailure.unreadable }
            var fx = VoiceFX.cover
            fx.bright = 0.35; fx.reverb = reverb
            fx.gain = Loudness.level(windowRMS: windows).map(Loudness.voiceGain) ?? 0
            chain = VoiceChain(rate: 48000, channels: channels, fx: fx)
        }

        try? FileManager.default.removeItem(at: url)
        let (r, o) = try await reader(comp, channels: channels)
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        var settings: [String: Any] = [AVSampleRateKey: 48000, AVNumberOfChannelsKey: channels]
        if lossless { settings[AVFormatIDKey] = kAudioFormatAppleLossless; settings[AVEncoderBitDepthHintKey] = 16 }
        else { settings[AVFormatIDKey] = kAudioFormatMPEG4AAC; settings[AVEncoderBitRateKey] = 96000 * channels }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        if let title {
            let m = AVMutableMetadataItem()
            m.identifier = .commonIdentifierTitle; m.value = title as NSString; m.extendedLanguageTag = "und"
            writer.metadata = [m]
        }
        guard writer.startWriting() else { throw AudioFailure.write(writer.error?.localizedDescription ?? "unknown error") }
        writer.startSession(atSourceTime: .zero)
        var declick = Declick(cuts: list.cuts, rate: 48000), position = 0
        do {
            while let b = o.copyNextSampleBuffer() {
                try Task.checkCancellation()
                if chain != nil || !list.cuts.isEmpty, let block = CMSampleBufferGetDataBuffer(b) {
                    var x = samples(b)
                    let frames = x.count / channels
                    var parts = (0..<channels).map { c in (0..<frames).map { x[$0 * channels + c] } }
                    for f in 0..<frames {
                        let g = declick.gain(position + f)
                        if g < 1 { for c in 0..<channels { parts[c][f] *= g } }
                    }
                    if let chain {
                        // Raw buffers, because the chain works on every channel at once.
                        let raw = parts.map { p in
                            let u = UnsafeMutablePointer<Float>.allocate(capacity: max(frames, 1)); u.initialize(from: p, count: frames); return u
                        }
                        chain.process(raw, frames: frames)
                        for c in 0..<channels { parts[c] = Array(UnsafeBufferPointer(start: raw[c], count: frames)); raw[c].deallocate() }
                    }
                    for f in 0..<frames { for c in 0..<channels { x[f * channels + c] = parts[c][f] } }
                    let status = x.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: $0.count) }
                    guard status == kCMBlockBufferNoErr else { throw AudioFailure.write("error \(status)") }
                    position += frames
                }
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { break }
                    try await Task.sleep(for: .milliseconds(4))
                }
                guard input.append(b) else { throw AudioFailure.write(writer.error?.localizedDescription ?? "unknown error") }
            }
            guard r.status == .completed else { throw AudioFailure.unreadable }
        } catch {
            writer.cancelWriting(); try? FileManager.default.removeItem(at: url)
            throw error
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw AudioFailure.write(writer.error?.localizedDescription ?? "unknown error") }
    }

    /// Layered memos hold several tracks: mixes them down to one file that can be edited.
    static func flatten(_ url: URL, to out: URL) async throws {
        guard let s = AVAssetExportSession(asset: AVURLAsset(url: url), presetName: AVAssetExportPresetAppleM4A) else { throw AudioFailure.unreadable }
        try? FileManager.default.removeItem(at: out)
        s.outputURL = out; s.outputFileType = .m4a
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in s.exportAsynchronously { c.resume() } }
        if s.status != .completed { throw AudioFailure.unreadable }
    }
}
