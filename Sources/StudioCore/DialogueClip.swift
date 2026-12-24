import AVFoundation
import Foundation

/// Extract a short, authorized solo speech reference. The caller owns the
/// temporary WAV and removes it after local speaker registration.
public enum DialogueClip {
    private enum Failure: String, LocalizedError {
        case local = "请先把音频或视频保存到本机，再选择文件。"
        case input = "无法读取文件，请选择本机可播放的 WAV、AIFF、MP3、M4A、MOV 或 MP4。"
        case protected = "无法使用受保护的内容，请选择有权使用的无保护录音。"
        case noAudio = "未找到音轨，请选择带有单人对白的文件。"
        case range = "请选择文件内连续 2–8 秒的单人对白。"
        case decode = "所选时间内没有完整音频，请调整截取范围或更换文件。"
        case write = "无法保存临时对白，请检查存储空间和文件权限。"
        var errorDescription: String? { rawValue }
    }

    private static func local(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty || url.host == "localhost" else { return false }
        return (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
    }

    private static func open(_ url: URL) async throws -> (AVURLAsset, AVAssetTrack, Double) {
        try Task.checkCancellation()
        guard local(url) else { throw Failure.local }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { throw Failure.input }
        guard values.ubiquitousItemDownloadingStatus != .notDownloaded else { throw Failure.local }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
        ])
        do {
            guard try await !asset.load(.hasProtectedContent) else { throw Failure.protected }
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure.noAudio }
            let time = try await asset.load(.duration).seconds
            try Task.checkCancellation()
            guard time.isFinite && time >= 2 else { throw Failure.range }
            return (asset, track, time)
        } catch {
            try Task.checkCancellation()
            throw error as? Failure ?? Failure.input
        }
    }

    public static func duration(of url: URL) async throws -> Double {
        try await open(url).2
    }

    public static func extract(from url: URL, start: Double, length: Double, to destination: URL) async throws {
        try Task.checkCancellation()
        guard start.isFinite, start >= 0, (2...8).contains(length) else { throw Failure.range }
        let folder = destination.deletingLastPathComponent()
        guard local(folder), destination.pathExtension.lowercased() == "wav" else { throw Failure.local }
        let (asset, track, seconds) = try await open(url)
        guard start + length <= seconds + 1e-8 else { throw Failure.range }

        // Finish and close the WAV before publishing. Never replace an existing file.
        let temporary = folder.appendingPathComponent(".dialogue-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try autoreleasepool {
                try render(asset, track: track, start: start, length: length, to: temporary)
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: temporary, to: destination)
        } catch {
            try Task.checkCancellation()
            throw error as? Failure ?? Failure.write
        }
    }

    private static func render(_ asset: AVURLAsset, track: AVAssetTrack, start: Double,
                               length: Double, to url: URL) throws {
        let rate: CMTimeScale = 16_000
        let count = Int((length * Double(rate)).rounded())
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(rate), AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
        ]
        guard let reader = try? AVAssetReader(asset: asset) else { throw Failure.decode }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: rate),
                                       duration: CMTime(value: Int64(count), timescale: rate))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        guard reader.canAdd(output) else { throw Failure.decode }
        reader.add(output)
        guard reader.startReading() else { throw Failure.decode }
        defer { reader.cancelReading() }
        let writer = try AVAudioFile(forWriting: url, settings: settings,
                                     commonFormat: .pcmFormatInt16, interleaved: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard let pcm = AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: AVAudioFrameCount(count))
        else { throw Failure.write }
        var received = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = min(sample.numSamples, count - received)
            guard frames > 0 else { continue }
            pcm.frameLength = AVAudioFrameCount(frames)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                into: pcm.mutableAudioBufferList) == noErr
            else { throw Failure.decode }
            try writer.write(from: pcm)
            received += frames
        }
        // AVAssetReader may withhold a few final samples when resampling
        // (e.g. 6 from 44.1 kHz). Preserve an exact 2 s registration minimum
        // with silence rather than reading speech outside the user's selection.
        let missing = count - received
        guard reader.status == .completed, missing <= 32 else { throw Failure.decode }
        if missing > 0 {
            pcm.frameLength = AVAudioFrameCount(missing)
            guard let channel = pcm.int16ChannelData?[0] else { throw Failure.write }
            channel.update(repeating: 0, count: missing)
            try writer.write(from: pcm)
        }
    }
}
