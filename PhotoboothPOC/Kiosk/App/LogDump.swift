import AVFoundation
import Foundation
import Network
import Observation
import UIKit

/// Sends the booth's logs to `scripts/log-server.py` on a Mac on the same network, so a device
/// that isn't plugged in can still be debugged. The server advertises itself over Bonjour as
/// `_pb-logs._tcp`; an address typed by the Operator (`host:port`) works too.
///
/// The upload is one HTTP POST of a JSON document: device and app details, the booth's state,
/// the camera log (`Documents/camera-log.txt`, which includes every guest screen change) and the
/// Event log.
@Observable
@MainActor
final class LogDump {
    static let serviceType = "_pb-logs._tcp"
    static let addressKey = "logServerAddress"

    struct Server: Identifiable, Hashable {
        let name: String
        let endpoint: NWEndpoint
        var id: String { name }
    }

    enum State: Equatable {
        case idle, sending
        case sent(String)
        case failed(String)
    }

    private(set) var servers: [Server] = []
    private(set) var state: State = .idle
    @ObservationIgnored private var browser: NWBrowser?

    /// Starts looking for log servers on the network.
    func browse() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.servers = results.compactMap { result in
                    guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                    return Server(name: name, endpoint: result.endpoint)
                }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
    }

    /// An endpoint for an Operator-typed `host:port` (port 8765 when left out).
    static func endpoint(forAddress address: String) -> NWEndpoint? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
        let port = parts.count == 2 ? UInt16(parts[1]) : 8765
        guard let port, let nwPort = NWEndpoint.Port(rawValue: port), !parts[0].isEmpty else { return nil }
        return .hostPort(host: NWEndpoint.Host(parts[0]), port: nwPort)
    }

    /// Gathers the logs and posts them to `endpoint`.
    func send(to endpoint: NWEndpoint, from env: AppEnvironment) async {
        state = .sending
        let body = Self.report(from: env)
        let device = UIDevice.current.name
        do {
            let status = try await Self.post(body, path: "/logs", device: device, to: endpoint)
            state = (200..<300).contains(status)
                ? .sent("Sent \(ByteCountFormatter.string(fromByteCount: Int64(body.count), countStyle: .file))")
                : .failed("The server answered \(status)")
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - Report

    /// The JSON document the server saves.
    static func report(from env: AppEnvironment) -> Data {
        let device = UIDevice.current
        let bundle = Bundle.main
        let screen = env.flow.screen
        var report: [String: Any] = [
            "sentAt": ISO8601DateFormatter().string(from: Date()),
            "device": [
                "name": device.name,
                "model": deviceModel(),
                "system": "\(device.systemName) \(device.systemVersion)",
                "idiom": device.userInterfaceIdiom == .pad ? "pad" : device.userInterfaceIdiom == .phone ? "phone" : "other",
                "screen": "\(Int(UIScreen.main.bounds.width))×\(Int(UIScreen.main.bounds.height)) pt @\(Int(UIScreen.main.scale))x",
            ],
            "app": [
                "version": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
                "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
                "fakeDevices": env.usesFakeDevices,
            ],
            "booth": [
                "screen": screen.name,
                "statusLevel": env.statusLevel.accessibilityName,
                "camera": env.camera.connection.rawValue,
                "cameraMode": env.switchingCamera.map { $0.appliedMode.rawValue } ?? "-",
                "fallbackActive": env.switchingCamera?.isFallbackCamera ?? false,
                "guestbookAvailable": env.recorder.isAvailable,
                "previewSource": String(describing: env.preview.activeSource),
                "event": env.store.event.name,
                "countdownSounds": env.store.event.countdownSounds,
                "poseHints": env.store.event.poseHints,
                "health": String(describing: env.deviceHealth),
            ],
            "cameraLog": tail(of: cameraLogURL, maxBytes: 3_000_000),
            "eventLog": tail(of: env.store.eventLog.url, maxBytes: 1_000_000),
        ]
        if let audio = audioSummary() { report["audio"] = audio }
        return (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// `Documents/camera-log.txt`, or the test sandbox's (`SandboxLog`).
    static var cameraLogURL: URL { KioskLaunch.storage.cameraLogURL }

    /// The last `maxBytes` of a text file ("" when it's missing).
    private static func tail(of url: URL?, maxBytes: Int) -> String {
        guard let url, let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// The audio session's category and route: countdown sounds and Guestbook playback depend on them.
    private static func audioSummary() -> [String: String]? {
        let session = AVAudioSession.sharedInstance()
        return [
            "category": session.category.rawValue,
            "mode": session.mode.rawValue,
            "options": String(session.categoryOptions.rawValue),
            "outputs": session.currentRoute.outputs.map { "\($0.portType.rawValue) \($0.portName)" }.joined(separator: ", "),
            "outputVolume": String(format: "%.2f", session.outputVolume),
        ]
    }

    // MARK: - HTTP over Network.framework

    enum UploadError: LocalizedError {
        case noResponse, timedOut
        var errorDescription: String? {
            switch self {
            case .noResponse: return "The server closed the connection without answering"
            case .timedOut: return "The server didn't answer in time"
            }
        }
    }

    /// One HTTP/1.1 POST, written straight onto a TCP connection (a Bonjour endpoint has no URL).
    /// Returns the response's status code.
    static func post(_ body: Data, path: String, device: String, to endpoint: NWEndpoint,
                     timeout: Duration = .seconds(20)) async throws -> Int {
        let connection = NWConnection(to: endpoint, using: .tcp)
        let head = "POST \(path) HTTP/1.1\r\nHost: photobooth-logs\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nX-Device-Name: \(device.replacingOccurrences(of: "\r\n", with: " "))\r\n"
            + "Connection: close\r\n\r\n"
        let request = Data(head.utf8) + body
        return try await withThrowingTaskGroup(of: Int.self) { group in
            group.addTask {
                try await withTaskCancellationHandler {
                    try await exchange(request, on: connection)
                } onCancel: {
                    connection.cancel()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw UploadError.timedOut
            }
            defer { group.cancelAll(); connection.cancel() }
            return try await group.next()!
        }
    }

    private static func exchange(_ request: Data, on connection: NWConnection) async throws -> Int {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
            let once = ResumeOnce(continuation)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: request, completion: .contentProcessed { error in
                        if let error { return once.resume(throwing: error) }
                        receiveStatus(on: connection, buffer: Data(), once: once)
                    })
                case .failed(let error), .waiting(let error):
                    once.resume(throwing: error)
                default:
                    break
                }
            }
            connection.start(queue: .global(qos: .userInitiated))
        }
    }

    private static func receiveStatus(on connection: NWConnection, buffer: Data, once: ResumeOnce) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            // "HTTP/1.1 200 OK\r\n…"
            if let line = String(decoding: buffer, as: UTF8.self).split(separator: "\r\n").first,
               line.hasPrefix("HTTP/"), let code = line.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) {
                return once.resume(returning: code)
            }
            if let error { return once.resume(throwing: error) }
            if isComplete { return once.resume(throwing: UploadError.noResponse) }
            receiveStatus(on: connection, buffer: buffer, once: once)
        }
    }
}

/// Resumes a continuation exactly once, whichever callback gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Int, Error>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Int, Error>) { self.continuation = continuation }

    func resume(returning value: Int) { take()?.resume(returning: value) }
    func resume(throwing error: Error) { take()?.resume(throwing: error) }

    private func take() -> CheckedContinuation<Int, Error>? {
        lock.lock(); defer { lock.unlock() }
        let c = continuation
        continuation = nil
        return c
    }
}
