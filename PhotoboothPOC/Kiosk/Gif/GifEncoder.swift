import ImageIO
import UniformTypeIdentifiers

enum GifEncoder {
    static func sequence(_ frames: [CGImage], style: GifStyle) -> [CGImage] {
        guard style == .boomerang, frames.count > 2 else { return frames }
        return frames + frames.dropFirst().dropLast().reversed()
    }

    static func encode(_ frames: [CGImage], style: GifStyle) -> Data? {
        let sequence = sequence(frames, style: style)
        guard !sequence.isEmpty else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, sequence.count, nil) else { return nil }
        // ImageIO's GIF writer has no palette-size or dithering option (lossy quality is ignored).
        // Its one lever is the global colour map: without it each Stop-motion pose gets its own
        // 256-colour palette. Boomerang keeps the default, as its many
        // frames would cost a lot more file for it.
        var gif: [CFString: Any] = [kCGImagePropertyGIFLoopCount: 0]
        if style == .stopMotion { gif[kCGImagePropertyGIFHasGlobalColorMap] = false }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: gif] as CFDictionary)
        let delay = style == .stopMotion ? 0.5 : 1.0 / 12.0
        let properties = [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFDelayTime: delay,
            kCGImagePropertyGIFUnclampedDelayTime: delay,
        ]] as CFDictionary
        for frame in sequence { CGImageDestinationAddImage(destination, frame, properties) }
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
