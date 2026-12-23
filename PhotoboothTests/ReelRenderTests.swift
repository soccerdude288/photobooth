import AVFoundation
import Foundation
import Testing
import UIKit
@testable import PhotoboothPOC

/// A small real render: two photos, a message and a GIF become an MP4 with video and sound.
/// Serialized: the renders share the compositor's image cache, so they can't overlap.
@Suite(.serialized)
@MainActor
struct ReelRenderTests {
    static let sampleFramesDirectory = ProcessInfo.processInfo.environment["REEL_FRAMES_DIR"]

    @Test func rendersAReelWithVideoAndAudio() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReelRender-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ReelRender-\(UUID().uuidString)")!)
        store.event.name = "Jess's 30th"

        // Two photos (one portrait, one landscape), a GIF, a message, and a Test Session photo that must stay out.
        _ = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1800, height: 1200), variant: 1), preset: .heroAndTwo)
        let message = GuestbookMessage(fileURL: try await Self.makeMessage(seconds: 2, size: CGSize(width: 1920, height: 1080)), duration: 2)
        _ = try store.importGuestbookMessage(message)
        let frames = (1...4).compactMap { PartyScene.image(size: CGSize(width: 800, height: 560), time: Double($0), lit: true, variant: $0)?.cgImage }
        _ = try store.saveGif(data: try #require(GifEncoder.encode(frames, style: .stopMotion)), style: .stopMotion)
        _ = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1200, height: 1800), variant: 2), preset: .heroAndTwo)
        _ = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1800, height: 1200), variant: 3), preset: .heroAndTwo, isTest: true)

        let plan = await ReelBuilder.plan(event: store.event, directory: store.eventDirectory)
        #expect(plan.timeline.photoCount == 2)
        #expect(plan.timeline.messageCount == 1)
        #expect(plan.timeline.gifCount == 1)

        let music = try Self.makeTone(seconds: 1)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("reel-\(UUID().uuidString).mp4")
        var lastProgress = 0.0
        _ = try await ReelBuilder.render(plan, music: [music], to: output) { lastProgress = $0 }
        #expect(lastProgress == 1)

        let asset = AVURLAsset(url: output)
        let duration = try await asset.load(.duration).seconds
        #expect(abs(duration - plan.duration) < 0.25, "expected \(plan.duration) s, got \(duration) s")
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await video.load(.naturalSize) == CGSize(width: 1920, height: 1080))
        #expect(!(try await asset.loadTracks(withMediaType: .audio)).isEmpty)

        if let dir = Self.sampleFramesDirectory {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for item in plan.timeline.items {
                let t = item.start + item.duration * 0.55
                let image = try generator.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil)
                let name = "\(item.index)-\(item.kind).png"
                try UIImage(cgImage: image).pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
            let fade = plan.timeline.items[1]
            let image = try generator.copyCGImage(at: CMTime(seconds: fade.start + fade.fadeIn / 2, preferredTimescale: 600), actualTime: nil)
            try UIImage(cgImage: image).pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("crossfade.png"))
        }
    }

    /// Two short songs, one excluded photo: the render uses only what the review left in and plays both songs.
    @Test func rendersTwoSongsAndLeavesOutAnExcludedPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReelRender-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ReelRender-\(UUID().uuidString)")!)
        let kept = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1800, height: 1200), variant: 1), preset: .heroAndTwo)
        let dropped = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1200, height: 1800), variant: 2), preset: .heroAndTwo)
        let plan = await ReelBuilder.plan(event: store.event, directory: store.eventDirectory, excluded: [dropped.id])
        #expect(plan.candidates.count == 2)
        #expect(plan.timeline.photoCount == 1)
        #expect(plan.timeline.items.compactMap(\.url).map(\.lastPathComponent) == [kept.fileURL.lastPathComponent])

        // The reel is 3 + 3 - 0.6 = 5.4 s: song one runs 4 s, song two crossfades in and is cut at the end.
        let songs = [try Self.makeTone(seconds: 4), try Self.makeTone(seconds: 4, frequency: 660)]
        let theme = BoothTheme.resolve(id: store.event.themeID, customAccent: store.event.customAccent)
        let build = try await ReelBuilder.compose(plan, music: songs, theme: theme)
        let mix = try #require(build.audioMix as? AVMutableAudioMix)
        #expect(mix.inputParameters.count == 2)

        let output = FileManager.default.temporaryDirectory.appendingPathComponent("reel-\(UUID().uuidString).mp4")
        _ = try await ReelBuilder.render(plan, music: songs, to: output) { _ in }
        let asset = AVURLAsset(url: output)
        #expect(abs(try await asset.load(.duration).seconds - plan.duration) < 0.25)
        #expect(!(try await asset.loadTracks(withMediaType: .audio)).isEmpty)
    }

    @Test func aReelOfOnlyAPhotoStillRenders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReelRender-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ReelRender-\(UUID().uuidString)")!)
        _ = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1800, height: 1200), variant: 1), preset: .heroAndTwo)
        let plan = await ReelBuilder.plan(event: store.event, directory: store.eventDirectory)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("reel-\(UUID().uuidString).mp4")
        _ = try await ReelBuilder.render(plan, music: [], to: output) { _ in }
        let asset = AVURLAsset(url: output)
        #expect(abs(try await asset.load(.duration).seconds - plan.duration) < 0.25)
    }

    @Test func anEventWithNothingInItCannotBeRendered() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReelRender-\(UUID().uuidString)")
        let store = EventStore(rootURL: root, defaults: UserDefaults(suiteName: "ReelRender-\(UUID().uuidString)")!)
        let plan = await ReelBuilder.plan(event: store.event, directory: store.eventDirectory)
        await #expect(throws: ReelBuilder.ReelError.self) {
            _ = try await ReelBuilder.render(plan, music: [], to: FileManager.default.temporaryDirectory.appendingPathComponent("x.mp4")) { _ in }
        }
    }

    // MARK: fixtures

    /// A moving-colour video with a tone, like a Guestbook Message.
    static func makeMessage(seconds: Double, size: CGSize) async throws -> URL {
        let dir = FileManager.default.temporaryDirectory
        let videoURL = dir.appendingPathComponent("msg-v-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        let fps = 10
        for i in 0..<Int(seconds * Double(fps)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil, &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            PartyScene.draw(in: ctx, size: size, time: Double(i) / Double(fps), lit: true, variant: 5)
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()

        // Mux in a tone.
        let tone = try makeTone(seconds: seconds)
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL), toneAsset = AVURLAsset(url: tone)
        let range = CMTimeRange(start: .zero, duration: try await videoAsset.load(.duration))
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: try await videoAsset.loadTracks(withMediaType: .video)[0], at: .zero)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
            .insertTimeRange(range, of: try await toneAsset.loadTracks(withMediaType: .audio)[0], at: .zero)
        let out = dir.appendingPathComponent("msg-\(UUID().uuidString).mov")
        let session = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality))
        try await session.export(to: out, as: .mov)
        return out
    }

    /// A mono 44.1 kHz sine tone as a WAV file.
    static func makeTone(seconds: Double, frequency: Double = 440) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tone-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames = AVAudioFrameCount(seconds * 44100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.int16ChannelData![0][i] = Int16(8000 * sin(2 * .pi * frequency * Double(i) / 44100)) }
        try file.write(from: buffer)
        return url
    }
}
