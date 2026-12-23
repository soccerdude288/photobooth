import Foundation
import Network
import Testing
@testable import PhotoboothPOC

/// Waits in real time (the transport runs on real sockets) until `condition` holds.
@MainActor
private func eventually(within timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// A booth (real router, flow and queue on fakes) listening on loopback, without Bonjour.
@MainActor
private final class LoopbackBooth {
    let flow = FlowHarness()
    let router: KioskRouter
    let host: RemoteHost
    let server: RemoteServer
    var pairing = BoothPairing.generate(name: "Booth A")
    var hostLog: [String] = []

    /// - Parameter pumpsOnTestClock: the snapshot pump runs on `flow.clock` instead of real time.
    init(pumpsOnTestClock: Bool = false) {
        router = KioskRouter(flow: flow.flow, store: flow.store, clock: flow.clock)
        host = RemoteHost(router: router, flow: flow.flow, queue: flow.queue, store: flow.store,
                          health: { DeviceHealth() }, boothName: { "Booth A" })
        server = RemoteServer(host: host, advertises: false, clock: pumpsOnTestClock ? flow.clock : ContinuousClock())
        host.log = { [unowned self] in self.hostLog.append($0) }
    }

    func start() async -> UInt16? {
        server.start(pairing: pairing)
        _ = await eventually { self.server.port != nil }
        return server.port
    }

    func client(secret: Data? = nil, name: String = "Test iPhone") -> RemoteClient {
        var key = pairing
        if let secret { key.secret = secret }
        return RemoteClient(pairing: key, endpoint: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port ?? 0)!),
                            deviceName: name, appVersion: "test")
    }

    func tearDown() {
        server.stop()
        try? FileManager.default.removeItem(at: flow.store.rootURL)
    }
}

@Suite(.serialized)
@MainActor
struct RemoteTransportTests {
    @Test func aPairedRemoteGetsASnapshotAndCommandReplies() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        client.connect()
        #expect(await eventually { client.state == .connected && client.snapshot != nil })
        #expect(client.snapshot?.boothName == "Booth A")
        #expect(client.snapshot?.queue.isPaused == false)
        #expect(await eventually { booth.server.connected.map(\.name) == ["Test iPhone"] })

        #expect(await client.send(.pauseQueue) == .ok)
        #expect(booth.flow.queue.isPaused)
        // The snapshot that follows the reply shows it.
        #expect(await eventually { client.snapshot?.queue.isPaused == true })

