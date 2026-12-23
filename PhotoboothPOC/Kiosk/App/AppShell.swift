import Observation
import SwiftUI

/// What this device is: the photo booth, or the Operator's Remote for a paired booth.
enum AppRole: String, Sendable {
    case booth
    case remote
}

/// Where the role is kept. A launch that pins the role (`-role`, `-screen`, `-diagnostics`, the
/// unit-test host) neither reads nor saves it, so a test can't leave the device in Remote role.
struct AppRoleStore {
    static let key = "appRole"

    var defaults: UserDefaults = KioskLaunch.storage.defaults
    /// The role this launch is pinned to; nil when the stored role applies.
    var pinned: AppRole?

    static var forLaunch: AppRoleStore {
        let pinned: AppRole? = KioskLaunch.diagnostics || KioskLaunch.isHostingUnitTests ? .booth
            : KioskLaunch.role ?? KioskLaunch.screen.map { $0.isRemote ? .remote : .booth }
        return AppRoleStore(pinned: pinned)
    }

    var initial: AppRole {
        pinned ?? defaults.string(forKey: Self.key).flatMap(AppRole.init(rawValue:)) ?? .booth
    }

    func save(_ role: AppRole) {
        guard pinned == nil else { return }
        defaults.set(role.rawValue, forKey: Self.key)
    }
}

/// The app's top level: the booth's `AppEnvironment` or the Remote's `RemoteModel`, never both.
/// The Remote role builds no booth: no camera, Session flow, Print Queue, printer discovery or pairing.
@Observable
@MainActor
final class AppShell {
    private(set) var role: AppRole
    private(set) var booth: AppEnvironment?
    private(set) var remote: RemoteModel?

    @ObservationIgnored private let roleStore: AppRoleStore
    @ObservationIgnored private let makeBooth: () -> AppEnvironment
    @ObservationIgnored private let makeRemote: () -> RemoteModel

    init(roleStore: AppRoleStore, makeBooth: @escaping () -> AppEnvironment, makeRemote: @escaping () -> RemoteModel) {
        self.roleStore = roleStore
        self.makeBooth = makeBooth
        self.makeRemote = makeRemote
        role = roleStore.initial
        switch role {
        case .booth: attach(makeBooth())
        case .remote:
            // Built before the scene: UIKit's first question about orientation gets the Remote's answer.
            OrientationPolicy.launchOperatorFacing()
            attach(makeRemote())
        }
    }

    static func forLaunch() -> AppShell {
        AppShell(roleStore: .forLaunch, makeBooth: { AppEnvironment.forLaunch() }, makeRemote: { RemoteModel.forLaunch() })
    }

    /// "Use as remote" in Operator Mode. The booth stops listening, watching and running Sessions
    /// now; the camera adapters can't be torn down, so they're fully gone after a relaunch.
    func useAsRemote() {
        guard role == .booth else { return }
        booth?.shutDown()
        booth = nil
        attach(makeRemote())
        role = .remote
        roleStore.save(.remote)
    }

    /// "Use as booth" on the Remote: a fresh booth, started when its root view appears.
    func useAsBooth() {
        guard role == .remote else { return }
        remote?.stop()
        remote = nil
        attach(makeBooth())
        role = .booth
        roleStore.save(.booth)
    }

    private func attach(_ env: AppEnvironment) {
        env.onUseAsRemote = { [weak self] in self?.useAsRemote() }
        booth = env
    }

    private func attach(_ model: RemoteModel) {
        model.onUseAsBooth = { [weak self] in self?.useAsBooth() }
        remote = model
    }
}

/// The booth's kiosk or the Remote, for the current role.
struct AppRootView: View {
    let shell: AppShell

    var body: some View {
        if let env = shell.booth {
            KioskRootView()
                .environment(env)
                // A new booth gets a new view, so its `.task { start() }` runs.
                .id(ObjectIdentifier(env))
        } else if let model = shell.remote {
            RemoteRootView()
                .environment(model)
                .id(ObjectIdentifier(model))
        }
    }
}
