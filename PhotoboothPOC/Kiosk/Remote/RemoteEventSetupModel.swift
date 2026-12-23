import Foundation
import Observation

/// The Remote's Event setup screen: loads the booth's setup, holds the
/// Operator's edits, and saves them in one command. A refused Save keeps the edits, so the Operator
/// taps Save again once the booth is idle.
@Observable
@MainActor
final class RemoteEventSetupModel {
    enum Phase: Equatable {
        case loading
        case loaded
        /// No answer, or the booth's answer wasn't a setup.
        case failed(String)
    }

    struct Outcome: Equatable {
        var text: String
        /// `RemoteDashboard.outcomeValue`, for UI tests.
        var value: String
        var isError: Bool
    }

    private(set) var phase: Phase = .loading
    /// What the booth had when the screen loaded (or last saved).
    private(set) var form: RemoteEventSetupForm?
    /// The Operator's edits; equal to `form.setup` when there are none.
    var edited: RemoteEventSetup?
    private(set) var isSaving = false
    private(set) var outcome: Outcome?

    @ObservationIgnored private let source: any RemoteGallerySource

    init(source: any RemoteGallerySource) {
        self.source = source
    }

    var hasChanges: Bool {
        guard let form, let edited else { return false }
        return form.setup != edited
    }

    func load() async {
        phase = .loading
        switch await source.request(.eventSetup) {
        case .eventSetup(let form):
            self.form = form
            edited = form.setup
            phase = .loaded
        case nil:
            phase = .failed("No answer from the booth. Check the Wi-Fi and try again.")
        default:
            phase = .failed("The booth didn't send its setup. Update the app on both devices.")
        }
    }

    /// Sends the changed settings. On success the screen reloads what the booth now has; on a refusal
    /// or no answer the edits stay.
    func save() async {
        guard let form, let edited, hasChanges, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let command = RemoteCommand.updateEventSetup(RemoteEventSetupChange(eventID: form.eventID, base: form.setup, edited: edited))
        let result = await source.send(command)
        outcome = Outcome(text: RemoteDashboard.outcome(of: command, result), value: RemoteDashboard.outcomeValue(result),
                          isError: result?.isDone != true)
        if result?.isDone == true {
            await reloadKeepingOutcome()
        } else if case .refused(let refusal) = result, refusal.kind == .eventChanged {
            // Another Event's setup would be wrong to edit: start again from what the booth has now.
            await reloadKeepingOutcome()
        }
    }

    /// Throws away the edits.
    func revert() {
        edited = form?.setup
        outcome = nil
    }

    private func reloadKeepingOutcome() async {
        let kept = outcome
        await load()
        outcome = kept
    }
}
