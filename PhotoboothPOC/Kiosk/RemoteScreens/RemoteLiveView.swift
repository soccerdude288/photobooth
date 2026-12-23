import SwiftUI

/// The Remote's Live screen: the camera's picture or the booth's guest screen, and
/// Take a photo. Frames flow only while this screen is on the phone and the app is in front.
struct RemoteLiveView: View {
    @State private var model: RemoteLiveModel
    /// The booth's latest snapshot: what it's doing, and why Take a photo would be refused.
    let snapshot: BoothSnapshot?
    let connected: Bool
    @Environment(\.scenePhase) private var scenePhase

    init(source: any RemoteGallerySource, snapshot: BoothSnapshot?, connected: Bool) {
        _model = State(initialValue: RemoteLiveModel(source: source))
        self.snapshot = snapshot
        self.connected = connected
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 16) {
            Picker("Show", selection: $model.feed) {
                Text("Camera").tag(RemoteLiveFeed.camera)
                Text("Guest screen").tag(RemoteLiveFeed.screen)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("remoteLiveFeed")

            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let snapshot {
                Text(nowLine(snapshot))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("remoteLiveNow")
            }
            takePhotoButton
        }
        .padding()
        .navigationTitle("Live")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if scenePhase == .active { model.start() } }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.start() } else { model.stop() }
        }
    }

    @ViewBuilder
    private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color.black)
            if let image = model.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else if let message = model.message {
                Label(message, systemImage: "video.slash")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            } else {
                ProgressView()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("remoteLivePicture")
        // "frame" once a picture shows, for UI tests.
        .accessibilityValue(model.image == nil ? (model.message ?? "waiting") : "frame")
    }

    private var takePhotoButton: some View {
        let blocker = connected ? snapshot?.sessionBlocker?.message : RemoteDashboard.notConnected
        return VStack(spacing: 6) {
            Button {
                Task { await model.takePhoto() }
            } label: {
                Label("Take a photo", systemImage: "camera.shutter.button")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .disabled(blocker != nil || model.isTakingPhoto)
            .accessibilityIdentifier("remoteTakePhoto")
            if let outcome = model.outcome {
                Text(outcome.text)
                    .font(.footnote)
                    .accessibilityIdentifier("remoteTakePhotoResult")
                    .accessibilityValue(outcome.value)
            } else {
                Text(blocker ?? "A single photo after a \(RemoteLive.takePhotoCountdown)-second countdown at the booth, saved and printed like any Single.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func nowLine(_ snapshot: BoothSnapshot) -> String {
        RemoteDashboard.now(snapshot)
    }
}
