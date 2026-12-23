import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// State holder for the Operator's "Print a photo" flow: picking from Photos or Files,
/// decoding the chosen image, presenting the crop editor, and reporting any notice or error.
@Observable
@MainActor
final class ManualPhotoPrintFlow {
    var pickingPhoto = false
    var pickingFile = false
    var photoItem: PhotosPickerItem?
    var editingImage: UIImage?
    var errorMessage: String?
    var notice: String?
    var isLoadingImage = false

    func chooseFromPhotos() {
        notice = nil
        pickingPhoto = true
    }

    func chooseFromFiles() {
        notice = nil
        pickingFile = true
    }

    func loadPickedPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        photoItem = nil
        isLoadingImage = true
        Task {
            defer { isLoadingImage = false }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                errorMessage = ManualPhotoPrint.Error.unreadableImage.localizedDescription
                return
            }
            await openEditor(for: data)
        }
    }

    func loadPickedFile(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            // User cancellation shouldn't show an error alert.
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
            errorMessage = error.localizedDescription
        case .success(let url):
            isLoadingImage = true
            Task {
                defer { isLoadingImage = false }
                let data: Data? = await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }.value
                guard let data else {
                    errorMessage = ManualPhotoPrint.Error.unreadableImage.localizedDescription
                    return
                }
                await openEditor(for: data)
            }
        }
    }

    func openEditor(for image: UIImage) {
        notice = nil
        editingImage = ManualPhotoPrint.flattenUpright(image)
    }

    private func openEditor(for data: Data) async {
        let decoded = await Task.detached(priority: .userInitiated) {
            ManualPhotoPrint.normalizedImage(from: data)
        }.value
        guard let decoded else {
            errorMessage = ManualPhotoPrint.Error.unreadableImage.localizedDescription
            return
        }
        editingImage = decoded
    }
}

/// Reusable button/menu that pops up the "Photos" / "Files" source chooser for manual photo printing.
struct ManualPhotoPrintMenu: View {
    @Environment(KioskRouter.self) private var router
    let flow: ManualPhotoPrintFlow
    var identifier: String = "printManualPhoto"

