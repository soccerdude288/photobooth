import Foundation
import Network
import Testing
@testable import PhotoboothPOC

/// Waits in real time (the link runs on real sockets) until `condition` holds.
@MainActor
private func eventually(within timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

private func freshDefaults() -> UserDefaults {
    UserDefaults(suiteName: "RemoteRoleTests-\(UUID().uuidString)")!
}

/// Short enough that a reconnect fits well inside `eventually`.
private let fastTiming = BoothLink.Timing(backoff: [.milliseconds(100)], silence: .seconds(3), connecting: .seconds(3),
                                          poll: .milliseconds(20), sendTimeout: .milliseconds(300))

/// A booth (real router, flow and queue on fakes) listening on loopback, without Bonjour.
@MainActor
private final class LoopbackBooth {
    let flow = FlowHarness()
    let server: RemoteServer
    var pairing: BoothPairing

    init(name: String) {
        pairing = BoothPairing.generate(name: name)
        let router = KioskRouter(flow: flow.flow, store: flow.store, clock: flow.clock)
        let host = RemoteHost(router: router, flow: flow.flow, queue: flow.queue, store: flow.store,
                              health: { DeviceHealth() }, boothName: { [pairing] in pairing.name })
        server = RemoteServer(host: host, advertises: false)
    }

    /// Starts listening (again) and returns where: a relaunched booth gets a new port.
    func start() async -> NWEndpoint? {
        server.start(pairing: pairing)
        guard await eventually({ self.server.port != nil }), let port = server.port.flatMap(NWEndpoint.Port.init(rawValue:)) else {
            return nil
        }
        return .hostPort(host: "127.0.0.1", port: port)
    }

    func tearDown() {
        server.stop()
        try? FileManager.default.removeItem(at: flow.store.rootURL)
    }
}

@MainActor
struct AppRoleTests {
    @Test func theStoredRoleOpensUnlessTheLaunchPinsOne() {
        let defaults = freshDefaults()
        let store = AppRoleStore(defaults: defaults)
        #expect(store.initial == .booth)
        store.save(.remote)
        #expect(AppRoleStore(defaults: defaults).initial == .remote)

        let pinned = AppRoleStore(defaults: defaults, pinned: .booth)
        #expect(pinned.initial == .booth)
        pinned.save(.booth)
        #expect(defaults.string(forKey: AppRoleStore.key) == "remote")
    }

    @Test func switchingToRemoteReleasesTheBoothAndBackBuildsAFreshOne() {
        let defaults = freshDefaults()
        var built: [AppEnvironment] = []
        let shell = AppShell(roleStore: AppRoleStore(defaults: defaults), makeBooth: {
            let env = AppEnvironment.forLaunch()
            built.append(env)
            return env
        }, makeRemote: { RemoteModel(secrets: InMemorySecretStore(), defaults: defaults, discovery: BoothDiscovery(browses: false)) })
        #expect(shell.role == .booth)
        weak var firstBooth = shell.booth
        #expect(firstBooth != nil)

        firstBooth?.onUseAsRemote()
        #expect(shell.role == .remote)
        #expect(shell.booth == nil)
        #expect(shell.remote != nil)
        #expect(defaults.string(forKey: AppRoleStore.key) == "remote")
        built.removeAll()
        #expect(firstBooth == nil)

        shell.remote?.onUseAsBooth()
        #expect(shell.role == .booth)
        #expect(shell.remote == nil)
        #expect(shell.booth != nil)
        #expect(shell.booth !== firstBooth)
        #expect(defaults.string(forKey: AppRoleStore.key) == "booth")
    }
}

@MainActor
struct RemotePairingsTests {
    @Test func aPhoneKeepsSeveralBoothsAndRescanningReplacesOne() {
        let secrets = InMemorySecretStore()
        let store = RemotePairingsStore(store: secrets)
        #expect(store.pairings.isEmpty)
        let a = BoothPairing.generate(name: "Booth A")
        let b = BoothPairing.generate(name: "Booth B")
        store.add(a)
        store.add(b)
        let resetA = BoothPairing.generate(boothID: a.boothID, name: "Booth A renamed")
        store.add(resetA)
        #expect(store.pairings == [resetA, b])
        #expect(RemotePairingsStore(store: secrets).pairings == [resetA, b])

        store.remove(a.boothID)
        #expect(RemotePairingsStore(store: secrets).pairings == [b])
    }

    @Test func thePhonesNameDefaultsToItsModelAndAKeptSuffix() {
        let defaults = freshDefaults()
        let names = RemoteDeviceName(defaults: defaults, model: "iPhone")
        let name = names.current
        #expect(name.hasPrefix("iPhone "))
        #expect(name.count == "iPhone ".count + 4)
        #expect(names.current == name)
        names.set("  Sam's iPhone ")
        #expect(names.current == "Sam's iPhone")
        names.set("")
        #expect(names.current == name)
    }

    @Test func pairingTakesOnlyABoothsCode() {
        let model = RemoteModel(secrets: InMemorySecretStore(), defaults: freshDefaults(), discovery: BoothDiscovery(browses: false))
        #expect(model.pair(code: "https://example.com") == .failure(.notAPairingCode))
        let booth = BoothPairing.generate(name: "Booth A")
        let future = RemotePairingLink.url(for: booth).absoluteString.replacingOccurrences(of: "v=\(RemoteProtocol.version)", with: "v=\(RemoteProtocol.version + 1)")
        #expect(model.pair(code: future) == .failure(.unsupportedVersion(RemoteProtocol.version + 1)))
        #expect(model.pairings.pairings.isEmpty)
        #expect(model.pair(code: " \(RemotePairingLink.url(for: booth).absoluteString)\n") == .success(booth))
        #expect(model.pairings.pairings == [booth])
    }
}

/// Stands in for a check with two devices: real `RemoteServer`s on 127.0.0.1, found
/// through `BoothDiscovery.publish` instead of Bonjour.
@Suite(.serialized)
@MainActor
struct BoothLinkTests {
    @Test func theRemoteReconnectsWhenTheBoothComesBackOnANewPort() async throws {
        let booth = LoopbackBooth(name: "Booth A")
        defer { booth.tearDown() }
        let discovery = BoothDiscovery(browses: false)
        let link = BoothLink(pairing: booth.pairing, discovery: discovery, deviceName: { "Test iPhone" }, timing: fastTiming)
        defer { link.stop() }
        link.start()
        #expect(await eventually { link.phase == .waiting(.notOnBoothWiFi) })

        let first = try #require(await booth.start())
        discovery.publish(booth.pairing.boothID, at: first)
        #expect(await eventually { link.phase == .connected && link.snapshot?.boothName == "Booth A" })
        #expect(await eventually { booth.server.connected.map(\.name) == ["Test iPhone"] })
        #expect(await link.send(.pauseQueue) == .ok)

        // The booth app is killed: its service goes away with it.
        booth.server.stop()
        discovery.publish(booth.pairing.boothID, at: nil)
        #expect(await eventually { link.phase != .connected })
        #expect(link.snapshot?.queue.isPaused == true)

        // Relaunched, on a new port.
        let second = try #require(await booth.start())
        discovery.publish(booth.pairing.boothID, at: second)
        #expect(await eventually { link.phase == .connected && link.connections == 2 })
        #expect(await link.send(.resumeQueue) == .ok)
    }

    @Test func aPhoneWithSeveralPairingsConnectsToTheOneItPicks() async throws {
        let boothA = LoopbackBooth(name: "Booth A")
        let boothB = LoopbackBooth(name: "Booth B")
        defer { boothA.tearDown(); boothB.tearDown() }
        let discovery = BoothDiscovery(browses: false)
        let model = RemoteModel(secrets: InMemorySecretStore(), defaults: freshDefaults(), discovery: discovery, timing: fastTiming)
        defer { model.stop() }
        model.pair(code: RemotePairingLink.url(for: boothA.pairing).absoluteString)
        model.pair(code: RemotePairingLink.url(for: boothB.pairing).absoluteString)
        discovery.publish(boothA.pairing.boothID, at: try #require(await boothA.start()))
        discovery.publish(boothB.pairing.boothID, at: try #require(await boothB.start()))
        model.setActive(true)
        #expect(model.isFound(boothA.pairing.boothID) && model.isFound(boothB.pairing.boothID))

        model.open(boothB.pairing.boothID)
        #expect(await eventually { model.link?.phase == .connected && model.link?.snapshot?.boothName == "Booth B" })
        #expect(await model.link?.send(.pauseQueue) == .ok)
        #expect(boothB.flow.queue.isPaused)
        #expect(!boothA.flow.queue.isPaused)
        #expect(boothA.server.connected.isEmpty)

        model.open(boothA.pairing.boothID)
        #expect(await eventually { model.link?.snapshot?.boothName == "Booth A" && boothB.server.connected.isEmpty })
    }

    @Test func aResetPairingStopsTheLinkUntilTheNewCodeIsScanned() async throws {
        let booth = LoopbackBooth(name: "Booth A")
        defer { booth.tearDown() }
        let discovery = BoothDiscovery(browses: false)
        let model = RemoteModel(secrets: InMemorySecretStore(), defaults: freshDefaults(), discovery: discovery, timing: fastTiming)
        defer { model.stop() }
        model.pair(code: RemotePairingLink.url(for: booth.pairing).absoluteString)
        booth.pairing = BoothPairing.generate(boothID: booth.pairing.boothID, name: "Booth A")
        discovery.publish(booth.pairing.boothID, at: try #require(await booth.start()))
        model.setActive(true)
        model.open(booth.pairing.boothID)
        #expect(await eventually { model.link?.phase == .waiting(.pairingRejected) })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.link?.phase == .waiting(.pairingRejected))

        model.pair(code: RemotePairingLink.url(for: booth.pairing).absoluteString)
        #expect(await eventually { model.link?.phase == .connected })
    }

    @Test func anotherBoothOnTheNetworkMeansThisOneIsNotFound() async {
        let discovery = BoothDiscovery(browses: false)
        let link = BoothLink(pairing: .generate(), discovery: discovery, deviceName: { "Test iPhone" }, timing: fastTiming)
        defer { link.stop() }
        discovery.publish(UUID(), at: .hostPort(host: "127.0.0.1", port: 9))
        link.start()
        #expect(await eventually { link.phase == .waiting(.boothNotFound) })
    }

    @Test func aCommandTheBoothNeverAnswersGivesUp() async throws {
        // A listener with the right key that accepts the connection and never replies.
        let pairing = BoothPairing.generate()
        let listener = try NWListener(using: RemoteTLS.parameters(secret: pairing.secret))
        var accepted: [NWConnection] = []
        var ready = false
        listener.stateUpdateHandler = { state in
            MainActor.assumeIsolated { if case .ready = state { ready = true } }
        }
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated {
                accepted.append(connection)
                connection.start(queue: .main)
            }
        }
        listener.start(queue: .main)
        defer { listener.cancel(); accepted.forEach { $0.cancel() } }
        #expect(await eventually { ready && listener.port != nil })
        let client = RemoteClient(pairing: pairing, endpoint: .hostPort(host: "127.0.0.1", port: listener.port!),
                                  deviceName: "Test iPhone", appVersion: "test", sendTimeout: .milliseconds(200))
        defer { client.disconnect() }
        client.connect()
        #expect(await eventually { client.state == .connected })
        let began = ContinuousClock.now
        #expect(await client.send(.pauseQueue) == nil)
        #expect(ContinuousClock.now - began < .seconds(3))
        #expect(client.state == .connected)
    }
}
