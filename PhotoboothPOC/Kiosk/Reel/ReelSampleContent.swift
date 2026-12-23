#if DEBUG
import AVFoundation
import SwiftUI

/// `-screen reelSheet -reelSample [-reelStep make]`: fills the sheet with a message, more photos, three
/// songs and a couple of exclusions so both steps can be screenshotted.
@MainActor
enum ReelSampleContent {
    private static var requested: Bool { KioskLaunch.screen == .reelSheet && KioskLaunch.arguments.contains("-reelSample") }

    /// Before the sheet reads the Event's folder.
    static func prepare(directory: URL) async {
        guard requested else { return }
        let guestbook = directory.appendingPathComponent("Guestbook", isDirectory: true)
        let composites = directory.appendingPathComponent("Composites", isDirectory: true)
        try? FileManager.default.createDirectory(at: guestbook, withIntermediateDirectories: true)
        guard (try? FileManager.default.contentsOfDirectory(atPath: guestbook.path))?.isEmpty != false,
              let video = try? await makeVideo(seconds: 7, in: guestbook) else { return }
        for i in 0..<2 {
            let message = GuestbookMessage(fileURL: video, duration: 7, recordedAt: Date().addingTimeInterval(Double(i)))
            let moved = i == 0 ? video : guestbook.appendingPathComponent("\(message.id.uuidString).mp4")
            if i > 0 { try? FileManager.default.copyItem(at: video, to: moved) }
            var stored = message
            stored.fileURL = moved
            if let data = try? JSONEncoder().encode(stored) { try? data.write(to: guestbook.appendingPathComponent("\(message.id.uuidString).json")) }
        }
        for i in 0..<5 {
            let id = UUID()
            let url = composites.appendingPathComponent("\(id.uuidString).jpg")
            try? PartyScene.shotJPEG(size: CGSize(width: i % 2 == 0 ? 1800 : 1200, height: i % 2 == 0 ? 1200 : 1800), variant: i + 10).write(to: url)
            let composite = Composite(id: id, createdAt: Date().addingTimeInterval(Double(i) - 20), layoutID: "sample", layoutName: "Sample", fileURL: url)
            if let data = try? JSONEncoder().encode(composite) { try? data.write(to: composites.appendingPathComponent("\(id.uuidString).json")) }
        }
    }

    /// After the sheet has loaded.
    static func finish(model: ReelModel) async {
        guard requested else { return }
        if let first = model.candidates.first(where: { $0.kind == .photo }) { model.toggle(first) }
        if let gif = model.candidates.first(where: { $0.kind == .gif }) { model.toggle(gif) }
        var urls: [URL] = []
        for (i, name) in ["Dancing Queen", "September", "Uptown Funk"].enumerated() {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).wav")
            if (try? tone(seconds: 150 + Double(i) * 40, to: url)) != nil { urls.append(url) }
        }
        await model.addSongs(urls)
        if let i = KioskLaunch.arguments.firstIndex(of: "-reelStep"), i + 1 < KioskLaunch.arguments.count, KioskLaunch.arguments[i + 1] == "make" {
            model.step = .make
        }
    }

    private static func tone(seconds: Double, to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8000, channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(seconds * 8000)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.int16ChannelData![0][i] = Int16(4000 * sin(2 * .pi * 330 * Double(i) / 8000)) }
        try file.write(from: buffer)
    }

    private static func makeVideo(seconds: Double, in folder: URL) async throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        let size = CGSize(width: 640, height: 360)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<Int(seconds * 4) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let pixels = buffer else { continue }
            CVPixelBufferLockBaseAddress(pixels, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: 640, height: 360, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                PartyScene.draw(in: ctx, size: size, time: Double(i) / 4, lit: true, variant: 7)
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 4))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }
}
#endif
