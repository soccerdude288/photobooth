import SwiftUI

/// This booth → Camera: the Main Camera's and Capture Card's health, which camera takes the Shots, where
/// the camera sits and the shutter timing. The Event still keeps its `cameraProfile`, but nothing applies
/// it yet, so it isn't shown.
struct CameraView: View {
    @Environment(AppEnvironment.self) private var env
    @AppStorage(CameraPlacement.defaultsKey) private var placement = CameraPlacement.above
    @AppStorage(ShutterTiming.key) private var shutterLeadMs = ShutterTiming.defaultMilliseconds
    @AppStorage(ShutterTiming.releaseDelayKey) private var shutterReleaseDelayMs = ShutterTiming.defaultReleaseDelayMilliseconds
    @State private var testShot: ShutterTestShot?

    var body: some View {
        let health = env.deviceHealth
        Form {
            Section {
                if let switching = env.switchingCamera { CameraModePicker(switching: switching) }
                MainCameraRows(health: health)
                if let focus = env.sonyCamera?.focusModeName {
                    DetailRow("Focus mode", value: focus)
                    if focus != "AF-C" {
                        Text("Set the camera to AF-C (Focus Mode, and Pre-AF on) so focus follows guests as they move. In \(focus) it locks when each Shot or GIF starts focusing.")
                            .font(.footnote)
                            .foregroundStyle(.yellow)
                    }
                }
            } header: {
                Text("Main Camera")
            } footer: {
                Text("Exposure is set on the camera itself (dial, ISO, shutter and aperture).")
            }
            Section("Capture Card") { CaptureCardRows(health: health) }

            Section {
                Picker("Camera position", selection: $placement) {
                    ForEach(CameraPlacement.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("cameraPlacementPicker")
                HStack(spacing: 12) {
                    Image(systemName: placement.arrowSymbol).font(.title2.bold())
                    Text("Guests will see \u{201C}\(placement.lookCopy)\u{201D} with this arrow.")
                }
            } header: {
                Text("Camera position")
            } footer: {
                Text("Where the camera is relative to this device. This is how the booth is mounted, so it applies to every Event.")
            }

            Section {
                VStack(alignment: .leading) {
                    LabeledContent("Lead", value: "\(shutterLeadMs) ms")
                    Slider(value: Binding(get: { Double(shutterLeadMs) }, set: { shutterLeadMs = ShutterTiming.clamp(Int($0)) }),
                           in: Double(ShutterTiming.range.lowerBound)...Double(ShutterTiming.range.upperBound),
                           step: Double(ShutterTiming.step))
                        .accessibilityIdentifier("shutterLeadSlider")
                        .accessibilityValue("\(shutterLeadMs) ms")
                    Text("Measured on the A7 III: about \(ShutterTiming.defaultMilliseconds) ms.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("shutterLeadMeasured")
                }
                VStack(alignment: .leading) {
                    LabeledContent("Release delay", value: "\(shutterReleaseDelayMs) ms")
                    Slider(value: Binding(get: { Double(shutterReleaseDelayMs) },
                                          set: { shutterReleaseDelayMs = ShutterTiming.clampReleaseDelay(Int($0)) }),
                           in: Double(ShutterTiming.releaseDelayRange.lowerBound)...Double(ShutterTiming.releaseDelayRange.upperBound),
                           step: Double(ShutterTiming.releaseDelayStep))
                        .accessibilityIdentifier("shutterReleaseDelaySlider")
                        .accessibilityValue("\(shutterReleaseDelayMs) ms")
                    Text("The flash shows this long after the camera presses its shutter.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("shutterReleaseDelayExplanation")
                }
                // Removing the stored values (rather than writing the defaults) lets a later default reach this booth.
                Button("Reset to defaults (\(ShutterTiming.defaultMilliseconds) ms, \(ShutterTiming.defaultReleaseDelayMilliseconds) ms)") {
                    ShutterTiming.reset()
                    ShutterTiming.resetReleaseDelay()
                }
                .disabled(shutterLeadMs == ShutterTiming.defaultMilliseconds
                          && shutterReleaseDelayMs == ShutterTiming.defaultReleaseDelayMilliseconds)
                .accessibilityIdentifier("shutterTimingReset")
                Button("Test shot") { runTestShot() }
                    .disabled(testShot?.isRunning == true || env.camera.connection != .connected)
                    .accessibilityIdentifier("shutterTestShot")
                if let testShot { ShutterTestResult(testShot: testShot) }
            } header: {
                Text("Shutter timing")
            } footer: {
                Text("Lead: how long before \u{201C}0\u{201D} the Shot is started, so the flash lands near the end of the countdown. Release delay: if the flash shows before the photo is taken, raise it; after, lower it. Test shot runs a 3-2-1 countdown and shows the photo; changes apply to the next guest Shot.")
            }
        }
        .navigationTitle("Camera")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.OperatorCamera")
        .onDisappear { testShot?.cancel() }
    }

    private func runTestShot() {
        let shot = ShutterTestShot(camera: env.camera)
        // Kit runs keep the Shutter Test's S2 and flash (`SessionFlow.kitTimings`).
        if KioskLaunch.hardwareTest {
            let flow = env.flow
            shot.onFlash = { flow.noteShutterTest(pressed: $0, flashAfterFire: $1, releaseDelay: $2, flashFromZero: $3) }
        }
        testShot = shot
        shot.start()
    }
}

/// The countdown digit, then the photo the test shot produced.
private struct ShutterTestResult: View {
    let testShot: ShutterTestShot

    var body: some View {
        Group {
            switch testShot.phase {
            case .idle: EmptyView()
            case .countdown(let remaining):
                Text("\(remaining)").font(.system(size: 72, weight: .heavy)).frame(maxWidth: .infinity)
            case .flash:
                Text("Shot!").font(.largeTitle.bold()).frame(maxWidth: .infinity)
            case .developing:
                ProgressView("Waiting for the photo\u{2026}").frame(maxWidth: .infinity)
            case .failed:
                Text("The shot failed. Check the camera and try again.").foregroundStyle(.red)
            case .done:
                if let data = testShot.photo, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("shutterTestPhoto")
                }
            }
        }
    }
}