    var body: some View {
        Menu {
            Button {
                router.noteActivity()
                flow.chooseFromPhotos()
            } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle")
            }
            .accessibilityIdentifier("\(identifier).photos")

            Button {
                router.noteActivity()
                flow.chooseFromFiles()
            } label: {
                Label("Files", systemImage: "folder")
            }
            .accessibilityIdentifier("\(identifier).files")
        } label: {
            HStack(spacing: 10) {
                Label("Print a photo…", systemImage: "photo.badge.plus")
                Spacer()
                if flow.isLoadingImage {
                    ProgressView()
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(flow.isLoadingImage)
        .accessibilityIdentifier(identifier)
    }
}

extension View {
    /// Attaches the Photos picker, Files importer, idle holds, error alert and crop editor cover
    /// for a `ManualPhotoPrintFlow`. Attach outside any `List` or `Form`.
    func manualPhotoPrintHost(_ flow: ManualPhotoPrintFlow, onQueued: ((String) -> Void)? = nil) -> some View {
        modifier(ManualPhotoPrintHost(flow: flow, onQueued: onQueued))
    }
}

private struct ManualPhotoPrintHost: ViewModifier {
    @Environment(AppEnvironment.self) private var env
    @Environment(KioskRouter.self) private var router
    @Bindable var flow: ManualPhotoPrintFlow
    let onQueued: ((String) -> Void)?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $flow.pickingPhoto, selection: $flow.photoItem, matching: .images)
            .onChange(of: flow.photoItem) { _, item in
                flow.loadPickedPhoto(item)
            }
            .fileImporter(isPresented: $flow.pickingFile, allowedContentTypes: [.image]) { result in
                flow.loadPickedFile(result)
            }
            .fullScreenCover(isPresented: Binding(
                get: { flow.editingImage != nil },
                set: { if !$0 { flow.editingImage = nil } }
            )) {
                if let image = flow.editingImage {
                    ManualPhotoCropView(
                        initialImage: image,
                        availableSizes: env.printer.availablePaperSizes
                    ) { message in
                        flow.editingImage = nil
                        flow.notice = message
                        onQueued?(message)
                    } onCancel: {
                        flow.editingImage = nil
                    }
                }
            }
            .alert("Couldn't open photo", isPresented: Binding(
                get: { flow.errorMessage != nil },
                set: { if !$0 { flow.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(flow.errorMessage ?? "")
            }
            .operatorIdleHold(flow.pickingPhoto)
            .operatorIdleHold(flow.pickingFile)
            .operatorIdleHold(flow.editingImage != nil)
            .operatorIdleHold(flow.errorMessage != nil)
    }
}

// MARK: - Crop Editor

/// Full-screen crop & resize editor for printing a photo from Photos or Files.
/// Shows the whole photo behind a dimmed dark-gray overlay outside the print frame, supports pinch
/// to zoom, drag to pan, double-tap to zoom/reset, Fit/Fill, Portrait/Landscape, copies, and any
/// paper size broadcast by the current printer.
struct ManualPhotoCropView: View {
    @Environment(AppEnvironment.self) private var env
    @Environment(KioskRouter.self) private var router

    let initialImage: UIImage
    let availableSizes: [PrintPaperSize]
    let onPrinted: (String) -> Void
    let onCancel: () -> Void

    @State private var image: UIImage
    @State private var selectedSize: PrintPaperSize
    @State private var orientation: ManualPhotoOrientation
    @State private var scale: CGFloat = 1.0
    @State private var normalizedOffset: CGSize = .zero
    @State private var copies: Int = 1
    @State private var printing = false
    @State private var errorMessage: String?

    // Replace photo directly inside the editor.
    @State private var pickingPhoto = false
    @State private var pickingFile = false
    @State private var photoItem: PhotosPickerItem?

    init(initialImage: UIImage, availableSizes: [PrintPaperSize],
         onPrinted: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        let upright = ManualPhotoPrint.flattenUpright(initialImage)
        let sizes = availableSizes.isEmpty ? [.fourBySix] : availableSizes
        self.initialImage = upright
        self.availableSizes = sizes
        self.onPrinted = onPrinted
        self.onCancel = onCancel
        _image = State(initialValue: upright)
        _selectedSize = State(initialValue: sizes[0])
        _orientation = State(initialValue: ManualPhotoOrientation.matching(upright.size))
    }

    /// Reference frame aspect for computing fitScale outside GeometryReader.
    private var referenceFrameSize: CGSize {
        orientation.pixelSize(for: selectedSize)
    }

    private var fitScale: CGFloat {
        ManualPhotoCropMath.fitScale(imageSize: image.size, frameSize: referenceFrameSize)
    }

    private var isAtFit: Bool {
        abs(scale - fitScale) < 0.01 && fitScale < 0.995
    }

    private var isModified: Bool {
        abs(scale - 1.0) > 0.005
            || abs(normalizedOffset.width) > 0.002
            || abs(normalizedOffset.height) > 0.002
    }

    private var showsReadyDots: Bool {
        let readyCount = availableSizes.filter(\.isReady).count
        return readyCount > 0 && readyCount < availableSizes.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ManualPhotoCropCanvas(
                    image: image,
                    paperSize: selectedSize,
                    orientation: orientation,
                    scale: $scale,
                    normalizedOffset: $normalizedOffset,
                    onActivity: { router.noteActivity() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                controlsPanel
            }
            .background(Color(white: 0.07))
            .navigationTitle("Print photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(white: 0.1), for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        router.noteActivity()
                        onCancel()
                    }
                    .disabled(printing)
                    .accessibilityIdentifier("manualPrintCancel")
                }
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            router.noteActivity()
                            pickingPhoto = true
                        } label: {
                            Label("Photo Library", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            router.noteActivity()
                            pickingFile = true
                        } label: {
                            Label("Files", systemImage: "folder")
                        }
                    } label: {
                        Label("Change photo", systemImage: "photo.badge.arrow.down")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(printing)
                    .accessibilityLabel("Change photo")
                    .accessibilityIdentifier("manualPrintChangePhoto")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await enqueuePrint() }
                    } label: {
                        if printing {
                            ProgressView().tint(SnapSpotBrand.inkOnCoral)
                        } else {
                            Text(copies == 1 ? "Print" : "Print (\(copies))")
                                .fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(SnapSpotBrand.flashCoral)
                    .foregroundStyle(SnapSpotBrand.inkOnCoral)
                    .disabled(printing)
                    .accessibilityIdentifier("manualPrintSubmit")
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(SnapSpotBrand.flashCoral)
        .photosPicker(isPresented: $pickingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    errorMessage = ManualPhotoPrint.Error.unreadableImage.localizedDescription
                    return
                }
                await replaceImage(with: data)
            }
        }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
            switch result {
            case .failure(let error):
                let ns = error as NSError
                if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return }
                errorMessage = error.localizedDescription
            case .success(let url):
                Task {
                    let data: Data? = await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try? Data(contentsOf: url)
                    }.value
                    guard let data else {
                        errorMessage = ManualPhotoPrint.Error.unreadableImage.localizedDescription
                        return
                    }
                    await replaceImage(with: data)
                }
            }
        }
        .alert("Couldn't print photo", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .onChange(of: selectedSize) { _, _ in
            router.noteActivity()
            clampTransform()
        }
        .onChange(of: orientation) { _, _ in
            router.noteActivity()
            clampTransform()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.ManualPhotoPrint")
    }

    // MARK: - Controls Panel

    private var controlsPanel: some View {
        VStack(spacing: 12) {
            paperSizeRow
            framingAndZoomRow
            copiesAndStatusRow
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(white: 0.11))
        .overlay(alignment: .top) {
            Divider().overlay(Color.white.opacity(0.12))
        }
    }

    @ViewBuilder
    private var paperSizeRow: some View {
        if availableSizes.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(availableSizes) { size in
                        let chosen = size.id == selectedSize.id
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedSize = size
                                scale = 1.0
                                normalizedOffset = .zero
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if showsReadyDots, size.isReady {
                                    Circle()
                                        .fill(chosen ? SnapSpotBrand.inkOnCoral : Color.green)
                                        .frame(width: 6, height: 6)
                                }
                                Text(size.displayName)
                                    .font(.subheadline.weight(.semibold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                Capsule().fill(chosen ? SnapSpotBrand.flashCoral : Color.white.opacity(0.12))
                            )
                            .foregroundStyle(chosen ? SnapSpotBrand.inkOnCoral : Color.white)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityIdentifier("manualPrintSize.\(size.id)")
                    }
                }
                .padding(.vertical, 2)
            }
            .accessibilityIdentifier("manualPrintSizePicker")
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Print size: \(selectedSize.displayName)")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("manualPrintSingleSize")
                Spacer()
                Text(selectedSize.isSquare ? "Square" : orientation.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var framingAndZoomRow: some View {
        HStack(spacing: 10) {
            if !selectedSize.isSquare {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        orientation = orientation.toggled
                        scale = 1.0
                        normalizedOffset = .zero
                    }
                } label: {
                    Label(orientation.displayName,
                          systemImage: orientation == .portrait ? "rectangle.portrait" : "rectangle")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .accessibilityIdentifier("manualPrintOrientation")
            }

            if fitScale < 0.995 {
                Button {
                    router.noteActivity()
                    withAnimation(.snappy(duration: 0.2)) {
                        scale = isAtFit ? 1.0 : fitScale
                        normalizedOffset = .zero
                    }
                } label: {
                    Label(isAtFit ? "Fill" : "Fit",
                          systemImage: isAtFit ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .accessibilityIdentifier("manualPrintFitFill")
            }

            HStack(spacing: 6) {
                Image(systemName: "minus.magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { Double(scale) },
                        set: { newValue in
                            router.noteActivity()
                            let s = CGFloat(newValue)
                            scale = ManualPhotoCropMath.clampedScale(s, imageSize: image.size, frameSize: referenceFrameSize)
                            normalizedOffset = ManualPhotoCropMath.clampedOffset(normalizedOffset, imageSize: image.size,
                                                                                 frameSize: referenceFrameSize, scale: scale)
                        }
                    ),
                    in: Double(fitScale)...Double(ManualPhotoCropMath.maxScale)
                )
                .tint(SnapSpotBrand.flashCoral)
                .accessibilityLabel("Zoom")
                .accessibilityIdentifier("manualPrintZoomSlider")
                Image(systemName: "plus.magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(minWidth: 100)

            Button {
                router.noteActivity()
                withAnimation(.snappy(duration: 0.2)) {
                    scale = 1.0
                    normalizedOffset = .zero
                }
            } label: {
                Text("Reset")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isModified ? SnapSpotBrand.flashCoral : Color.white.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!isModified)
            .accessibilityIdentifier("manualPrintReset")
        }
    }

    private var copiesAndStatusRow: some View {
        HStack(spacing: 12) {
            if let note = printerNote {
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .accessibilityIdentifier("manualPrintPrinterNote")
            } else {
                Text("Pinch to zoom · Drag to position")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                Button {
                    router.noteActivity()
                    copies = max(1, copies - 1)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(copies > 1 ? Color.white : Color.white.opacity(0.3))
                }
                .buttonStyle(.plain)
                .disabled(copies <= 1)
                .accessibilityLabel("Fewer copies")
                .accessibilityIdentifier("manualPrintCopiesMinus")

                Text("\(copies) \(copies == 1 ? "copy" : "copies")")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 68)
                    .accessibilityIdentifier("manualPrintCopiesValue")

                Button {
                    router.noteActivity()
                    copies = min(20, copies + 1)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(copies < 20 ? Color.white : Color.white.opacity(0.3))
                }
                .buttonStyle(.plain)
                .disabled(copies >= 20)
                .accessibilityLabel("More copies")
                .accessibilityIdentifier("manualPrintCopiesPlus")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.1)))
        }
    }

    private var printerNote: String? {
        if !env.printer.isConfigured {
            return "No printer set — it will queue until one is connected."
        }
        if env.printQueue.isPaused {
            return "Print Queue is paused — it will wait until resumed."
        }
        if env.printer.status != .ready {
            return "Printer is \(env.printer.status.displayName.lowercased()) — it will print once ready."
        }
        return nil
    }

    // MARK: - Actions

    private func clampTransform() {
        let frame = referenceFrameSize
        scale = ManualPhotoCropMath.clampedScale(scale, imageSize: image.size, frameSize: frame)
        normalizedOffset = ManualPhotoCropMath.clampedOffset(normalizedOffset, imageSize: image.size,
                                                             frameSize: frame, scale: scale)
    }

    private func replaceImage(with data: Data) async {
        let decoded = await Task.detached(priority: .userInitiated) {
            ManualPhotoPrint.normalizedImage(from: data)
        }.value
        guard let decoded else {
            errorMessage = ManualPhotoPrint.Error.unreadableImage.localizedDescription
            return
        }
        image = decoded
        orientation = ManualPhotoOrientation.matching(decoded.size)
        scale = 1.0
        normalizedOffset = .zero
        router.noteActivity()
    }

    private func enqueuePrint() async {
        router.noteActivity()
        printing = true
        defer { printing = false }
        let sourceImage = image
        let size = selectedSize
        let orient = orientation
        let currentScale = scale
        let currentOffset = normalizedOffset
        let count = copies

        let jpeg = await Task.detached(priority: .userInitiated) {
            ManualPhotoPrint.renderJPEG(
                image: sourceImage,
                paperSize: size,
                orientation: orient,
                scale: currentScale,
                normalizedOffset: currentOffset
            )
        }.value
        guard let jpeg else {
            errorMessage = ManualPhotoPrint.Error.renderFailed.localizedDescription
            return
        }
        do {
            _ = try ManualPhotoPrint.saveAndEnqueue(
                jpeg: jpeg,
                paperSize: size,
                copies: count,
                rootURL: env.store.rootURL,
                printQueue: env.printQueue
            )
            let noun = count == 1 ? "copy" : "copies"
            let message = "Sent \(count) \(noun) (\(size.displayName)) to the Print Queue."
            onPrinted(message)
        } catch {
            errorMessage = "Couldn't queue the Print: \(error.localizedDescription)"
        }
    }
}