        booth.router.openOperatorMode()
        #expect(await client.send(.startTestSession(.photo)) == .refused(.operatorModeOpen))
        #expect(booth.router.mode == .operatorMode)
        #expect(booth.hostLog == ["Remote Test iPhone: pauseQueue → ok",
                                  "Remote Test iPhone: startTestSession(photo) → refused: Operator Mode is open at the booth"])
    }

    @Test func aRemoteWithTheWrongKeyCantConnect() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        #expect(await booth.start() != nil)
        let stranger = booth.client(secret: BoothPairing.randomSecret(), name: "Stranger")
        defer { stranger.disconnect() }
        stranger.connect()
        #expect(await eventually { stranger.state != .connecting })
        #expect(stranger.state == .pairingRejected)
        #expect(await stranger.send(.startSession(.collage)) == nil)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(stranger.snapshot == nil)
        #expect(booth.server.connected.isEmpty)
        #expect(booth.hostLog.isEmpty)
        #expect(booth.flow.flow.activeSession == nil)
    }

    @Test func resettingThePairingDisconnectsLiveRemotesAndRejectsTheOldKey() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        client.connect()
        #expect(await eventually { client.state == .connected })
        #expect(await eventually { !booth.server.connected.isEmpty })

        let oldSecret = booth.pairing.secret
        booth.pairing = BoothPairing.generate(boothID: booth.pairing.boothID, name: booth.pairing.name)
        #expect(await booth.start() != nil)
        #expect(booth.server.connected.isEmpty)
        #expect(await eventually { client.state != .connected })

        let old = booth.client(secret: oldSecret)
        defer { old.disconnect() }
        old.connect()
        #expect(await eventually { old.state != .connecting })
        #expect(old.state == .pairingRejected)

        let fresh = booth.client()
        defer { fresh.disconnect() }
        fresh.connect()
        #expect(await eventually { fresh.state == .connected && fresh.snapshot != nil })
    }

    /// Over real TLS: the unlock belongs to the connection that sent the password,
    /// the wrong-password count survives a reconnect, and closing the connection or resetting the
    /// pairing locks the Event again.
    @Test func aRemoteUnlockBelongsToItsConnectionAndEndsWithIt() async throws {
        let booth = LoopbackBooth()
        defer {
            booth.flow.store.lock()
            booth.tearDown()
        }
        let store = booth.flow.store
        store.vaultIterations = EventVaultTests.iterations
        _ = try await store.startProtectedEvent(named: "Secret Wedding", password: ProtectedEventTests.password)
        _ = try store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 300, height: 200), variant: 1),
                                    layout: store.singleLayout)
        #expect(await booth.start() != nil)
        let right = RemotePassword(ProtectedEventTests.password)

        let phone = booth.client()
        phone.connect()
        #expect(await eventually { phone.state == .connected })
        #expect(await phone.listMedia(page: 0, pageSize: 30) == .locked)
        #expect(await phone.send(.unlockEvent(password: RemotePassword("wrong"))) == .refused(.wrongPassword(triesLeft: 4)))
        phone.disconnect()

        // Reconnected, the count carries on; then the right password unlocks this connection only.
        let again = booth.client()
        defer { again.disconnect() }
        let other = booth.client(name: "Other iPhone")
        defer { other.disconnect() }
        again.connect()
        other.connect()
        #expect(await eventually { again.state == .connected && other.state == .connected })
        #expect(await again.send(.unlockEvent(password: RemotePassword("wrong again"))) == .refused(.wrongPassword(triesLeft: 3)))
        #expect(await again.send(.unlockEvent(password: right)) == .ok)
        guard case .page(let page)? = await again.listMedia(page: 0, pageSize: 30) else {
            Issue.record("No Gallery listing after unlocking")
            return
        }
        #expect(page.total == 1)
        #expect(await other.listMedia(page: 0, pageSize: 30) == .locked)
        #expect(!store.isUnlockedAtBooth)

        // The connection closes: the key goes.
        again.disconnect()
        #expect(await eventually { store.vaultState == .locked })

        // Resetting the pairing drops every connection, and with it their unlocks.
        #expect(await other.send(.unlockEvent(password: right)) == .ok)
        #expect(store.vaultState == .unlocked)
        booth.pairing = BoothPairing.generate(boothID: booth.pairing.boothID, name: booth.pairing.name)
        #expect(await booth.start() != nil)
        #expect(store.vaultState == .locked)
        for line in booth.hostLog {
            #expect(!line.contains(ProtectedEventTests.password) && !line.contains("wrong again"), "logged: \(line)")
        }
    }

    @Test func atMostFourRemotesConnect() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        #expect(await booth.start() != nil)
        let clients = (1...4).map { booth.client(name: "Phone \($0)") }
        defer { clients.forEach { $0.disconnect() } }
        for client in clients { client.connect() }
        #expect(await eventually { clients.allSatisfy { $0.state == .connected } && booth.server.connected.count == 4 })
        let fifth = booth.client(name: "Phone 5")
        defer { fifth.disconnect() }
        fifth.connect()
        #expect(await eventually { fifth.state != .connecting })
        #expect(fifth.state != .connected || fifth.snapshot == nil)
        #expect(booth.server.connected.count == 4)
        // The others keep their link.
        #expect(await clients[0].send(.resumeQueue) == .ok)
    }
}

/// Whether a thumbnail build has started and finished.
private final class BuildProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var finished = false
    func start() { lock.withLock { started = true } }
    func finish() { lock.withLock { finished = true } }
    var hasStarted: Bool { lock.withLock { started } }
    var hasFinished: Bool { lock.withLock { finished } }
}

