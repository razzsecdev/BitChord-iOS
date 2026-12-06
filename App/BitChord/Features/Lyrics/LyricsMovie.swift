import AVFoundation
import UIKit

enum LyricsMovie {
    enum Failure: LocalizedError {
        case audio, video
        var errorDescription: String? {
            switch self {
            case .audio: return "The audio for this passage could not be read. Try a downloaded copy."
            case .video: return "The lyric video could not be created."
            }
        }
    }

    static func export(request: LyricsShareRequest, source: AVURLAsset, story: Bool,
                       logo: Bool, style: LyricsCardStyle) async throws -> URL {
        guard let audio = try await source.loadTracks(withMediaType: .audio).first else { throw Failure.audio }
        let available = try await audio.load(.timeRange)
        let composition = AVMutableComposition()
        guard let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.audio }
        var slides: [(index: Int, start: CMTime)] = []
        var duration = CMTime.zero
        for (index, line) in request.lines.enumerated() where !line.isGap {
            guard let start = line.startMs, let end = line.stopMs, end > start else { throw Failure.audio }
            let range = CMTimeRange(start: CMTime(value: Int64(start), timescale: 1000),
                                    duration: CMTime(value: Int64(end - start), timescale: 1000)).intersection(available)
            guard range.duration.seconds > 0 else { throw Failure.audio }
            try sound.insertTimeRange(range, of: audio, at: duration)
            slides.append((index, duration))
            duration = duration + range.duration
        }
        guard !slides.isEmpty else { throw Failure.audio }
        let directory = FileManager.default.temporaryDirectory
        let intermediate = directory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: intermediate) }
        let writer = try AVAssetWriter(outputURL: intermediate, fileType: .mov)
        var cover: UIImage?
        if let url = request.artworkUrl { cover = await ReplayPoster.loadCover(url) }
        var card = LyricsShareCard.Content(request: request, story: story, cover: cover, showLogo: logo, style: style)
        let first = LyricsShareCard.draw(card)
        let width = 720
        let height = max(2, Int(CGFloat(width) * first.size.height / first.size.width) / 2 * 2)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw Failure.video }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure.video }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        for slide in slides {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? Failure.video }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            card.highlighted = slide.index
            guard let pool = adaptor.pixelBufferPool else { throw Failure.video }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw Failure.video }
            CVPixelBufferLockBaseAddress(buffer, [])
            let rendered = autoreleasepool { () -> Bool in
                guard let image = LyricsShareCard.draw(card).cgImage,
                      let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard rendered, adaptor.append(buffer, withPresentationTime: slide.start) else { throw Failure.video }
        }
        writer.endSession(atSourceTime: duration)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.video }
        let pictures = AVURLAsset(url: intermediate)
        guard let track = try await pictures.loadTracks(withMediaType: .video).first,
              let target = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.video }
        try target.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw Failure.video }
        let output = directory.appendingPathComponent("BitChord-" + UUID().uuidString + ".mp4")
        exporter.outputURL = output
        exporter.outputFileType = .mp4
        await exporter.export()
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw exporter.error ?? Failure.video
        }
        return output
    }
}