// MARK: - Interactive Crop Canvas

private struct ManualPhotoCropCanvas: View {
    let image: UIImage
    let paperSize: PrintPaperSize
    let orientation: ManualPhotoOrientation
    @Binding var scale: CGFloat
    @Binding var normalizedOffset: CGSize
    let onActivity: () -> Void

    @State private var gestureScale: CGFloat = 1.0
    @State private var gestureDrag: CGSize = .zero
    @State private var isDragging = false
    @State private var isPinching = false

    private var isGesturing: Bool { isDragging || isPinching }

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = min(geo.size.width, geo.size.height) < 360 ? 20 : 36
            let frameSize = ManualPhotoCropMath.frameSize(in: geo.size, paperSize: paperSize,
                                                          orientation: orientation, inset: inset)
            let frameOrigin = CGPoint(x: (geo.size.width - frameSize.width) / 2,
                                      y: (geo.size.height - frameSize.height) / 2)
            let frameRect = CGRect(origin: frameOrigin, size: frameSize)

            let liveScale = ManualPhotoCropMath.clampedScale(
                scale * gestureScale, imageSize: image.size, frameSize: frameSize
            )
            let liveNormalizedOffset = CGSize(
                width: normalizedOffset.width + (frameSize.width > 0 ? gestureDrag.width / frameSize.width : 0),
                height: normalizedOffset.height + (frameSize.height > 0 ? gestureDrag.height / frameSize.height : 0)
            )
            let imageRectInFrame = ManualPhotoCropMath.imageRect(
                imageSize: image.size, frameSize: frameSize,
                scale: liveScale, normalizedOffset: liveNormalizedOffset
            )

