import ImageCaptureCore
import UIKit

/// Drives a Sony body in "PC Remote" USB mode through ImageCaptureCore's PTP pass-through.
/// The command sequence follows libgphoto2's Sony implementation (camlibs/ptp2/library.c).
///
/// Every PTP command goes through one loop (`runSession`) so there is never more than one
/// command in flight: live-view frames are fetched back to back, and a capture request is
/// handled between frames.
@MainActor
final class CameraController: NSObject, ObservableObject {
    struct LogLine: Identifiable {
        let id = UUID()
        let time = Date()
        let text: String
    }

    @Published private(set) var status = "Looking for a camera…"
    @Published private(set) var cameraName: String?
    @Published private(set) var liveView: UIImage?
    @Published private(set) var lastPhoto: UIImage?
    @Published private(set) var lastPhotoData: Data?
    /// The last Shot's PTP ObjectInfo reply (carries its card filename).
    @Published private(set) var lastPhotoInfo: Data?
    /// The latest GetAllDevicePropData reply (battery, dial mode, save destination…).
    @Published private(set) var lastProps: Data?
    @Published private(set) var isReady = false
    @Published private(set) var isCapturing = false
    @Published private(set) var fps: Double = 0
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var saveStatus: String?
    @Published private(set) var photoCount = 0

    /// Set while another preview source (the HDMI feed) is on screen, to stop polling USB live view.
    var liveViewPaused = false

    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var sessionTask: Task<Void, Never>?
    private var readyFallback: Task<Void, Never>?
    private var captureRequested = false
    private var captureSavesToPhotos = true
    private var handshakeDoneAt = Date.distantPast

    /// Whether `outData` must be a full PTP data container rather than the bare payload.
    /// ImageCaptureCore does not document this; it is probed during the handshake.
    private var wrapDataOut = false
    private var dataOutModeConfirmed = false

    private var objectAddedHandle: UInt32?
    private var objectAddedAt: Date?

    /// The shutter half-press is held ahead of a Shot (`beginFocus()`), so AF (AF-C tracks) runs
    /// through the countdown and the full-press fires without a focus wait.
    @Published private(set) var isFocusHeld = false
    /// The body's focus mode (`PTP.Prop.focusMode`), read at connect and at each half-press.
    @Published private(set) var focusMode: UInt64?
    /// When the last full-press (S2) PTP command was sent (monotonic).
    @Published private(set) var shutterPressedAt: ContinuousClock.Instant?
    /// AF-C keeps tracking while the half-press is held; other modes lock focus at the press.
    var focusTracksWhileHeld: Bool { focusMode == 0x8004 }
    private var refocusRequested = false
    /// A pending half-press (true) or release (false), applied by the command loop.
    private var focusChange: Bool?
    private var focusHeldSince: Date?
    /// A half-press held longer than this without a Shot is released.
    private let focusHoldLimit: TimeInterval = 20

    // Probe instrumentation (see Probe.swift).
    /// Called with each USB live-view frame's brightness and arrival time, for the latency probe.
    var onLiveViewFrame: ((Double, CFTimeInterval) -> Void)?
    /// Called with each USB live-view frame while set (GIF mode without a Capture Card).
    var onLiveViewImage: ((UIImage, CFTimeInterval) -> Void)?
    private var deviceAddedAt: CFTimeInterval?
    private var lastCommandAt: CFTimeInterval?
    private var probeShotPending = false

    private func sinceAdded() -> String {
        deviceAddedAt.map { String(format: "+%.0f ms after device added", (CACurrentMediaTime() - $0) * 1000) } ?? ""
    }
    private var lastResponseCode: UInt16 = 0
    private var framesThisSecond = 0
    private var fpsWindowStart = Date()

    // MARK: - Lifecycle

    /// Call once the UI is on screen: requesting ImageCaptureCore authorization earlier can hang.
    func start() async {
        guard browser.delegate == nil else { return }
        browser.delegate = self
        let contents = await browser.requestContentsAuthorization()
        let control = await browser.requestControlAuthorization()
        append("Authorization: contents=\(contents.rawValue) control=\(control.rawValue)")
        if control != .authorized {
            append("⚠️ Control not authorized. Check Settings > Privacy & Security > Camera for this app.")
        }
        browser.start()
        append("Device browser started. Connect the camera (USB Connection = PC Remote).")
    }

