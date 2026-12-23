import ObjectiveC
import UIKit

/// Which way the interface faces. The booth faces the way the Operator set (`BoothOrientation`); Operator Mode is always portrait on a phone-sized screen, where a landscape settings
/// list is only a few rows tall, and faces the booth's way on an iPad.
@MainActor
enum OrientationPolicy {
    /// Read by `AppDelegate` whenever UIKit asks. Nil until the first question or `update`.
    private static var allowed: UIInterfaceOrientationMask?
    /// The app opens on an Operator screen (the Remote role): `allowed(for:)` answers from the
    /// window until the first `update`, since a rotation requested during launch is ignored.
    private static var operatorFacingAtLaunch = false

    /// A screen whose shorter side is under this is a phone (every iPad's is at least 744 pt).
    nonisolated static let phoneShortSide: CGFloat = 600

    /// - Parameters:
    ///   - inSession: a guest is using the booth. An automatic booth then keeps facing `current`, so a
    ///     tilted phone or a bumped stand can't turn the screen during a countdown.
    ///   - current: the way the interface faces now.
    static func mask(operatorMode: Bool, screenShortSide: CGFloat, booth: BoothOrientation,
                     inSession: Bool = false, current: UIInterfaceOrientation = .unknown) -> UIInterfaceOrientationMask {
        let isPhone = screenShortSide < phoneShortSide
        if operatorMode && isPhone { return .portrait }
        // A phone with Face ID never turns upside down; an iPad in a stand may need its port at the top.
        let portrait: UIInterfaceOrientationMask = isPhone ? .portrait : [.portrait, .portraitUpsideDown]
        switch booth {
        case .portrait: return portrait
        case .landscape: return .landscape
        case .automatic:
            guard inSession, !operatorMode else { return portrait.union(.landscape) }
            if current.isPortrait { return portrait }
            return current.isLandscape ? .landscape : portrait.union(.landscape)
        }
    }

    /// Whether the scene keeps the way it faces now: the mask allows one way up (portrait or landscape)
    /// and the interface already faces it. iPadOS 27 ignores the mask itself but honours this lock
    /// (`OrientationLock`), so an iPad can't turn during a Session. It can't turn an iPad that faces the
    /// wrong way either; turning the iPad by hand does, and then it holds.
    static func locks(_ mask: UIInterfaceOrientationMask, current: UIInterfaceOrientation) -> Bool {
        let oneWayUp = mask.isSubset(of: [.portrait, .portraitUpsideDown]) || mask.isSubset(of: .landscape)
        return oneWayUp && mask.allows(current)
    }

    /// What the root view controller answers for `prefersInterfaceOrientationLocked`.
    fileprivate(set) static var locksScene = false

    static func launchOperatorFacing() { operatorFacingAtLaunch = true }

    /// What `AppDelegate` tells UIKit for this window.
    static func allowed(for window: UIWindow?) -> UIInterfaceOrientationMask {
        if let allowed, !operatorFacingAtLaunch { return allowed }
        let scene = window?.windowScene ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let bounds = scene?.screen.bounds else { return allowed ?? .allButUpsideDown }
        let short = min(bounds.width, bounds.height)
        let mask = mask(operatorMode: operatorFacingAtLaunch, screenShortSide: short, booth: .current(screenShortSide: short))
        allowed = mask
        return mask
    }

    /// Turns the interface for the current mode if it faces the wrong way. Call again when the
    /// scene becomes active: a request made while it's still launching is ignored.
    static func update(operatorMode: Bool, inSession: Bool = false) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        operatorFacingAtLaunch = false
        let bounds = scene.screen.bounds
        let short = min(bounds.width, bounds.height)
        let current = scene.effectiveGeometry.interfaceOrientation
        let mask = mask(operatorMode: operatorMode, screenShortSide: short, booth: .current(screenShortSide: short),
                        inSession: inSession, current: current)
        if mask != allowed {
            allowed = mask
            // Also lets an automatic booth catch up with a device that turned during a Session.
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        }
        let locks = locks(mask, current: current)
        for root in scene.windows.compactMap(\.rootViewController) { OrientationLock.install(on: root) }
        if locks != locksScene {
            locksScene = locks
            scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfPrefersInterfaceOrientationLocked() }
        }
        guard !mask.allows(current), scene.activationState == .foregroundActive else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}

/// SwiftUI's root `UIHostingController` doesn't let the app override `prefersInterfaceOrientationLocked`,
/// so the root controller's own class gets an override answering `OrientationPolicy.locksScene`. It is
/// added only where that class doesn't already implement it, and once per class.
@MainActor
enum OrientationLock {
    private static var installed = Set<ObjectIdentifier>()

    static func install(on controller: UIViewController) {
        guard let cls = object_getClass(controller), installed.insert(ObjectIdentifier(cls)).inserted else { return }
        let selector = #selector(getter: UIViewController.prefersInterfaceOrientationLocked)
        let answer: @convention(block) (UIViewController) -> Bool = { _ in
            MainActor.assumeIsolated { OrientationPolicy.locksScene }
        }
        class_addMethod(cls, selector, imp_implementationWithBlock(answer), "B@:")
    }
}

extension UIInterfaceOrientationMask {
    /// The mask lets the interface face `orientation` (`contains` would read `.portrait` as a mask).
    func allows(_ orientation: UIInterfaceOrientation) -> Bool {
        let own: UIInterfaceOrientationMask
        switch orientation {
        case .portrait: own = .portrait
        case .portraitUpsideDown: own = .portraitUpsideDown
        case .landscapeLeft: own = .landscapeLeft
        case .landscapeRight: own = .landscapeRight
        default: return false
        }
        return isSuperset(of: own)
    }
}
