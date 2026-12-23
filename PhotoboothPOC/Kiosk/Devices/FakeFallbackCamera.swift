import Observation
import SwiftUI

/// A simulator stand-in for the front camera: party-scene Shots, a fake preview, and an availability knob.
@Observable
@MainActor
final class FakeFallbackCamera: FallbackCamera {
    private(set) var connection: CameraConnection = .gone
    let displayName: String? = "Front camera"
    let batteryPercent: Int? = nil
    let cardShotsRemaining: Int? = nil
    let isOverheating = false
    let dialMode: DialMode? = nil
    let savesToCard: Bool? = nil
    let isFallbackCamera = true

    /// Knob: activating leaves the camera unavailable.
    @ObservationIgnored var isAvailable = true
    @ObservationIgnored var shotSize = CGSize(width: 4032, height: 3024)
    @ObservationIgnored private let preview: FakePreviewSource = {
        let source = FakePreviewSource()
        source.framingOverride = .frontCamera
        return source
    }()
    private(set) var shotsTaken = 0
    private(set) var activations = 0
    private(set) var isInterrupted = false

    func activate() async {
        activations += 1
        guard !isInterrupted else { return }
        connection = isAvailable ? .connected : .gone
    }

    /// The front camera stops with a runtime error; the next `activate()` restarts it.
    func simulateError() { connection = .gone }

    /// The system pauses the front camera until `simulateInterruptionEnded()`.
    func simulateInterruption() {
        isInterrupted = true
        connection = .gone
    }

    func simulateInterruptionEnded() {
        isInterrupted = false
        connection = isAvailable ? .connected : .gone
    }

    func deactivate() {
        isInterrupted = false
        connection = .gone
    }

    func takeShot() async throws -> Shot {
        guard connection == .connected else { throw KioskError.cameraUnavailable }
        shotsTaken += 1
        // Upright Shots in an upright booth, like the real front camera's.
        let variant = shotsTaken, size = Self.isUpright ? CGSize(width: shotSize.height, height: shotSize.width) : shotSize
        let data = await Task.detached { PartyScene.shotJPEG(size: size, variant: variant) }.value
        return Shot(imageData: data)
    }

    private static var isUpright: Bool {
        guard !KioskLaunch.isHostingUnitTests else { return false }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return scene?.effectiveGeometry.interfaceOrientation.isPortrait == true
    }

    func apply(_ profile: CameraProfile) async {}

    func makePreviewView() -> AnyView { preview.makeView() }
}
