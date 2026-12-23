import SwiftUI
import UIKit

/// What a guest is sharing: a Composite JPEG now, a GIF for GIF Sessions. Review (and the GIF
/// review) hand one to `ShareButton` / `ShareOptionsView`.
struct ShareItem: Equatable, Sendable {
    var fileURL: URL
    var kind: ShareRecord.Kind

    var fileName: String { fileURL.lastPathComponent }
    /// "photo" or "GIF", for guest copy.
    var noun: String { kind == .gif ? "GIF" : "photo" }
}

/// Where the share UI starts. Only `-screen shareOptions` / `shareEmail` start anywhere else.
enum ShareStage: Equatable {
    case options, email, sent

    static var preview: ShareStage? {
        switch KioskLaunch.screen {
        case .shareOptions: return .options
        case .shareEmail: return .email
        case .shareSent: return .sent
        default: return nil
        }
    }
}

extension ShareItem {
    /// The item for the Composite on Review: its saved JPEG, or (if saving failed, it was sealed
    /// as a rescue copy, or in a `-screen` preview) the rendered image written to the Session
    /// scratch folder, which is emptied when the Session ends.
    @MainActor
    static func composite(of flow: SessionFlow) -> ShareItem? {
        if let url = flow.currentComposite?.fileURL, url.pathExtension != SealedFile.fileExtension,
           FileManager.default.fileExists(atPath: url.path) {
            return ShareItem(fileURL: url, kind: .photo)
        }
        guard let data = (flow.compositeImage ?? flow.lastShotImage)?.jpegData(compressionQuality: 0.92) else { return nil }
        let folder = flow.store.sessionScratchURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(UUID().uuidString).jpg")
        guard (try? data.write(to: url, options: [.atomic, .completeFileProtection])) != nil else { return nil }
        return ShareItem(fileURL: url, kind: .photo)
    }
}

/// UIKit's share sheet with every activity except AirDrop excluded: no Save to Files, Mail,
/// Messages, Copy, or other apps that could expose an account.
///
/// iOS has no "AirDrop only" switch. Excluding every known type is as close as it gets; a
/// third-party Share Extension installed on the iPad could still appear, so keep the booth iPad free of them.
struct AirDropSheet: UIViewControllerRepresentable {
    let item: ShareItem
    /// Called when the sheet finishes (sent or cancelled).
    var onFinish: () -> Void

    static let excludedActivityTypes: [UIActivity.ActivityType] = {
        let system: [UIActivity.ActivityType] = [
            .addToReadingList, .assignToContact, .copyToPasteboard, .mail, .markupAsPDF, .message,
            .openInIBooks, .postToFacebook, .postToFlickr, .postToTencentWeibo, .postToTwitter,
            .postToVimeo, .postToWeibo, .print, .saveToCameraRoll, .sharePlay,
            .collaborationCopyLink, .collaborationInviteWithLink,
        ]
        let identifiers = [
            "com.apple.CloudDocsUI.AddToiCloudDrive", "com.apple.DocumentManagerUICore.SaveToFiles",
            "com.apple.mobilenotes.SharingExtension", "com.apple.reminders.RemindersEditorExtension",
            "com.apple.mobileslideshow.StreamShareService", "com.apple.Health.HealthShareExtension",
            "com.apple.freeform.sharingextension", "com.apple.SharingUI.CreatePDF",
        ].map(UIActivity.ActivityType.init(rawValue:))
        return system + identifiers
    }()

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [item.fileURL], applicationActivities: nil)
        controller.excludedActivityTypes = Self.excludedActivityTypes
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
