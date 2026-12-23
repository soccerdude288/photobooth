import AVFoundation
import CoreImage
import SwiftUI

/// Builds a party reel for one Event and renders it to an MP4.
///
///     let plan = await ReelBuilder.plan(event: event, directory: dir)
///     let url  = try await ReelBuilder.render(plan, music: songURLs, to: out) { progress in … }
///
/// The reel is an `AVMutableComposition` (message video and sound, background music) with an
/// `AVMutableVideoComposition` whose custom compositor (`ReelCompositor`) draws title, photos and
/// GIFs and crossfades between items. Cancel by cancelling the task that calls `render`.
enum ReelBuilder {
    /// The reel before it is rendered: everything the Event has (`candidates`, in time order), what the
    /// Operator left out, and the timeline of what remains.
    struct Plan {
        let event: Event
        let candidates: [ReelSource]
        let excluded: Set<UUID>
        let timeline: ReelTimeline
        var duration: Double { timeline.duration }

        init(event: Event, candidates: [ReelSource], excluded: Set<UUID> = []) {
            self.event = event
            self.candidates = candidates
            self.excluded = excluded
            timeline = .make(sources: candidates.filter { !excluded.contains($0.id) })
        }

        /// The same candidates with a different set left out. Cheap, so the review can call it on every tap.
        func excluding(_ ids: Set<UUID>) -> Plan { Plan(event: event, candidates: candidates, excluded: ids) }
    }

    enum ReelError: LocalizedError {
        case nothingToShow
        case exportFailed(String)

        var errorDescription: String? {
            switch self {
            case .nothingToShow: "This Event has no photos, GIFs or messages to put in a reel."
            case .exportFailed(let why): "The reel couldn't be made: \(why)"
            }
        }
    }

    /// Reads the Event's folder and lays the reel out. Messages whose file is missing or unreadable are left out.
    static func plan(event: Event, directory: URL, excluded: Set<UUID> = []) async -> Plan {
        let content = ReelContent.load(eventDirectory: directory)
        var sources: [ReelSource] = []
        for composite in content.composites where FileManager.default.fileExists(atPath: composite.fileURL.path) {
            sources.append(ReelSource(kind: .photo, date: composite.createdAt, url: composite.fileURL, natural: 0, id: composite.id))
        }
        for gif in content.gifs where FileManager.default.fileExists(atPath: gif.fileURL.path) {
            sources.append(ReelSource(kind: .gif, date: gif.createdAt, url: gif.fileURL, natural: GifReader.loopDuration(of: gif.fileURL), id: gif.id))
        }
        for message in content.messages where FileManager.default.fileExists(atPath: message.fileURL.path) {
            let asset = AVURLAsset(url: message.fileURL)
            guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
                  let length = try? await asset.load(.duration).seconds, length.isFinite, length > 0 else { continue }
            sources.append(ReelSource(kind: .message, date: message.recordedAt, url: message.fileURL, natural: length, id: message.id))
        }
        // `ReelContent` reads folders in no particular order; the review shows them as they happened.
        sources = ReelTimeline.inOrder(sources)
        return Plan(event: event, candidates: sources, excluded: excluded)
    }

    /// Renders `plan` to `output` (replacing a file already there). `music` is the soundtrack, in play order.
    /// `progress` gets 0...1 on the main actor.
    @MainActor
    static func render(_ plan: Plan, music: [URL] = [], to output: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        guard plan.timeline.items.contains(where: { $0.kind != .title }) else { throw ReelError.nothingToShow }
        ReelImageCache.shared.removeAll()
        defer { ReelImageCache.shared.removeAll() }

        let theme = BoothTheme.resolve(id: plan.event.themeID, customAccent: plan.event.customAccent)
        let build = try await compose(plan, music: music, theme: theme)

        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: build.composition, presetName: AVAssetExportPreset1920x1080) else {
            throw ReelError.exportFailed("export isn't available")
        }
        session.videoComposition = build.video
        session.audioMix = build.audioMix
        session.timeRange = CMTimeRange(start: .zero, duration: build.composition.duration)