@Suite(.serialized)
@MainActor
struct RemoteGalleryTransportTests {
    @Test func aRemoteListsTheGalleryAndFetchesAThumbnail() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        let composite = try booth.flow.store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 1800, height: 1200), variant: 2),
                                                           layout: booth.flow.store.singleLayout)
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        client.connect()
        #expect(await eventually { client.state == .connected && client.snapshot != nil })
        guard case .page(let page) = await client.listMedia(page: 0, pageSize: 30) else {
            Issue.record("No listing")
            return
        }
        #expect(page.items.map(\.id) == [composite.id] && page.total == 1)
        guard case .thumbnail(let jpeg) = await client.thumbnail(id: composite.id) else {
            Issue.record("No thumbnail")
            return
        }
        #expect(!jpeg.isEmpty)
        #expect(await client.thumbnail(id: UUID()) == .notFound)
        // Reading the Gallery changes nothing, so it isn't logged as a command.
        #expect(booth.hostLog == ["Remote Test iPhone: listMedia(page 0, 30 per page) → 1 of 1"])
    }

    @Test func aSnapshotStillArrivesOnTimeWhileAThumbnailIsBeingBuilt() async throws {
        // The pump runs on the test clock, so "on time" means within one tick of it.
        let booth = LoopbackBooth(pumpsOnTestClock: true)
        defer { booth.tearDown() }
        let composite = try booth.flow.store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 600, height: 400), variant: 2),
                                                           layout: booth.flow.store.singleLayout)
        let build = BuildProgress()
        let clock = booth.flow.clock
        // A slow build: five seconds on the same clock.
        booth.host.thumbnailer = { _, _, _ in
            build.start()
            try? await clock.sleep(for: .seconds(5))
            build.finish()
            return Data([0xFF, 0xD8, 0xFF, 0xD9])
        }
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        client.connect()
        #expect(await eventually { client.state == .connected && client.snapshot?.queue.isPaused == false })

        let thumbnail = Task { await client.thumbnail(id: composite.id) }
        #expect(await eventually { build.hasStarted })
        // Something changes at the booth while the thumbnail is still being built.
        booth.flow.queue.pause()
        await clock.advance(by: .milliseconds(250))
        #expect(await eventually { client.snapshot?.queue.isPaused == true })
        #expect(!build.hasFinished)

        await clock.advance(by: .seconds(5))
        #expect(await thumbnail.value == .thumbnail(Data([0xFF, 0xD8, 0xFF, 0xD9])))
        #expect(build.hasFinished)
    }

    @Test func aDisconnectEndsAWaitingGalleryRequest() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        let composite = try booth.flow.store.saveComposite(jpegData: PartyScene.shotJPEG(size: CGSize(width: 600, height: 400), variant: 2),
                                                           layout: booth.flow.store.singleLayout)
        let build = BuildProgress()
        booth.host.thumbnailer = { _, _, _ in
            build.start()
            try? await Task.sleep(for: .seconds(30))
            return nil
        }
        #expect(await booth.start() != nil)
        let client = booth.client()
        client.connect()
        #expect(await eventually { client.state == .connected })
        let thumbnail = Task { await client.thumbnail(id: composite.id) }
        #expect(await eventually { build.hasStarted })
        client.disconnect()
        #expect(await thumbnail.value == nil)
    }
}

// MARK: - Full-size download

/// Counts the booth's slice reads and holds every read after the first `free` until released.
private final class SliceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    private var isOpen = false
    let free: Int
    init(free: Int) { self.free = free }

    func read(_ url: URL, _ offset: Int, _ length: Int) async -> RemoteMediaFiles.Slice {
        let n = lock.withLock { reads += 1; return reads }
        if n > free {
            while !lock.withLock({ isOpen }) { try? await Task.sleep(for: .milliseconds(10)) }
        }
        return RemoteMediaFiles.slice(of: url, offset: offset, length: length)
    }

    func release() { lock.withLock { isOpen = true } }
    var count: Int { lock.withLock { reads } }
}

/// Bytes received after each chunk, and the test-clock tick it arrived in.
@MainActor
private final class DownloadLog {
    var tick = 0
    var received: [Int] = []
    var ticks: [Int] = []
    func record(_ bytes: Int) {
        received.append(bytes)
        ticks.append(tick)
    }
}

/// A download folder of the test's own, so files left behind are easy to spot.
private func makeDownloadFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("RemoteDownloadTests-\(UUID().uuidString)", isDirectory: true)
}

private func files(in folder: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
}

@Suite(.serialized)
@MainActor
struct RemoteDownloadTransportTests {
    @Test func aRemoteDownloadsA3MBCompositeByteForByte() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        let bytes = randomMediaBytes(3 << 20)
        let composite = try booth.flow.store.saveComposite(jpegData: bytes, layout: booth.flow.store.singleLayout)
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        let folder = makeDownloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        client.downloadFolder = folder
        client.connect()
        #expect(await eventually { client.state == .connected })

        var progress: [Int] = []
        var download: RemoteDownload? = try await client.download(id: composite.id) { received, total in
            #expect(total == bytes.count)
            progress.append(received)
        }
        let url = try #require(download?.url)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(download?.contentType == "image/jpeg" && download?.size == bytes.count)
        #expect(progress == [1 << 20, 2 << 20, 3 << 20])
        #expect(files(in: folder).count == 1)
        // The Remote is done with it: the file goes.
        download = nil
        #expect(!FileManager.default.fileExists(atPath: url.path))