    /// Half-presses the shutter and holds it until the next `takePhoto()` (or `endFocus()`).
    /// If a Shot is in progress, the half-press follows it.
    func beginFocus() {
        // During a Shot the held state is that Shot's; queue a fresh half-press to follow it.
        guard isReady, isCapturing || !isFocusHeld else { return }
        focusChange = true
    }

    /// Re-presses a held half-press so a focus mode that locks at the press (AF-S) focuses again.
    /// Does nothing in AF-C, which is already tracking.
    func refocus() {
        guard isFocusHeld, !focusTracksWhileHeld else { return }
        refocusRequested = true
    }

    /// Releases a half-press held by `beginFocus()` without taking a photo.
    func endFocus() {
        guard isFocusHeld || focusChange == true else { return }
        focusChange = false
    }

    /// Diagnostics keep their original Photos behavior. Kiosk Sessions own saving accepted output.
    func takePhoto(saveToPhotos: Bool = true) {
        guard isReady, !isCapturing else { return }
        captureSavesToPhotos = saveToPhotos
        captureRequested = true
        isCapturing = true
        status = "Taking photo…"
    }

    var logText: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return log.map { "\(f.string(from: $0.time)) \($0.text)" }.joined(separator: "\n")
    }

    /// The full log also goes to Documents/camera-log.txt (appended across launches), so it can
    /// be pulled off a device with `devicectl device copy from --domain-type appDataContainer`.
    private lazy var logFile: FileHandle? = {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("camera-log.txt")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
        handle?.write(Data("\n=== Launch \(Date()) ===\n".utf8))
        return handle
    }()

    /// Adds a line to the shared on-screen log (also used by the HDMI capture path).
    func append(_ text: String) {
        print("[PhotoboothPOC] \(text)")
        let line = LogLine(text: text)
        log.append(line)
        if log.count > 500 { log.removeFirst(log.count - 500) }
        let stamp = ISO8601DateFormatter.string(from: line.time, timeZone: .current, formatOptions: [.withTime, .withColonSeparatorInTime, .withFractionalSeconds])
        logFile?.write(Data("\(stamp) \(text)\n".utf8))
    }

    private func reset(status newStatus: String) {
        sessionTask?.cancel()
        sessionTask = nil
        readyFallback?.cancel()
        camera = nil
        cameraName = nil
        liveView = nil
        isReady = false
        isCapturing = false
        captureRequested = false
        isFocusHeld = false
        focusChange = nil
        focusHeldSince = nil
        refocusRequested = false
        focusMode = nil
        fps = 0
        status = newStatus
    }

    // MARK: - Device setup

    private func attach(_ device: ICCameraDevice) {
        deviceAddedAt = CACurrentMediaTime()
        camera = device
        cameraName = device.name
        status = "Opening session…"
        append("Camera found: \(device.name ?? "?") (\(device.productKind ?? "?")), opening session")
        device.delegate = self
        // Events may arrive here and/or via the delegate callback; handling twice is harmless.
        device.ptpEventHandler = { [weak self] data in
            Task { @MainActor in self?.handleEvent(data) }
        }
        device.requestOpenSession()
    }

    /// Called when ImageCaptureCore has finished enumerating the camera (or after a timeout,
    /// since a body in PC Remote mode may not expose a catalog at all).
    private func cameraIsReady(_ device: ICCameraDevice, reason: String) {
        guard device === camera, sessionTask == nil else { return }
        readyFallback?.cancel()
        append("Camera ready (\(reason)). Capabilities: \(device.capabilities.joined(separator: ", "))")
        if !device.capabilities.contains(ICDeviceCapability.cameraDeviceCanAcceptPTPCommands.rawValue) {
            append("⚠️ Camera does not report the 'accept PTP commands' capability; trying anyway")
        }
        sessionTask = Task { await self.runSession() }
    }

    // MARK: - PTP transport

    @discardableResult
    private func send(_ op: UInt16, _ params: [UInt32] = [], out: Data? = nil, quiet: Bool = false) async throws -> PTPResult {
        guard let camera else { throw PTPError(description: "No camera") }
        let command = PTP.container(type: .command, code: op, params: params)
        let outData = out.map { wrapDataOut ? PTP.container(type: .data, code: op, payload: $0) : $0 }
        let paramText = params.map { String(format: "0x%X", $0) }.joined(separator: ",")

        lastCommandAt = CACurrentMediaTime()
        let result: PTPResult
        do {
            result = try await withCheckedThrowingContinuation { cont in
                camera.requestSendPTPCommand(command, outData: outData) { a, b, error in
                    if let error {
                        cont.resume(throwing: error)
                    } else if let r = PTP.decodeResult(a, b) {
                        cont.resume(returning: r)
                    } else {
                        cont.resume(throwing: PTPError(description: "Unrecognised reply. a=[\(a.hexPrefix)] b=[\(b.hexPrefix)]"))
                    }
                }
            }
        } catch {
            append("→ \(PTP.name(of: op))(\(paramText)) failed: \(error)")
            throw error
        }
        // In quiet mode (live view polling), "not ready yet" replies are expected and not logged.
        let expected = result.isOK || result.responseCode == PTP.Response.accessDenied || result.responseCode == PTP.Response.invalidObjectHandle
        lastResponseCode = result.responseCode
        if !quiet || !expected {
            append("→ \(PTP.name(of: op))(\(paramText))\(out.map { " out=[\($0.hexPrefix)]" } ?? "") ⇒ \(PTP.name(of: result.responseCode)), \(result.data.count) bytes")
        }
        return result
    }

    private func require(_ r: PTPResult, _ what: String) throws {
        guard r.isOK else { throw PTPError(description: "\(what) returned \(PTP.name(of: r.responseCode))") }
    }

    /// Sends a Sony device-property write, falling back to the other data-out encoding the first
    /// time one is rejected.
    private func sonySet(_ op: UInt16, prop: UInt16, payload: Data) async throws -> PTPResult {
        do {
            let r = try await send(op, [UInt32(prop)], out: payload)
            if r.isOK || dataOutModeConfirmed {
                dataOutModeConfirmed = dataOutModeConfirmed || r.isOK
                return r
            }
        } catch {
            // ImageCaptureCore may reject a wrongly encoded data phase with an NSError rather than
            // a PTP response code, so treat that as a reason to try the other encoding too.
            if dataOutModeConfirmed { throw error }
        }
        wrapDataOut.toggle()
        append("Retrying with \(wrapDataOut ? "wrapped" : "bare") data-out encoding")
        do {
            let r2 = try await send(op, [UInt32(prop)], out: payload)
            if r2.isOK {
                dataOutModeConfirmed = true
            } else {
                wrapDataOut.toggle()
            }
            return r2
        } catch {
            wrapDataOut.toggle()
            throw error
        }
    }

    private func button(_ prop: UInt16, pressed: Bool) async throws {
        var payload = Data()
        payload.appendLE(UInt16(pressed ? 2 : 1))
        try require(try await sonySet(PTP.Op.sonyControlDevice, prop: prop, payload: payload), PTP.name(of: prop))
    }

    private func sonyProp(_ prop: UInt16) async throws -> UInt64? {
        let r = try await send(PTP.Op.sonyGetAllExtDevicePropInfo, quiet: true)
        guard r.isOK else { return nil }
        lastProps = r.data
        return PTP.sonyPropValue(prop, in: r.data)
    }

    // MARK: - Session

    private func runSession() async {
        do {
            try await handshake()
        } catch {
            append("Handshake failed: \(error)")
            status = "Couldn't take control of the camera. Is USB Connection set to PC Remote?"
            return
        }
        isReady = true
        status = "Live"
        append("Timing: handshake done \(sinceAdded())")
        if LaunchOptions.reconnectProbe {
            append("Reconnect probe: taking a Shot")
            probeShotPending = true
            captureRequested = true
            isCapturing = true
        }

        var misses = 0
        while !Task.isCancelled, camera != nil {
            if let change = focusChange {
                focusChange = nil
                await setFocusHeld(change)
                continue
            }
            if refocusRequested {
                refocusRequested = false
                if isFocusHeld, !captureRequested {
                    do {
                        try await button(PTP.Prop.sonyShutterHalfRelease, pressed: false)
                        try await button(PTP.Prop.sonyShutterHalfRelease, pressed: true)
                        append("Focus: re-pressed to refocus")
                    } catch {
                        append("Focus: refocus failed: \(error)")
                    }
                }
                continue
            }
            if isFocusHeld, let since = focusHeldSince, Date().timeIntervalSince(since) > focusHoldLimit {
                append("Focus: half-press held \(Int(focusHoldLimit)) s without a Shot, releasing")
                await setFocusHeld(false)
                continue
            }
            if captureRequested {
                captureRequested = false
                await capture(saveToPhotos: captureSavesToPhotos)
                continue
            }
            if liveViewPaused {
                try? await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            do {
                if try await fetchLiveViewFrame() {
                    misses = 0
                } else {
                    misses += 1
                    if misses % 60 == 0 { append("No live-view frame in the last \(misses) tries (last reply: \(PTP.name(of: lastResponseCode))); still trying…") }
                    try await Task.sleep(nanoseconds: misses > 60 ? 250_000_000 : 30_000_000)
                }
            } catch is CancellationError {
                break
            } catch {
                misses += 1
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    /// Sony "SDIO" handshake that switches the body into remote-control mode.
    private func handshake() async throws {
        append("Starting Sony handshake")
        try require(try await send(PTP.Op.sonySDIOConnect, [1, 0, 0]), "SDIOConnect(1)")
        try require(try await send(PTP.Op.sonySDIOConnect, [2, 0, 0]), "SDIOConnect(2)")

        // Ask for protocol 3.00; older bodies answer with the highest version they support (0xC8 = 2.00).
        var info = Data()
        for _ in 0..<20 {
            let r = try await send(PTP.Op.sonyGetExtDeviceInfo, [PTP.sonyProtocol3, 1])
            try require(r, "GetExtDeviceInfo")
            info = r.data
            if !info.isEmpty { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if info.count >= 2 {
            append(String(format: "Sony protocol version 0x%X", info.u16(at: 0)))
        }

        try require(try await send(PTP.Op.sonySDIOConnect, [3, 0, 0]), "SDIOConnect(3)")

        // Give the host priority over the camera's own controls. gphoto2 treats failure here as
        // non-fatal; we also use it to discover how ImageCaptureCore wants data-out phases encoded.
        do {
            let r = try await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: PTP.Prop.sonyPriorityMode, payload: Data([1]))
            append(r.isOK ? "PriorityMode set (\(wrapDataOut ? "wrapped" : "bare") data-out)" : "PriorityMode not accepted; continuing")
        } catch {
            append("PriorityMode failed (\(error)); continuing")
        }
        handshakeDoneAt = Date()

        // Capture depends on reading 0xD215 from this blob, so prove the parser works up front.
        do {
            let all = try await send(PTP.Op.sonyGetAllExtDevicePropInfo)
            let props = PTP.parseSonyProps(all.data)
            let fmt = { (v: UInt64?) in v.map { String(format: "0x%X", $0) } ?? "nil" }
            append("Prop blob: \(all.data.count) bytes, header says \(props.declared) entries, parsed \(props.parsed); "
                + "D213(focus)=\(fmt(props.values[PTP.Prop.sonyFocusFound])) D215(objects)=\(fmt(props.values[PTP.Prop.sonyObjectInMemory])) "
                + "500A(focus mode)=\(fmt(props.values[PTP.Prop.focusMode]))")
            focusMode = props.values[PTP.Prop.focusMode]
            if all.isOK { lastProps = all.data }
            if props.values[PTP.Prop.sonyObjectInMemory] == nil {
                append("⚠️ D215 not found in prop blob; capture will rely on ObjectAdded events. Blob starts: \(all.data.hexPrefix)")
            }
        } catch {
            append("⚠️ GetAllDevicePropData failed (\(error)); capture will rely on ObjectAdded events")
        }
    }

    private func fetchLiveViewFrame() async throws -> Bool {
        let info = try await send(PTP.Op.getObjectInfo, [PTP.Handle.sonyLiveView], quiet: true)
        if info.responseCode == PTP.Response.invalidObjectHandle || info.responseCode == PTP.Response.accessDenied { return false }
        let obj = try await send(PTP.Op.getObject, [PTP.Handle.sonyLiveView], quiet: true)
        let arrivedAt = CACurrentMediaTime()
        guard obj.isOK else { return false }
        guard let jpeg = PTP.extractJPEG(fromLiveView: obj.data), let image = UIImage(data: jpeg) else {
            append("Live-view object had no decodable JPEG (\(obj.data.count) bytes: \(obj.data.hexPrefix))")
            return false
        }
        if liveView == nil { append("First live-view frame: \(Int(image.size.width))×\(Int(image.size.height)) \(sinceAdded())") }
        if let onLiveViewFrame { onLiveViewFrame(Luma.mean(image), arrivedAt) }
        onLiveViewImage?(image, arrivedAt)
        liveView = image
        framesThisSecond += 1
        let elapsed = Date().timeIntervalSince(fpsWindowStart)
        if elapsed >= 1 {
            fps = Double(framesThisSecond) / elapsed
            framesThisSecond = 0
            fpsWindowStart = Date()
        }
        return true
    }

    /// Presses or releases the half-press. Pressing also clears a stale image first, so the Shot
    /// itself doesn't spend a round trip on it.
    private func setFocusHeld(_ held: Bool) async {
        guard held != isFocusHeld else { return }
        do {
            if held {
                let all = try await send(PTP.Op.sonyGetAllExtDevicePropInfo, quiet: true)
                let props = all.isOK ? PTP.parseSonyProps(all.data).values : [:]
                if all.isOK { lastProps = all.data }
                if let mode = props[PTP.Prop.focusMode] { focusMode = mode }
                if let pending = props[PTP.Prop.sonyObjectInMemory], pending >= 0x8000 {
                    append(String(format: "Discarding stale image in camera buffer (0x%X)", pending))
                    _ = try await send(PTP.Op.getObjectInfo, [PTP.Handle.sonyCapturedImage])
                    _ = try await send(PTP.Op.getObject, [PTP.Handle.sonyCapturedImage], quiet: true)
                }
                try await button(PTP.Prop.sonyShutterHalfRelease, pressed: true)
                isFocusHeld = true
                focusHeldSince = Date()
                append("Focus: half-press held (AF runs until the Shot)")
            } else {
                try await button(PTP.Prop.sonyShutterHalfRelease, pressed: false)
                isFocusHeld = false
                focusHeldSince = nil
                append("Focus: half-press released")
            }
        } catch {
            append("Focus: \(held ? "half-press" : "release") failed: \(error)")
            isFocusHeld = false
            focusHeldSince = nil
        }
    }

    private func capture(saveToPhotos: Bool) async {
        defer {
            isCapturing = false
            isFocusHeld = false
            focusHeldSince = nil
            if isReady { status = "Live" }
        }
        do {
            // gphoto2: the A7 III (and several other bodies) can't capture until ~3 s after the handshake.
            let sinceHandshake = Date().timeIntervalSince(handshakeDoneAt)
            if sinceHandshake < 3 {
                try await Task.sleep(nanoseconds: UInt64((3 - sinceHandshake) * 1_000_000_000))
            }

            let prefocused = isFocusHeld
            // An image left over from an earlier capture would be returned instead of the new one.
            // (A held half-press already checked when it was pressed.)
            if !prefocused, let pending = try await sonyProp(PTP.Prop.sonyObjectInMemory), pending >= 0x8000 {
                append(String(format: "Discarding stale image in camera buffer (0x%X)", pending))
                _ = try await send(PTP.Op.getObjectInfo, [PTP.Handle.sonyCapturedImage])
                _ = try await send(PTP.Op.getObject, [PTP.Handle.sonyCapturedImage], quiet: true)
            }

            objectAddedHandle = nil
            objectAddedAt = nil
            let holdStart = Date()
            if prefocused {
                append("Shutter: full-press (half-press already held)")
                shutterPressedAt = .now
                try await button(PTP.Prop.sonyShutterRelease, pressed: true)
                // Focus is already done: hold until the camera reports the image (or up to 1 s).
                while Date().timeIntervalSince(holdStart) < 1, objectAddedHandle == nil {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
            } else {
                append("Shutter: half-press, full-press")
                try await button(PTP.Prop.sonyShutterHalfRelease, pressed: true)
                shutterPressedAt = .now
                try await button(PTP.Prop.sonyShutterRelease, pressed: true)

                // Hold the button until focus is found (or up to 1 s), as gphoto2 does.
                while Date().timeIntervalSince(holdStart) < 1, objectAddedHandle == nil {
                    if let focus = try await sonyProp(PTP.Prop.sonyFocusFound), focus == 2 || focus == 3 { break }
                    try await Task.sleep(nanoseconds: 50_000_000)
                }
            }
            if let added = objectAddedAt {
                append(String(format: "Timing: full-press → image reported %.0f ms (%@)",
                              added.timeIntervalSince(holdStart) * 1000, prefocused ? "prefocused" : "cold"))
            }

            try await button(PTP.Prop.sonyShutterRelease, pressed: false)
            try await button(PTP.Prop.sonyShutterHalfRelease, pressed: false)
            append("Shutter released, waiting for image")

            // Only fetch 0xFFFFC001 once the camera says it's there: gphoto2 notes that reading it
            // early can crash the camera's firmware.
            var handle: UInt32?
            let waitStart = Date()
            while Date().timeIntervalSince(waitStart) < 35 {
                if let h = objectAddedHandle { handle = h; break }
                if let n = try await sonyProp(PTP.Prop.sonyObjectInMemory), n >= 0x8000 {
                    handle = PTP.Handle.sonyCapturedImage
                    break
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let handle else {
                append("No image reported within 35 s (focus failed? card full?)")
                status = "No photo taken"
                return
            }

            status = "Downloading photo…"
            let info = try await send(PTP.Op.getObjectInfo, [handle])
            let obj = try await send(PTP.Op.getObject, [handle])
            try require(obj, "GetObject(captured)")
            guard let image = UIImage(data: obj.data) else {
                append("Captured object isn't a decodable image (RAW-only?). \(obj.data.count) bytes: \(obj.data.hexPrefix)")
                return
            }
            lastPhotoData = obj.data
            lastPhotoInfo = info.data
            lastPhoto = image
            photoCount += 1
            append("Photo received: \(obj.data.count / 1024) KB, \(Int(image.size.width))×\(Int(image.size.height))")
            if probeShotPending {
                probeShotPending = false
                append("Timing: first Shot after connect received \(sinceAdded())")
            }
            guard saveToPhotos else {
                saveStatus = nil
                return
            }
            saveStatus = "Saving photo…"
            let data = obj.data
            Task {
                do {
                    try await PhotoLibrary.save(photo: data)
                    saveStatus = "Photo saved to Photos"
                    append("Photo saved to the \(PhotoLibrary.albumName) album")
                } catch {
                    saveStatus = "Photo save failed"
                    append("Photo save failed: \(error)")
                }
            }
        } catch {
            append("Capture failed: \(error)")
            // Don't leave the shutter held down.
            try? await button(PTP.Prop.sonyShutterRelease, pressed: false)
            try? await button(PTP.Prop.sonyShutterHalfRelease, pressed: false)
        }
    }

    fileprivate func handleEvent(_ data: Data) {
        guard data.count >= 8 else {
            append("PTP event (short): \(data.hexPrefix)")
            return
        }
        let code = data.u16(at: 6)
        let p1: UInt32? = data.count >= 16 ? data.u32(at: 12) : nil
        if code == PTP.Event.sonyObjectAdded, let p1 {
            objectAddedHandle = p1
            if objectAddedAt == nil { objectAddedAt = Date() }
        }
        // Property-change events arrive constantly; only log the interesting ones.
        if code != PTP.Event.sonyDevicePropChanged {
            append("PTP event \(PTP.name(of: code))\(p1.map { String(format: " p1=0x%X", $0) } ?? "")")
        }
    }
}

// MARK: - ImageCaptureCore delegates (called on the main thread)

extension CameraController: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            self.append("Device added: \(device.name ?? "?") type=\(device.type.rawValue)")
            guard self.camera == nil, let cam = device as? ICCameraDevice else { return }
            self.attach(cam)
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            let idle = self.lastCommandAt.map { String(format: "; last PTP command %.1f s earlier", CACurrentMediaTime() - $0) } ?? ""
            self.append("Device removed: \(device.name ?? "?")\(idle)")
            if device === self.camera { self.reset(status: "Camera disconnected. Looking for a camera…") }
        }
    }
}

extension CameraController: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        Task { @MainActor in
            if let error {
                self.append("Open session failed: \(error)")
                self.status = "Couldn't open a session with the camera"
                return
            }
            self.append("Session open; waiting for camera to become ready")
            self.status = "Connecting…"
            guard let cam = device as? ICCameraDevice else { return }
            self.readyFallback = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                self.cameraIsReady(cam, reason: "timeout fallback")
            }
        }
    }

    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        Task { @MainActor in self.cameraIsReady(device, reason: "content catalog complete") }
    }

    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {
        Task { @MainActor in self.handleEvent(eventData) }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        Task { @MainActor in self.append("Session closed\(error.map { ": \($0)" } ?? "")") }
    }

    nonisolated func didRemove(_ device: ICDevice) {
        Task { @MainActor in
            if device === self.camera { self.reset(status: "Camera disconnected. Looking for a camera…") }
        }
    }

    nonisolated func device(_ device: ICDevice, didEncounterError error: Error?) {
        Task { @MainActor in self.append("Device error: \(error.map { "\($0)" } ?? "unknown")") }
    }

    // Required by the protocol; this POC doesn't browse the memory card.
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
