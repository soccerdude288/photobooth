import Foundation
import ImageCaptureCore
import Observation

/// The camera settings audit (launch with `-cameraAudit`; the booth doesn't start). Connects to
/// the Sony body on its own, since `CameraController` keeps its PTP transport private, and:
///
/// 1. records every setting the camera reports (`SonyPropertyAudit`),
/// 2. changes each value setting in `SonyPropertyAudit.writeTestCodes` and puts it back,
/// 3. takes a Shot with Still Img. Save Destination at PC+Camera, and one per PC save size,
///    recording the card filename and the size the host received,
/// 4. reads every setting again to confirm nothing was left changed.
///
/// Before the write tests and again after the Shots it also asks for the card with the standard
/// PTP GetStorageIDs / GetStorageInfo (`PTPStorageInfo`), recording each reply decoded and raw.
///
/// The report lands in `Documents/camera-audit/` (pull it with `devicectl … appDataContainer`), or
/// the test sandbox's Documents with `-testSandbox`.
///
/// Without a camera it still finishes, so a scripted run never hangs: on fake devices (a simulator,
/// `-fakeDevices`) it saves a short report at once, and on hardware it saves one saying "no camera"
/// when none connects within `noCameraTimeout`. Both keep the two "Card" sections, marked not run.
@Observable
@MainActor
final class CameraAuditSession: NSObject {
    private(set) var status = "Looking for a camera…"
    private(set) var log: [String] = []
    private(set) var reportURL: URL?

    @ObservationIgnored private let browser = ICDeviceBrowser()
    @ObservationIgnored private var camera: ICCameraDevice?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var wrapDataOut = false
    @ObservationIgnored private var dataOutModeConfirmed = false
    @ObservationIgnored private var report: [String] = []

    private static let storeDestination: UInt16 = 0xD222
    private static let pcSaveImageSize: UInt16 = 0xD268
    private static let slot1RemainingShots: UInt16 = 0xD249
    private static let exposureProgramMode: UInt16 = 0x500E
    /// 0x1 PC, 0x10 camera (card), 0x11 PC+Camera (values from libgphoto2).
    private static let pcAndCamera: UInt64 = 0x11

    /// How long `start()` waits for a camera before saving a report that says there was none.
    static let noCameraTimeout: Duration = .seconds(90)

    func start() async {
        guard !started else { return }
        started = true
        if KioskLaunch.usesFakeDevices {
            // `-dropMainCamera` rehearses the hardware's no-camera report.
            if KioskLaunch.dropMainCamera {
                finishWithoutCamera(fake: false, reason: "no camera connected (fake Sony unplugged)")
            } else {
                finishWithoutCamera(fake: true, reason: "fake devices: no camera to audit, storage not queried")
            }
            return
        }
        browser.delegate = self
        _ = await browser.requestContentsAuthorization()
        let control = await browser.requestControlAuthorization()
        append("Control authorization: \(control.rawValue)")
        browser.start()
        append("Connect the camera (USB Connection = PC Remote).")
        try? await Task.sleep(for: Self.noCameraTimeout)
        if camera == nil, !running, reportURL == nil {
            finishWithoutCamera(fake: false, reason: "no camera connected within \(Self.noCameraTimeout.components.seconds) s")
        }
    }