            ZStack(alignment: .topLeading) {
                Color(white: 0.07)

                // White print paper strictly inside the crop frame (visible when zoomed out to Fit).
                Rectangle()
                    .fill(Color.white)
                    .frame(width: frameSize.width, height: frameSize.height)
                    .position(x: frameRect.midX, y: frameRect.midY)

                // The full photo, extending past the crop frame into the dimmed surround.
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: imageRectInFrame.width, height: imageRectInFrame.height)
                    .position(
                        x: frameOrigin.x + imageRectInFrame.midX,
                        y: frameOrigin.y + imageRectInFrame.midY
                    )

                // Darker gray translucent surround outside the print frame.
                CropDimOverlay(frameRect: frameRect)
                    .fill(Color(white: 0.08, opacity: 0.68), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)

                // Crisp white crop frame border, corner brackets and rule-of-thirds grid while adjusting.
                CropFrameChrome(frameRect: frameRect, showGrid: isGesturing)
                    .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDragging = true
                            gestureDrag = value.translation
                        }
                        .onEnded { value in
                            let dx = frameSize.width > 0 ? value.translation.width / frameSize.width : 0
                            let dy = frameSize.height > 0 ? value.translation.height / frameSize.height : 0
                            let combined = CGSize(width: normalizedOffset.width + dx,
                                                  height: normalizedOffset.height + dy)
                            let activeScale = ManualPhotoCropMath.clampedScale(
                                scale * gestureScale, imageSize: image.size, frameSize: frameSize
                            )
                            normalizedOffset = ManualPhotoCropMath.clampedOffset(
                                combined, imageSize: image.size, frameSize: frameSize, scale: activeScale
                            )
                            gestureDrag = .zero
                            isDragging = false
                            onActivity()
                        },
                    MagnifyGesture()
                        .onChanged { value in
                            isPinching = true
                            gestureScale = value.magnification
                        }
                        .onEnded { value in
                            let nextScale = ManualPhotoCropMath.clampedScale(
                                scale * value.magnification, imageSize: image.size, frameSize: frameSize
                            )
                            scale = nextScale
                            normalizedOffset = ManualPhotoCropMath.clampedOffset(
                                normalizedOffset, imageSize: image.size, frameSize: frameSize, scale: nextScale
                            )
                            gestureScale = 1.0
                            isPinching = false
                            onActivity()
                        }
                )
            )
            .onTapGesture(count: 2) {
                onActivity()
                withAnimation(.snappy(duration: 0.22)) {
                    if abs(scale - 1.0) > 0.05 {
                        scale = 1.0
                        normalizedOffset = .zero
                    } else {
                        scale = 2.0
                        normalizedOffset = ManualPhotoCropMath.clampedOffset(
                            normalizedOffset, imageSize: image.size, frameSize: frameSize, scale: 2.0
                        )
                    }
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Crop frame for \(paperSize.displayName) \(orientation.displayName)")
            .accessibilityValue("\(Int((scale * 100).rounded()))%")
            .accessibilityHint("Pinch to zoom, drag to pan, double tap to toggle zoom")
            .accessibilityIdentifier("manualPrintCropCanvas")
        }
    }
}