        let watcher = Task { @MainActor in
            for await state in session.states(updateInterval: 0.2) {
                if case .exporting(let p) = state { progress(p.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        do {
            try await session.export(to: output, as: .mp4)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        } catch {
            try? FileManager.default.removeItem(at: output)
            if Task.isCancelled { throw CancellationError() }
            throw ReelError.exportFailed(error.localizedDescription)
        }
        progress(1)
        return output
    }

    struct Build {
        let composition: AVMutableComposition
        let video: AVMutableVideoComposition
        let audioMix: AVAudioMix?
    }

    /// The composition, video composition and audio mix for a plan (exposed for tests).
    static func compose(_ plan: Plan, music: [URL], theme: BoothTheme) async throws -> Build {
        let timeline = plan.timeline
        let composition = AVMutableComposition()
        let total = cm(timeline.duration)
        let timescale: CMTimeScale = 600

        // A stand-in video stretched over the whole reel: an empty track doesn't give the composition
        // a length, and stretches with no message video still need one to render.
        let spineURL = try await makeSpineClip()
        defer { try? FileManager.default.removeItem(at: spineURL) }
        let spineAsset = AVURLAsset(url: spineURL)
        if let source = try await spineAsset.loadTracks(withMediaType: .video).first,
           let spine = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let clip = CMTimeRange(start: .zero, duration: try await spineAsset.load(.duration))
            try spine.insertTimeRange(clip, of: source, at: .zero)
            spine.scaleTimeRange(clip, toDuration: total)
        }

        // Silence under the whole reel, so the MP4 always has an audio track (the export fails without one).
        let silenceURL = try makeSilenceClip()
        defer { try? FileManager.default.removeItem(at: silenceURL) }
        let silenceAsset = AVURLAsset(url: silenceURL)
        if let source = try await silenceAsset.loadTracks(withMediaType: .audio).first,
           let silence = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let clip = CMTimeRange(start: .zero, duration: try await silenceAsset.load(.duration))
            var cursor = CMTime.zero
            while cursor < total {
                try silence.insertTimeRange(CMTimeRange(start: .zero, duration: min(clip.duration, total - cursor)), of: source, at: cursor)
                cursor = cursor + clip.duration
            }
        }

        // Messages alternate between two track pairs so one can crossfade into the next.
        var videoTracks: [AVMutableCompositionTrack] = [], audioTracks: [AVMutableCompositionTrack] = []
        for _ in 0..<2 {
            if let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) { videoTracks.append(v) }
            if let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) { audioTracks.append(a) }
        }
        var trackIDs: [Int: CMPersistentTrackID] = [:]
        var messageRanges: [ClosedRange<Double>] = []
        var ordinal = 0
        for item in timeline.items where item.kind == .message {
            guard let url = item.url else { continue }
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let slot = ordinal % 2
            ordinal += 1
            let length = min(cm(item.duration), try await asset.load(.duration))
            let range = CMTimeRange(start: .zero, duration: length)
            try videoTracks[slot].insertTimeRange(range, of: source, at: CMTime(seconds: item.start, preferredTimescale: timescale))
            trackIDs[item.index] = videoTracks[slot].trackID
            if let sound = try await asset.loadTracks(withMediaType: .audio).first {
                try audioTracks[slot].insertTimeRange(range, of: sound, at: CMTime(seconds: item.start, preferredTimescale: timescale))
                messageRanges.append(item.start...item.end)
            }
        }

