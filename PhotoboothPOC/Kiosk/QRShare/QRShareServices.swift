import Foundation

/// The share site, its token and its uploader. `-screen` previews and `-qrCode` get an in-memory placeholder
/// token and `FakePhotoUploader`, so UI tests never touch the Keychain or the network.
@MainActor
enum QRShareServices {
    /// The in-app demo booth (`-remoteDemoBooth`) never reaches the site either.
    private static var isFake: Bool { KioskLaunch.screen != nil || KioskLaunch.fakeQRCode != nil || KioskLaunch.remoteDemoBooth }

    static let token: UploadToken = {
        guard isFake else { return UploadToken() }
        let token = UploadToken(store: InMemorySecretStore())
        // A placeholder only the fake uploader ever sees: never a real token.
        token.save("fake-upload-token-placeholder")
        return token
    }()

    static var site: URL? { isFake ? URL(string: "https://photos.example.com") : ShareSite.saved() }

    /// Both the address and the token are saved, so the booth can upload.
    static var isSetUp: Bool { site != nil && token.isSaved }

    static let uploader: any PhotoUploading = {
        if isFake { return FakePhotoUploader(fails: KioskLaunch.fakeQRCode == .fail) }
        let token = Self.token
        return ShareSiteUploader(site: { ShareSite.saved() }, token: { token.value })
    }()

    /// Whether Review uploads this Session's Composite and shows its QR code.
    static func offers(_ flow: SessionFlow) -> Bool {
        ReviewQRCodeRule.offers(event: flow.event, session: flow.activeSession, isSetUp: isSetUp)
    }
}

/// When Review shows a QR code (`Event.qrCodeOnReview`). Kept apart from the services so tests can check it.
enum ReviewQRCodeRule {
    /// A Photo Session's Review at an Event that turned it on, with the share site set up. Never a Protected
    /// Event, whatever it saved. A Test Session uploads too, so the Operator can check the site.
    static func offers(event: Event, session: SessionKind?, isSetUp: Bool) -> Bool {
        event.qrCodeOnReview && !event.isProtected && session == .photo && isSetUp
    }
}