/// Even-odd filled shape covering everything outside `frameRect`.
private struct CropDimOverlay: Shape {
    let frameRect: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        path.addRect(frameRect)
        return path
    }
}

/// White border, corner brackets and rule-of-thirds guides for the crop frame.
private struct CropFrameChrome: View {
    let frameRect: CGRect
    let showGrid: Bool

    var body: some View {
        Canvas { ctx, _ in
            // Outer border.
            ctx.stroke(Path(frameRect), with: .color(.white.opacity(0.95)), lineWidth: 1.5)

            // Rule-of-thirds grid while pinching or dragging.
            if showGrid {
                var grid = Path()
                for i in 1...2 {
                    let x = frameRect.minX + frameRect.width * CGFloat(i) / 3
                    let y = frameRect.minY + frameRect.height * CGFloat(i) / 3
                    grid.move(to: CGPoint(x: x, y: frameRect.minY))
                    grid.addLine(to: CGPoint(x: x, y: frameRect.maxY))
                    grid.move(to: CGPoint(x: frameRect.minX, y: y))
                    grid.addLine(to: CGPoint(x: frameRect.maxX, y: y))
                }
                ctx.stroke(grid, with: .color(.white.opacity(0.35)), lineWidth: 0.75)
            }

            // Crisp corner brackets.
            let arm = min(22, min(frameRect.width, frameRect.height) * 0.14)
            var corners = Path()
            let minX = frameRect.minX, maxX = frameRect.maxX
            let minY = frameRect.minY, maxY = frameRect.maxY
            // Top-left
            corners.move(to: CGPoint(x: minX, y: minY + arm))
            corners.addLine(to: CGPoint(x: minX, y: minY))
            corners.addLine(to: CGPoint(x: minX + arm, y: minY))
            // Top-right
            corners.move(to: CGPoint(x: maxX - arm, y: minY))
            corners.addLine(to: CGPoint(x: maxX, y: minY))
            corners.addLine(to: CGPoint(x: maxX, y: minY + arm))
            // Bottom-left
            corners.move(to: CGPoint(x: minX, y: maxY - arm))
            corners.addLine(to: CGPoint(x: minX, y: maxY))
            corners.addLine(to: CGPoint(x: minX + arm, y: maxY))
            // Bottom-right
            corners.move(to: CGPoint(x: maxX - arm, y: maxY))
            corners.addLine(to: CGPoint(x: maxX, y: maxY))
            corners.addLine(to: CGPoint(x: maxX, y: maxY - arm))

            ctx.stroke(corners, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .square))
        }
        .animation(.easeInOut(duration: 0.15), value: showGrid)
    }
}