        // discard() deletes it at once.
        let again = try await client.download(id: composite.id)
        #expect(files(in: folder).count == 1)
        again.discard()
        #expect(files(in: folder).isEmpty)
    }

    @Test func aRefusedDownloadLeavesNoFile() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mov")
        let message = try booth.flow.store.importGuestbookMessage(GuestbookMessage(fileURL: missing, duration: 8))
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        let folder = makeDownloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        client.downloadFolder = folder
        client.connect()
        #expect(await eventually { client.state == .connected })

        await #expect(throws: RemoteDownloadError.refused(.noFullSize)) { try await client.download(id: message.id) }
        #expect(RemoteDownloadError.refused(.noFullSize).message == "Get this one at the iPad")
        await #expect(throws: RemoteDownloadError.notFound) { try await client.download(id: UUID()) }
        #expect(files(in: folder).isEmpty)
    }

    @Test func cancellingStopsFurtherRequestsAndRemovesTheTempFile() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        let composite = try booth.flow.store.saveComposite(jpegData: randomMediaBytes(3 << 20), layout: booth.flow.store.singleLayout)
        let gate = SliceGate(free: 1)
        defer { gate.release() }
        booth.host.sliceReader = { await gate.read($0, $1, $2) }
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        let folder = makeDownloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        client.downloadFolder = folder
        client.connect()
        #expect(await eventually { client.state == .connected })

        let download = Task { try await client.download(id: composite.id) }
        // The first chunk is written and the second asked for.
        #expect(await eventually { gate.count == 2 })
        #expect(files(in: folder).count == 1)
        download.cancel()
        await #expect(throws: CancellationError.self) { try await download.value }
        #expect(files(in: folder).isEmpty)

        // The booth answers the chunk it was reading; the phone drops it and asks for nothing more.
        gate.release()
        try await Task.sleep(for: .milliseconds(500))
        #expect(gate.count == 2)
        #expect(files(in: folder).isEmpty)
        #expect(client.state == .connected)
    }

    @Test func aDroppedConnectionFailsTheDownloadCleanly() async throws {
        let booth = LoopbackBooth()
        defer { booth.tearDown() }
        let composite = try booth.flow.store.saveComposite(jpegData: randomMediaBytes(3 << 20), layout: booth.flow.store.singleLayout)
        let gate = SliceGate(free: 1)
        defer { gate.release() }
        booth.host.sliceReader = { await gate.read($0, $1, $2) }
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        let folder = makeDownloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        client.downloadFolder = folder
        client.connect()
        #expect(await eventually { client.state == .connected })

        let download = Task { try await client.download(id: composite.id) }
        #expect(await eventually { gate.count == 2 })
        booth.server.stop()
        await #expect(throws: RemoteDownloadError.disconnected) { try await download.value }
        #expect(files(in: folder).isEmpty)
        // The client doesn't reconnect or retry on its own.
        gate.release()
        try await Task.sleep(for: .milliseconds(300))
        #expect(client.state != .connected)
        #expect(gate.count == 2)
    }

    @Test func snapshotsKeepTheirCadenceWhileA3MBDownloadRuns() async throws {
        // The pump runs on the test clock, so "on time" means within one 250 ms tick of it.
        let booth = LoopbackBooth(pumpsOnTestClock: true)
        defer { booth.tearDown() }
        let bytes = randomMediaBytes(3 << 20)
        let composite = try booth.flow.store.saveComposite(jpegData: bytes, layout: booth.flow.store.singleLayout)
        let clock = booth.flow.clock
        // A slow link: each chunk takes 600 ms of the test clock, so the download spans many ticks.
        booth.host.sliceReader = { url, offset, length in
            try? await clock.sleep(for: .milliseconds(600))
            return RemoteMediaFiles.slice(of: url, offset: offset, length: length)
        }
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        let folder = makeDownloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        client.downloadFolder = folder
        client.connect()
        #expect(await eventually { client.state == .connected && client.snapshot?.queue.isPaused == false })

        let log = DownloadLog()
        let download = Task { try await client.download(id: composite.id) { received, _ in log.record(received) } }
        var paused = false
        while log.received.last != bytes.count, log.tick < 40 {
            // Something changes at the booth every tick, and the phone sees it within that tick.
            paused.toggle()
            if paused { booth.flow.queue.pause() } else { booth.flow.queue.resume() }
            await clock.advance(by: .milliseconds(250))
            log.tick += 1
            let expected = paused
            #expect(await eventually { client.snapshot?.queue.isPaused == expected }, "tick \(log.tick)")
        }
        let file = try await download.value
        #expect(try Data(contentsOf: file.url) == bytes)
        #expect(log.received == [1 << 20, 2 << 20, 3 << 20])
        // The chunks arrived in different ticks, with snapshots between them.
        #expect(Set(log.ticks).count == 3)
        #expect(log.tick >= 7)
    }

    @Test func aDueSnapshotGoesOutAheadOfAChunk() async throws {
        // The pump's clock never moves here, so only the chunk can carry the change out.
        let booth = LoopbackBooth(pumpsOnTestClock: true)
        defer { booth.tearDown() }
        let composite = try booth.flow.store.saveComposite(jpegData: randomMediaBytes(1 << 20), layout: booth.flow.store.singleLayout)
        #expect(await booth.start() != nil)
        let client = booth.client()
        defer { client.disconnect() }
        client.connect()
        #expect(await eventually { client.state == .connected && client.snapshot?.queue.isPaused == false })

        booth.flow.queue.pause()
        try await Task.sleep(for: .milliseconds(300))
        #expect(client.snapshot?.queue.isPaused == false)
        guard case .chunk = await client.request(.fetchMedia(id: composite.id, offset: 0, length: RemoteMediaChunk.maxLength)) else {
            Issue.record("No chunk")
            return
        }
        // The snapshot came first on the connection, so the phone already has it.
        #expect(client.snapshot?.queue.isPaused == true)
    }
}

