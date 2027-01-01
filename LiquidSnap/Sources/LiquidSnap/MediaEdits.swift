import AVFoundation
import ImageIO
import SnapCore
import UniformTypeIdentifiers
import Vision

enum VNRecognize {
    /// Lines of text in a picture, each with a way to find where part of it is (bottom-left fractions).
    static func text(_ image: CGImage) -> [(String, (Range<String.Index>) -> CGRect?)] {
        let request = VNRecognizeTextRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { line in
            line.topCandidates(1).first.map { best in (best.string, { r in (try? best.boundingBox(for: r))?.boundingBox }) }
        }
    }
}

/// Videos and sound. Each function writes a new file and can be cancelled.
enum MediaEdits {
    /// Told how far an export is, from 0 to 1.
    @TaskLocal static var report: @Sendable (Double) -> Void = { _ in }

    static func seconds(_ file: URL) async throws -> Double { try await AVURLAsset(url: file).load(.duration).seconds }

    private static func export(_ asset: AVAsset, _ preset: String, _ type: AVFileType, _ to: URL, range: CMTimeRange? = nil,
                               video: AVVideoComposition? = nil, limit: Int64? = nil) async throws -> URL {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw EditError.unsupported }
        // macOS keeps half-made files beside the result while it works. Out of sight, and moved into
        // place once it is whole.
        let fm = FileManager.default
        let workshop = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: to, create: true)
        defer { try? fm.removeItem(at: workshop) }
        let draft = workshop.appendingPathComponent(to.lastPathComponent)
        session.outputURL = draft
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        session.audioTimePitchAlgorithm = .spectral // Faster or slower at the same pitch.
        if let range { session.timeRange = range }
        if let video { session.videoComposition = video }
        if let limit { session.fileLengthLimit = limit }
        nonisolated(unsafe) let running = session
        let report = report
        let watch = Task {
            while !Task.isCancelled { report(Double(running.progress)); try? await Task.sleep(for: .milliseconds(150)) }
        }
        defer { watch.cancel() }
        await withTaskCancellationHandler { await running.export() } onCancel: { running.cancelExport() }
        guard session.status == .completed else {
            throw session.status == .cancelled ? EditError.cancelled : session.error ?? EditError.failed
        }
        try fm.moveItem(at: draft, to: to)
        return to
    }

    private static func range(_ from: Double, _ to: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: to, preferredTimescale: 600))
    }

    private static func isVideo(_ asset: AVAsset) async throws -> Bool { try await !asset.loadTracks(withMediaType: .video).isEmpty }

    static func trim(_ file: URL, from: Double, to: Double, suffix: String = String(localized: "trimmed")) async throws -> URL {
        let asset = AVURLAsset(url: file)
        if try await isVideo(asset) {
            return try await export(asset, AVAssetExportPresetHighestQuality, .mp4, EditOutput.url(for: file, suffix, ext: "mp4"), range: range(from, to))
        }
        return try await export(asset, AVAssetExportPresetAppleM4A, .m4a, EditOutput.url(for: file, suffix, ext: "m4a"), range: range(from, to))
    }

    static func split(_ file: URL, at time: Double) async throws -> [URL] {
        let end = try await seconds(file)
        let first = try await trim(file, from: 0, to: time, suffix: "1")
        return [first, try await trim(file, from: time, to: end, suffix: "2")]
    }

    static func smaller(_ file: URL) async throws -> URL {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditError.unreadable }
        let before = Double((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let long = try await track.load(.naturalSize)
        let preset = max(long.width, long.height) > 1300 ? AVAssetExportPresetHEVC1920x1080 : AVAssetExportPresetMediumQuality
        let to = EditOutput.url(for: file, String(localized: "smaller"), ext: "mp4")
        let result = try await export(asset, preset, .mp4, to, limit: Int64(max(200_000, before * 0.55)))
        let after = Double((try? result.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        guard after < before else { try? FileManager.default.removeItem(at: result); throw EditError.nothingFound }
        return result
    }

    static func toSize(_ file: URL, bytes: Double) async throws -> URL {
        let asset = AVURLAsset(url: file), time = try await seconds(file)
        guard try await isVideo(asset) else {
            // The encoder only aims at a bitrate, so a file that came out too large is made again.
            var rate = Bitrate.fitting(bytes: bytes, seconds: time)
            while true {
                let made = try await audio(file, bitrate: rate, suffix: String(localized: "smaller"))
                let size = Double((try? made.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max)
                if size <= bytes { return made }
                try? FileManager.default.removeItem(at: made)
                rate *= min(0.9, bytes / size * 0.95)
            }
        }
        let rate = Bitrate.fitting(bytes: bytes, seconds: time)
        // The encoder treats the limit as a wish, and at worst stops early. Neither is acceptable,
        // so ask for less, then for a smaller picture, until it fits.
        let presets = [AVAssetExportPreset1920x1080, AVAssetExportPreset1280x720, AVAssetExportPreset640x480, AVAssetExportPresetMediumQuality, AVAssetExportPresetLowQuality]
        for preset in presets.dropFirst(rate > 3_500_000 ? 0 : rate > 1_500_000 ? 1 : 2) {
            for share in [0.97, 0.7] {
                let result = try await export(asset, preset, .mp4, EditOutput.url(for: file, String(localized: "smaller"), ext: "mp4"), limit: Int64(bytes * share))
                let size = Double((try? result.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max)
                if size <= bytes, try await seconds(result) > time * 0.98 { return result }
                try? FileManager.default.removeItem(at: result)
            }
        }
        throw EditError.nothingFound
    }

    static func gif(_ file: URL, from: Double, to: Double, width: Int = 480, rate: Double = 12) async throws -> URL {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: width, height: width * 4)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 60)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 60)
        let count = max(1, Int((to - from) * rate)), out = EditOutput.url(for: file, "", ext: "gif")
        guard let gif = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw EditError.failed }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        do {
            for i in 0..<count {
                try Task.checkCancellation()
                report(Double(i) / Double(count))
                let frame = try await generator.image(at: CMTime(seconds: from + Double(i) / rate, preferredTimescale: 600)).image
                CGImageDestinationAddImage(gif, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / rate]] as CFDictionary)
            }
            guard CGImageDestinationFinalize(gif) else { throw EditError.failed }
        } catch { try? FileManager.default.removeItem(at: out); throw error }
        return out
    }

    static func soundOnly(_ file: URL) async throws -> URL {
        let asset = AVURLAsset(url: file)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw EditError.nothingFound }
        return try await export(asset, AVAssetExportPresetAppleM4A, .m4a, EditOutput.url(for: file, String(localized: "sound"), ext: "m4a"))
    }

    static func silent(_ file: URL) async throws -> URL {
        let asset = AVURLAsset(url: file), mix = AVMutableComposition()
        try await add(asset, to: mix, sound: false)
        let mov = file.pathExtension.lowercased() == "mov"
        return try await export(mix, AVAssetExportPresetPassthrough, mov ? .mov : .mp4, EditOutput.url(for: file, String(localized: "silent"), ext: mov ? "mov" : "mp4"))
    }

    /// Appends a file's picture and sound to a composition, upright.
    private static func add(_ asset: AVAsset, to mix: AVMutableComposition, sound: Bool = true) async throws {
        let start = mix.duration, all = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        for type in [AVMediaType.video, .audio] where sound || type == .video {
            guard let track = try await asset.loadTracks(withMediaType: type).first else { continue }
            let to = mix.tracks(withMediaType: type).first ?? mix.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            try to?.insertTimeRange(all.intersection(try await track.load(.timeRange)), of: track, at: start)
            if type == .video, start == .zero { to?.preferredTransform = try await track.load(.preferredTransform) }
        }
    }

    static func convert(_ file: URL, mov: Bool) async throws -> URL {
        try await export(AVURLAsset(url: file), AVAssetExportPresetHighestQuality, mov ? .mov : .mp4, EditOutput.url(for: file, "", ext: mov ? "mov" : "mp4"))
    }

    static func speed(_ file: URL, _ rate: Double) async throws -> URL {
        let asset = AVURLAsset(url: file), mix = AVMutableComposition()
        try await add(asset, to: mix)
        mix.scaleTimeRange(CMTimeRange(start: .zero, duration: mix.duration), toDuration: CMTimeMultiplyByFloat64(mix.duration, multiplier: 1 / rate))
        let video = try await isVideo(asset), suffix = "\(rate.formatted())x"
        return try await export(mix, video ? AVAssetExportPresetHighestQuality : AVAssetExportPresetAppleM4A, video ? .mp4 : .m4a,
                                EditOutput.url(for: file, suffix, ext: video ? "mp4" : "m4a"))
    }

    static func join(_ files: [URL]) async throws -> URL {
        let mix = AVMutableComposition()
        var instructions: [AVMutableVideoCompositionInstruction] = [], canvas = CGSize.zero
        for file in files {
            let asset = AVURLAsset(url: file), start = mix.duration
            try await add(asset, to: mix)
            guard let source = try await asset.loadTracks(withMediaType: .video).first, let track = mix.tracks(withMediaType: .video).first else { continue }
            let transform = try await source.load(.preferredTransform)
            let shown = CGRect(origin: .zero, size: try await source.load(.naturalSize)).applying(transform)
            if canvas == .zero { canvas = CGSize(width: (abs(shown.width) / 2).rounded() * 2, height: (abs(shown.height) / 2).rounded() * 2) }
            // Each clip fits inside the first one's shape, centred.
            let k = min(canvas.width / abs(shown.width), canvas.height / abs(shown.height))
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            layer.setTransform(transform.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY)).concatenating(CGAffineTransform(scaleX: k, y: k))
                .concatenating(CGAffineTransform(translationX: (canvas.width - abs(shown.width) * k) / 2, y: (canvas.height - abs(shown.height) * k) / 2)), at: start)
            let step = AVMutableVideoCompositionInstruction()
            step.timeRange = CMTimeRange(start: start, end: mix.duration)
            step.layerInstructions = [layer]
            instructions.append(step)
        }
        guard !instructions.isEmpty else {
            return try await export(mix, AVAssetExportPresetAppleM4A, .m4a, EditOutput.url(for: files[0], String(localized: "joined"), ext: "m4a"))
        }
        mix.tracks(withMediaType: .video).first?.preferredTransform = .identity
        let video = AVMutableVideoComposition()
        video.instructions = instructions
        video.renderSize = canvas
        video.frameDuration = CMTime(value: 1, timescale: 30)
        return try await export(mix, AVAssetExportPresetHighestQuality, .mp4, EditOutput.url(for: files[0], String(localized: "joined"), ext: "mp4"), video: video)
    }

    /// - Parameter box: pixels of the upright picture, top-left origin.
    static func crop(_ file: URL, _ box: CGRect) async throws -> URL {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw EditError.unreadable }
        let transform = try await track.load(.preferredTransform)
        let shown = CGRect(origin: .zero, size: try await track.load(.naturalSize)).applying(transform)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform.concatenating(CGAffineTransform(translationX: -shown.minX - box.minX, y: -shown.minY - box.minY)), at: .zero)
        let step = AVMutableVideoCompositionInstruction()
        step.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        step.layerInstructions = [layer]
        let video = AVMutableVideoComposition()
        video.instructions = [step]
        video.renderSize = box.size
        let rate = try await track.load(.nominalFrameRate)
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, rate.rounded())))
        return try await export(asset, AVAssetExportPresetHighestQuality, .mp4, EditOutput.url(for: file, String(localized: "cropped"), ext: "mp4"), video: video)
    }

    static func frame(_ file: URL, at time: Double, width: CGFloat = 0) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        if width > 0 { generator.maximumSize = CGSize(width: width, height: width * 3) }
        return try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }

    static func frames(_ file: URL, everySecond: Bool) async throws -> [URL] {
        let end = try await seconds(file)
        let times = everySecond ? Array(stride(from: 0.0, to: end, by: 1)) : (0..<10).map { end * (Double($0) + 0.5) / 10 }
        // Many files, so they get a folder.
        let folder = FileWork.free(file.deletingPathExtension().lastPathComponent + " " + String(localized: "frames"), in: file.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (i, t) in times.enumerated() {
            try Task.checkCancellation()
            try PhotoEdits.data(try await frame(file, at: t), .jpeg).write(to: folder.appendingPathComponent(String(format: "%03d.jpg", i + 1)))
        }
        return [folder]
    }

    // MARK: Sound

    static func wav(_ file: URL) throws -> URL {
        try rewrite(file, EditOutput.url(for: file, "", ext: "wav")) { f in
            [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: f.sampleRate, AVNumberOfChannelsKey: f.channelCount, AVLinearPCMBitDepthKey: 16,
             AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        }
    }
    static func m4a(_ file: URL) async throws -> URL {
        try await export(AVURLAsset(url: file), AVAssetExportPresetAppleM4A, .m4a, EditOutput.url(for: file, "", ext: "m4a"))
    }
    static func audio(_ file: URL, bitrate: Double, suffix: String) async throws -> URL {
        // AAC sounds poor below this, and a file that is still too large would be a lie.
        guard bitrate >= 24_000 else { throw EditError.nothingFound }
        return try rewrite(file, EditOutput.url(for: file, suffix, ext: "m4a")) { f in
            let channels = bitrate < 64_000 ? 1 : min(2, f.channelCount)
            return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: bitrate < 40_000 ? 22_050 : min(44_100, f.sampleRate), AVNumberOfChannelsKey: channels,
                    AVEncoderBitRateKey: min(bitrate, 256_000)]
        }
    }

    private static func rewrite(_ file: URL, _ to: URL, _ settings: (AVAudioFormat) -> [String: Any]) throws -> URL {
        let input = try AVAudioFile(forReading: file), format = input.processingFormat
        let wanted = settings(format)
        do {
            let output = try AVAudioFile(forWriting: to, settings: wanted)
            let same = output.processingFormat == format
            let converter = same ? nil : AVAudioConverter(from: format, to: output.processingFormat)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768) else { throw EditError.failed }
            if same {
                while input.framePosition < input.length { try input.read(into: buffer); try output.write(from: buffer) }
            } else {
                guard let converter, let target = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 32_768) else { throw EditError.failed }
                while true {
                    var failure: NSError?
                    let status = converter.convert(to: target, error: &failure) { _, state in
                        guard input.framePosition < input.length, (try? input.read(into: buffer)) != nil, buffer.frameLength > 0 else { state.pointee = .endOfStream; return nil }
                        state.pointee = .haveData
                        return buffer
                    }
                    if let failure { throw failure }
                    if target.frameLength > 0 { try output.write(from: target) }
                    if status == .endOfStream || status == .error { break }
                }
            }
        } catch { try? FileManager.default.removeItem(at: to); throw error }
        return to
    }
}