        // Soundtrack: the songs back to back with crossfades, looped or trimmed to fit, ducked under
        // messages, faded out at the end. Placements alternate between two tracks so neighbours overlap.
        var parameters: [AVMutableAudioMixInputParameters] = []
        if !music.isEmpty, timeline.duration > 0 {
            // The asset is kept beside its track: a track doesn't keep its asset alive.
            var songs: [(asset: AVURLAsset, source: AVAssetTrack, length: Double)?] = []
            for url in music {
                let asset = AVURLAsset(url: url)
                if let source = try? await asset.loadTracks(withMediaType: .audio).first,
                   let length = try? await asset.load(.duration).seconds, length.isFinite {
                    songs.append((asset, source, length))
                } else {
                    songs.append(nil)
                }
            }
            let placements = ReelPlaylist.placements(durations: songs.map { $0?.length ?? 0 }, total: timeline.duration)
            var musicTracks: [AVMutableCompositionTrack] = []
            for _ in 0..<2 {
                if let t = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) { musicTracks.append(t) }
            }
            if musicTracks.count == 2 {
                for p in placements {
                    guard let song = songs[p.song] else { continue }
                    try musicTracks[p.slot].insertTimeRange(CMTimeRange(start: .zero, duration: cm(p.length)), of: song.source, at: cm(p.start))
                }
                for slot in 0..<2 {
                    let volume = ReelPlaylist.trackVolume(slot: slot, placements: placements, messageRanges: messageRanges, total: timeline.duration)
                    let params = AVMutableAudioMixInputParameters(track: musicTracks[slot])
                    // A ramp starting at zero sets the level itself; a second setting at the same instant is refused.
                    if (volume.ramps.first?.start ?? 1) > 0 { params.setVolume(volume.initial, at: .zero) }
                    for r in volume.ramps where cm(r.end) > cm(r.start) {
                        params.setVolumeRamp(fromStartVolume: r.from, toEndVolume: r.to, timeRange: CMTimeRange(start: cm(r.start), end: cm(r.end)))
                    }
                    parameters.append(params)
                }
            }
        }
        let audioMix: AVMutableAudioMix? = parameters.isEmpty ? nil : {
            let mix = AVMutableAudioMix()
            mix.inputParameters = parameters
            return mix
        }()

        // What the compositor draws, and when.
        let title = timeline.items.first { $0.kind == .title }
            .flatMap { _ in ReelTitleCard.render(eventName: plan.event.name, date: plan.event.createdAt, theme: theme) }
        let renderItems: [Int: ReelRenderItem] = Dictionary(uniqueKeysWithValues: timeline.items.compactMap { item in
            if item.kind == .message, trackIDs[item.index] == nil { return nil }
            return (item.index, ReelRenderItem(index: item.index, kind: item.kind, url: item.url, start: item.start, duration: item.duration,
                                               trackID: trackIDs[item.index] ?? kCMPersistentTrackID_Invalid, titleImage: item.kind == .title ? title : nil))
        })
        let ui = UIColor(theme.ground)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ground = CIColor(red: r, green: g, blue: b)

        var cuts = timeline.segments().map { cm($0.start) }
        cuts.append(total)
        var instructions: [ReelInstruction] = []
        for (segment, (start, end)) in zip(timeline.segments(), zip(cuts, cuts.dropFirst())) where end > start {
            let items = segment.itemIndices.compactMap { renderItems[$0] }
            guard !items.isEmpty else { continue }
            instructions.append(ReelInstruction(timeRange: CMTimeRange(start: start, end: end), items: items, ground: ground))
        }
        // A skipped (unreadable) message leaves a hole; paint it with the ground so ranges still tile.
        instructions = fillGaps(instructions, total: total, ground: ground)

        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = ReelCompositor.self
        video.renderSize = ReelCompositor.canvas
        video.frameDuration = CMTime(value: 1, timescale: 30)
        video.instructions = instructions
        return Build(composition: composition, video: video, audioMix: audioMix)
    }

    /// Ten seconds of silence.
    private static func makeSilenceClip() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reel-silence-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8000, channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        let frames: AVAudioFrameCount = 80_000
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw ReelError.exportFailed("couldn't prepare the reel") }
        buffer.frameLength = frames
        memset(buffer.int16ChannelData![0], 0, Int(frames) * MemoryLayout<Int16>.size)
        try file.write(from: buffer)
        return url
    }

    /// A one-second, 64×64 black clip.
    private static func makeSpineClip() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reel-spine-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<2 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw ReelError.exportFailed("couldn't prepare the reel") }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 0, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i) * 5, timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw ReelError.exportFailed("couldn't prepare the reel") }
        return url
    }

    private static func fillGaps(_ instructions: [ReelInstruction], total: CMTime, ground: CIColor) -> [ReelInstruction] {
        var result: [ReelInstruction] = []
        var cursor = CMTime.zero
        let blank = ReelRenderItem(index: -1, kind: .title, url: nil, start: 0, duration: 0, trackID: kCMPersistentTrackID_Invalid, titleImage: nil)
        for instruction in instructions {
            if instruction.timeRange.start > cursor {
                result.append(ReelInstruction(timeRange: CMTimeRange(start: cursor, end: instruction.timeRange.start), items: [blank], ground: ground))
            }
            result.append(instruction)
            cursor = instruction.timeRange.end
        }
        if cursor < total {
            result.append(ReelInstruction(timeRange: CMTimeRange(start: cursor, end: total), items: [blank], ground: ground))
        }
        return result
    }

    private static func cm(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
}