    /// The report of an audit that had no camera: the header and both "Card" sections, not run.
    private func finishWithoutCamera(fake: Bool, reason: String) {
        report = []
        note("# Camera settings audit")
        note("")
        note("- Camera: none (\(reason))")
        note("- Date: \(Date().formatted(.iso8601))")
        note("")
        for heading in ["Card (standard PTP storage)", "Card after the Shots"] {
            note("## \(heading)")
            note("")
            note("- Not run: no camera.")
            note("")
        }
        do {
            try save(blob: nil, mode: fake ? "fake" : "no-camera")
            status = fake ? "Done. Report saved (fake devices)." : "No camera: \(reason). Report saved."
        } catch {
            status = "No camera, and the report couldn't be saved: \(error)"
        }
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    private func note(_ line: String) {
        append(line)
        report.append(line)
    }

    // MARK: - PTP transport (same encoding rules as CameraController)

    private func send(_ op: UInt16, _ params: [UInt32] = [], out: Data? = nil) async throws -> PTPResult {
        guard let camera else { throw PTPError(description: "No camera") }
        let command = PTP.container(type: .command, code: op, params: params)
        let outData = out.map { wrapDataOut ? PTP.container(type: .data, code: op, payload: $0) : $0 }
        return try await withCheckedThrowingContinuation { cont in
            camera.requestSendPTPCommand(command, outData: outData) { a, b, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let r = PTP.decodeResult(a, b) {
                    cont.resume(returning: r)
                } else {
                    cont.resume(throwing: PTPError(description: "Unrecognised reply"))
                }
            }
        }
    }

    private func require(_ r: PTPResult, _ what: String) throws {
        guard r.isOK else { throw PTPError(description: "\(what) returned \(PTP.name(of: r.responseCode))") }
    }

    /// A Sony property write, trying the other data-out encoding the first time one is rejected.
    private func sonySet(_ op: UInt16, prop: UInt16, payload: Data) async throws -> PTPResult {
        if let r = try? await send(op, [UInt32(prop)], out: payload), r.isOK || dataOutModeConfirmed {
            dataOutModeConfirmed = dataOutModeConfirmed || r.isOK
            return r
        }
        guard !dataOutModeConfirmed else { return try await send(op, [UInt32(prop)], out: payload) }
        wrapDataOut.toggle()
        let r = try await send(op, [UInt32(prop)], out: payload)
        if r.isOK { dataOutModeConfirmed = true } else { wrapDataOut.toggle() }
        return r
    }

    private func readAll() async throws -> (SonyPropertyAudit.Table, Data) {
        let r = try await send(PTP.Op.sonyGetAllExtDevicePropInfo)
        try require(r, "GetAllDevicePropData")
        return (SonyPropertyAudit.parse(r.data), r.data)
    }

    private func value(_ code: UInt16) async throws -> SonyPropertyAudit.Value? {
        try await readAll().0[code]?.current
    }

    private func button(_ prop: UInt16, pressed: Bool) async throws {
        var payload = Data()
        payload.appendLE(UInt16(pressed ? 2 : 1))
        try require(try await sonySet(PTP.Op.sonyControlDevice, prop: prop, payload: payload), PTP.name(of: prop))
    }

    // MARK: - Audit

    private func run() async {
        guard !running else { return }
        running = true
        report = []
        do {
            try await handshake()
            try await Task.sleep(for: .seconds(3)) // the A7 III can't capture until ~3 s after the handshake
            let (before, blob) = try await readAll()
            let mode = before[Self.exposureProgramMode]?.current.description ?? "unknown"
            note("# Camera settings audit")
            note("")
            note("- Camera: \(camera?.name ?? "?")")
            note("- Date: \(Date().formatted(.iso8601))")
            note("- Exposure program mode (0x500E): \(mode)")
            note("- Properties: \(before.properties.count) parsed of \(before.declared) declared")
            note("- Data-out encoding: \(wrapDataOut ? "wrapped" : "bare")")
            note("")
            note("## Every setting reported")
            note("")
            note(SonyPropertyAudit.markdownTable(before))
            note("")
            status = "Reading the card…"
            await storageTest("Card (standard PTP storage)")
            status = "Testing writes…"
            await writeTests(before)
            status = "Testing Shots…"
            await shotTests(before)
            await storageTest("Card after the Shots")
            await restoreAll(before)
            let (after, _) = try await readAll()
            note("")
            note("## Left changed after the audit")
            note("")
            let changed = before.properties.filter { p in
                SonyPropertyAudit.writeTestCodes.contains(p.code) && after[p.code]?.current != p.current
            }
            note(changed.isEmpty ? "Nothing." : changed.map { "- \($0.name): was \($0.current), now \(after[$0.code]?.current.description ?? "?")" }.joined(separator: "\n"))
            try save(blob: blob, mode: mode)
            status = "Done. Report saved."
        } catch {
            note("Audit stopped: \(error)")
            status = "Audit stopped: \(error)"
            try? save(blob: nil, mode: "failed")
        }
        running = false
    }

    private func handshake() async throws {
        try require(try await send(PTP.Op.sonySDIOConnect, [1, 0, 0]), "SDIOConnect(1)")
        try require(try await send(PTP.Op.sonySDIOConnect, [2, 0, 0]), "SDIOConnect(2)")
        for _ in 0..<20 {
            let r = try await send(PTP.Op.sonyGetExtDeviceInfo, [PTP.sonyProtocol3, 1])
            try require(r, "GetExtDeviceInfo")
            if !r.data.isEmpty {
                if r.data.count >= 2 { append(String(format: "Sony protocol version 0x%X", r.data.u16(at: 0))) }
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        try require(try await send(PTP.Op.sonySDIOConnect, [3, 0, 0]), "SDIOConnect(3)")
        let r = try await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: PTP.Prop.sonyPriorityMode, payload: Data([1]))
        append(r.isOK ? "PriorityMode set" : "PriorityMode not accepted; continuing")
    }

    /// Writes back every tested setting that no longer matches the first reading.
    private func restoreAll(_ before: SonyPropertyAudit.Table) async {
        guard let (now, _) = try? await readAll() else { return }
        for p in before.properties where SonyPropertyAudit.writeTestCodes.contains(p.code) && p.writable {
            guard now[p.code]?.current != p.current, let original = p.current.payload else { continue }
            _ = try? await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: p.code, payload: original)
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Changes each value setting to another allowed value, reads it back, then puts it back.
    private func writeTests(_ table: SonyPropertyAudit.Table) async {
        note("## Write tests")
        note("")
        note("| Code | Name | Host can set | Was | Tried | Read back | Restored |")
        note("|---|---|---|---|---|---|---|")
        for code in SonyPropertyAudit.writeTestCodes {
            let name = SonyPropertyAudit.propertyNames[code] ?? String(format: "0x%04X", code)
            guard let p = table[code] else {
                note("| \(String(format: "0x%04X", code)) | \(name) | not reported | | | | |")
                continue
            }
            guard p.writable, let target = SonyPropertyAudit.alternative(for: p), let payload = target.payload,
                  let original = p.current.payload else {
                note("| \(String(format: "0x%04X", code)) | \(name) | \(p.writable ? "yes" : "no") | \(p.current) | not tried | | |")
                continue
            }
            var readBack = "?", restored = "?"
            do {
                let w = try await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: code, payload: payload)
                try await Task.sleep(for: .milliseconds(500))
                let now = try await value(code)
                readBack = "\(now?.description ?? "?")\(w.isOK ? "" : " (\(PTP.name(of: w.responseCode)))")"
            } catch {
                readBack = "error: \(error)"
            }
            // Always put it back: a body can apply a write after the read-back (aperture is slow).
            _ = try? await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: code, payload: original)
            try? await Task.sleep(for: .milliseconds(500))
            let back = try? await value(code)
            restored = back == p.current ? "yes" : "NO, \(back?.description ?? "?")"
            note("| \(String(format: "0x%04X", code)) | \(name) | yes | \(p.current) | \(target) | \(readBack) | \(restored) |")
        }
        note("")
    }

    /// A baseline Shot, one with PC+Camera (0x11), then one per PC save size, each recording what arrived and its card name.
    private func shotTests(_ table: SonyPropertyAudit.Table) async {
        note("## Shots")
        note("")
        guard let dest = table[Self.storeDestination] else {
            note("Still Img. Save Destination (0xD222) isn't reported, so it can't be set from the app.")
            return
        }
        note("| Save destination | PC save size | Card shots left before → after | Filename | Received | Pixels | Shutter release → image ready |")
        note("|---|---|---|---|---|---|---|")
        do {
            try await shot() // baseline, at whatever the camera is set to
            if dest.writable, dest.current.raw != Self.pcAndCamera, let payload = SonyPropertyAudit.Value
                .integer(Self.pcAndCamera, bytes: dest.current.payload?.count ?? 1, signed: false).payload {
                let r = try await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: Self.storeDestination, payload: payload)
                try await Task.sleep(for: .milliseconds(500))
                let now = try await value(Self.storeDestination)?.description ?? "?"
                note("| set PC+Camera: \(PTP.name(of: r.responseCode)), now \(now) | | | | | | |")
                try await shot()
            }
            if let size = table[Self.pcSaveImageSize], size.writable {
                for choice in size.choices where choice != size.current {
                    guard let payload = choice.payload else { continue }
                    _ = try await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: Self.pcSaveImageSize, payload: payload)
                    try await Task.sleep(for: .milliseconds(500))
                    try await shot()
                }
            }
        } catch {
            note("Shot test failed: \(error)")
        }
        // Put both back whether or not the Shots worked.
        for p in [table[Self.pcSaveImageSize], dest] {
            guard let p, p.writable, let original = p.current.payload else { continue }
            _ = try? await sonySet(PTP.Op.sonySetExtDevicePropValue, prop: p.code, payload: original)
            try? await Task.sleep(for: .milliseconds(500))
        }
        note("")
    }

    /// GetStorageIDs, then GetStorageInfo for each ID: free bytes, free images, description and
    /// storage type, plus the raw replies. Never throws, so a card-out run still finishes the audit.
    private func storageTest(_ heading: String) async {
        note("## \(heading)")
        note("")
        func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined(separator: " ") }
        do {
            let ids = try await send(PTPStorageInfo.getStorageIDs)
            note("- GetStorageIDs (0x1004): \(PTPStorageInfo.responseName(ids.responseCode)), raw `\(hex(ids.data))`")
            guard ids.isOK, let list = PTPStorageInfo.storageIDs(from: ids.data) else {
                note("")
                return
            }
            if list.isEmpty { note("- No storage IDs reported.") }
            for id in list {
                let label = String(format: "0x%08X", id) + (PTPStorageInfo.isPresent(id) ? "" : " (logical store 0: not present)")
                let r = try await send(PTPStorageInfo.getStorageInfo, [id])
                guard r.isOK, let info = PTPStorageInfo(r.data) else {
                    note("- \(label): GetStorageInfo (0x1005) \(PTPStorageInfo.responseName(r.responseCode)), raw `\(hex(r.data))`")
                    continue
                }
                let bytes = { (n: UInt64) in ByteCountFormatter.string(fromByteCount: Int64(clamping: n), countStyle: .file) }
                note("- \(label): \(info.storageTypeName), \(info.accessName); free \(info.freeSpaceInBytes) bytes "
                    + "(\(bytes(info.freeSpaceInBytes)) of \(bytes(info.maxCapacity))); free images \(info.freeImagesText); "
                    + "description \"\(info.storageDescription)\"; volume label \"\(info.volumeLabel)\"")
                note("  - raw `\(hex(r.data))`")
            }
        } catch {
            note("- Storage query failed: \(error)")
        }
        note("")
    }

    private func shot() async throws {
        let (table, _) = try await readAll()
        let dest = table[Self.storeDestination]?.current.description ?? "?"
        let size = table[Self.pcSaveImageSize]?.current.description ?? "?"
        let left = table[Self.slot1RemainingShots]?.current.description ?? "?"
        if let pending = table[PTP.Prop.sonyObjectInMemory]?.current.raw, pending >= 0x8000 {
            _ = try await send(PTP.Op.getObjectInfo, [PTP.Handle.sonyCapturedImage])
            _ = try await send(PTP.Op.getObject, [PTP.Handle.sonyCapturedImage])
        }
        try await button(PTP.Prop.sonyShutterHalfRelease, pressed: true)
        try await button(PTP.Prop.sonyShutterRelease, pressed: true)
        try await Task.sleep(for: .seconds(1))
        try await button(PTP.Prop.sonyShutterRelease, pressed: false)
        try await button(PTP.Prop.sonyShutterHalfRelease, pressed: false)
        let released = Date()
        var ready: Date?
        while Date().timeIntervalSince(released) < 35 {
            if let n = try await value(PTP.Prop.sonyObjectInMemory)?.raw, n >= 0x8000 { ready = Date(); break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let ready else {
            note("| \(dest) | \(size) | \(left) | no image within 35 s | | | |")
            return
        }
        let info = try await send(PTP.Op.getObjectInfo, [PTP.Handle.sonyCapturedImage])
        let obj = try await send(PTP.Op.getObject, [PTP.Handle.sonyCapturedImage])
        try await Task.sleep(for: .seconds(2)) // let the card write land before reading its count
        let leftAfter = try await value(Self.slot1RemainingShots)?.description ?? "?"
        let name = SonyPropertyAudit.filename(fromObjectInfo: info.data) ?? "?"
        let pixels = SonyPropertyAudit.pixelSize(fromObjectInfo: info.data).map { "\($0.width)×\($0.height)" } ?? "?"
        note("| \(dest) | \(size) | \(left) → \(leftAfter) | \(name) | \(obj.data.count / 1024) KB | \(pixels) | "
            + "\(Int(ready.timeIntervalSince(released) * 1000)) ms |")
    }

    private func save(blob: Data?, mode: String) throws {
        let dir = KioskLaunch.storage.documentsURL.appendingPathComponent("camera-audit", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601).replacingOccurrences(of: ":", with: "")
        let url = dir.appendingPathComponent("audit-\(stamp)-mode-\(mode).md")
        try Data(report.joined(separator: "\n").utf8).write(to: url)
        if let blob { try blob.write(to: url.deletingPathExtension().appendingPathExtension("bin")) }
        reportURL = url
        append("Saved \(url.lastPathComponent)")
    }
}

// MARK: - ImageCaptureCore delegates

extension CameraAuditSession: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        Task { @MainActor in
            guard self.camera == nil, let cam = device as? ICCameraDevice else { return }
            self.camera = cam
            self.status = "Opening session with \(cam.name ?? "camera")…"
            cam.delegate = self
            cam.requestOpenSession()
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        Task { @MainActor in
            guard device === self.camera else { return }
            self.camera = nil
            self.status = "Camera disconnected. Reconnect it to run the audit again."
        }
    }
}

extension CameraAuditSession: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        Task { @MainActor in
            if let error {
                self.status = "Couldn't open a session: \(error)"
                return
            }
            self.status = "Session open; running the audit…"
            // A body in PC Remote mode may never finish a catalog, so don't wait for one.
            try? await Task.sleep(for: .seconds(5))
            await self.run()
        }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    nonisolated func didRemove(_ device: ICDevice) {}
    nonisolated func device(_ device: ICDevice, didEncounterError error: Error?) {
        Task { @MainActor in self.append("Device error: \(error.map { "\($0)" } ?? "unknown")") }
    }
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
}