@MainActor
struct RemotePairingTests {
    @Test func thePairingLinkRoundTrips() throws {
        let pairing = BoothPairing.generate(name: "Jess & Sam's booth #1 +")
        let url = RemotePairingLink.url(for: pairing)
        #expect(url.absoluteString.hasPrefix("pbremote://pair?v=\(RemoteProtocol.version)&id="))
        #expect(try RemotePairingLink.pairing(from: url.absoluteString).get() == pairing)
    }

    @Test func otherCodesAreRejected() {
        #expect(RemotePairingLink.pairing(from: "https://example.com") == .failure(.notAPairingCode))
        #expect(RemotePairingLink.pairing(from: "pbremote://pair?v=\(RemoteProtocol.version)&id=nope&key=abc") == .failure(.notAPairingCode))
        let pairing = BoothPairing.generate()
        let future = RemotePairingLink.url(for: pairing).absoluteString.replacingOccurrences(of: "v=\(RemoteProtocol.version)", with: "v=\(RemoteProtocol.version + 1)")
        #expect(RemotePairingLink.pairing(from: future) == .failure(.unsupportedVersion(RemoteProtocol.version + 1)))
    }

    @Test func theBoothPairingIsCreatedOnceAndResetReplacesTheSecret() {
        let secrets = InMemorySecretStore()
        let first = BoothPairingStore(store: secrets)
        #expect(first.pairing.secret.count == 32)
        #expect(first.pairing.name.hasPrefix("Booth "))
        let again = BoothPairingStore(store: secrets)
        #expect(again.pairing == first.pairing)

        let before = again.pairing
        again.reset()
        #expect(again.pairing.boothID == before.boothID)
        #expect(again.pairing.secret != before.secret)
        again.rename("  Sam's booth  ")
        #expect(BoothPairingStore(store: secrets).pairing == again.pairing)
        #expect(again.pairing.name == "Sam's booth")
    }

    @Test func resetFromOperatorModeReplacesTheSecretAndEmptiesTheConnectedList() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RemoteReset-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let fakes = FakeDevices()
        let env = AppEnvironment(usesFakeDevices: true, camera: fakes.camera, preview: fakes.preview,
                                 recorder: fakes.recorder, printer: fakes.printer, store: EventStore(rootURL: root), fakes: fakes,
                                 pocCamera: CameraController(), pocHDMI: HDMICapture(), pocGIF: GIFMaker(),
                                 pairingSecrets: InMemorySecretStore())
        env.remoteServer.showPreviewRemotes([.init(id: UUID(), name: "Sam's iPhone", since: Date())])
        let before = env.boothPairing.pairing
        env.resetRemotePairing()
        #expect(env.boothPairing.pairing.boothID == before.boothID)
        #expect(env.boothPairing.pairing.secret != before.secret)
        #expect(env.remoteServer.connected.isEmpty)
        #expect(env.remoteHost.snapshot().boothName == before.name)
    }

    @Test func theKeychainKeepsASecret() {
        let keychain = KeychainSecretStore(service: "com.example.photobooth.tests.\(UUID().uuidString)")
        defer { keychain.delete("item") }
        #expect(keychain.read("item") == nil)
        #expect(keychain.write(Data([1, 2, 3]), for: "item"))
        #expect(keychain.write(Data([4, 5]), for: "item"))
        #expect(keychain.read("item") == Data([4, 5]))
        keychain.delete("item")
        #expect(keychain.read("item") == nil)
    }
}
