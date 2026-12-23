import Foundation
import Testing
@testable import PhotoboothPOC

struct RemoteDashboardTests {
    private let heard = Date(timeIntervalSince1970: 1_700_000_000)

    private func freshness(_ phase: BoothLink.Phase, after seconds: TimeInterval, heard: Date? = nil) -> RemoteDashboard.Freshness {
        RemoteDashboard.freshness(phase: phase, lastMessageAt: heard ?? self.heard, now: self.heard.addingTimeInterval(seconds))
    }

    @Test func updatesAgeIntoStaleThenLost() {
        #expect(freshness(.connected, after: 2.9) == .fresh)
        #expect(freshness(.connected, after: 3) == .stale(seconds: 3))
        #expect(freshness(.connected, after: 9.5) == .stale(seconds: 9))
        #expect(freshness(.connected, after: 10) == .lost(.noAnswer))
    }

    @Test func lostSaysWhyTheLinkIsDown() {
        #expect(freshness(.waiting(.notOnBoothWiFi), after: 12) == .lost(.notOnBoothWiFi))
        // A link that just dropped is stale for a moment, not lost.
        #expect(freshness(.waiting(.noAnswer), after: 4) == .stale(seconds: 4))
        // Retrying can't fix a rejected pairing, so it's lost straight away.
        #expect(freshness(.waiting(.pairingRejected), after: 0) == .lost(.pairingRejected))
        #expect(RemoteDashboard.freshness(phase: .connecting, lastMessageAt: nil, now: heard) == .lost(.noAnswer))
    }

    @Test func actionsNeedALiveLink() {
        #expect(RemoteDashboard.isConnected(phase: .connected, freshness: .stale(seconds: 5)))
        #expect(!RemoteDashboard.isConnected(phase: .connected, freshness: .lost(.noAnswer)))
        #expect(!RemoteDashboard.isConnected(phase: .waiting(.noAnswer), freshness: .stale(seconds: 4)))
    }

    @Test func onlyAChangeIntoRedAlerts() {
        #expect(RemoteDashboard.turnedRed(from: .green, to: .red))
        #expect(RemoteDashboard.turnedRed(from: .yellow, to: .red))
        #expect(!RemoteDashboard.turnedRed(from: nil, to: .red))
        #expect(!RemoteDashboard.turnedRed(from: .red, to: .red))
        #expect(!RemoteDashboard.turnedRed(from: .red, to: .yellow))
    }

    @Test func sessionActionsShowWhyTheyAreOff() {
        var snapshot = BoothSnapshot.sample(boothName: "Booth A")
        #expect(RemoteDashboard.sessionBlocker(snapshot, connected: false) == "Not connected to the booth")
        #expect(RemoteDashboard.sessionBlocker(snapshot, connected: true) == "A Session is in progress")
        snapshot.sessionBlocker = nil
        #expect(RemoteDashboard.sessionBlocker(snapshot, connected: true) == nil)
    }

    @Test func finishIsOffWithTheBoothsReason() {
        var snapshot = BoothSnapshot.sample(boothName: "Booth A")
        snapshot.finishAction = nil
        snapshot.finishBlocker = .testSessionRunning
        #expect(RemoteDashboard.finishBlocker(snapshot, connected: true) == "A Test Session is running")
        #expect(RemoteDashboard.finishConfirmation(snapshot) == nil)
        snapshot.finishAction = .cancel
        snapshot.finishBlocker = nil
        #expect(RemoteDashboard.finishBlocker(snapshot, connected: true) == nil)
        #expect(RemoteDashboard.finishBlocker(snapshot, connected: false) == "Not connected to the booth")
    }

    @Test func finishAsksOnlyBeforeReview() {
        var snapshot = BoothSnapshot.sample(boothName: "Booth A")
        snapshot.finishAction = .cancel
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.asksFirst == true)
        #expect(RemoteDashboard.finishButtonTitle(snapshot) == "Cancel Session")
        for action in [RemoteFinish.done, .closeShareThenDone, .keepMessage, .skipThankYou] {
            snapshot.finishAction = action
            #expect(RemoteDashboard.finishConfirmation(snapshot)?.asksFirst == false)
            #expect(RemoteDashboard.finishButtonTitle(snapshot) == "Finish → Attract")
        }
        snapshot.finishAction = nil
        #expect(RemoteDashboard.finishButtonTitle(snapshot) == "Finish Session")
    }

    @Test func finishConfirmationSaysWhatWillHappen() {
        var snapshot = BoothSnapshot.sample(boothName: "Booth A")
        snapshot.finishAction = .cancel
        #expect(RemoteDashboard.finishConfirmation(snapshot)
                == .init(button: "Cancel Session", message: "Nothing is saved or printed, as if the guest tapped Start over.",
                         isDestructive: true))
        snapshot.now = .init(screen: "review", session: .photo, preset: .collage, isTest: false, shot: 3)
        snapshot.finishAction = .done
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.message
                == "The photo is saved and sent to print, as if the guest tapped Done. The booth skips Thank you.")
        snapshot.printingEnabled = false
        snapshot.finishAction = .closeShareThenDone
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.message
                == "The guest's share screen closes. The photo is saved, as if they tapped Done. The booth skips Thank you.")
        snapshot.now = .init(screen: "gifReview", session: .gif, preset: .boomerang, isTest: false, shot: 0)
        snapshot.finishAction = .done
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.message == "The GIF is kept, as if the guest tapped Done. The booth skips Thank you.")
        snapshot.finishAction = .keepMessage
        #expect(RemoteDashboard.finishConfirmation(snapshot)?.message == "The Message is kept, as if the guest tapped Done. The booth skips Thank you.")
        #expect(RemoteDashboard.outcome(of: .finishSession, .ok) == "Session finished")
        #expect(RemoteDashboard.outcome(of: .finishSession, .refused(.noSession)) == "Refused: No guest Session is running")
    }

    @Test func everyReplyIsShown() {
        #expect(RemoteDashboard.outcome(of: .pauseQueue, .ok) == "Printing paused")
        #expect(RemoteDashboard.outcome(of: .startTestSession(.gif), .ok) == "Started a GIF Test Session")
        #expect(RemoteDashboard.outcome(of: .startSession(.collage), .refused(.operatorModeOpen))
                == "Refused: Operator Mode is open at the booth")
        #expect(RemoteDashboard.outcome(of: .clearQueue, nil).hasPrefix("No answer from the booth"))
    }

    @Test func nowReadsWhatTheBoothIsDoing() {
        var snapshot = BoothSnapshot.sample(boothName: "Booth A")
        #expect(RemoteDashboard.now(snapshot) == "Collage · Countdown · Shot 2")
        snapshot.now = .init(screen: "review", session: .gif, preset: nil, isTest: true, shot: 4)
        #expect(RemoteDashboard.now(snapshot) == "Test Session · GIF · Review")
        snapshot.now = .init(screen: "attract", session: nil, preset: nil, isTest: false, shot: 0)
        #expect(RemoteDashboard.now(snapshot) == "Attract Screen · waiting for guests")
        snapshot.mode = .operatorMode
        #expect(RemoteDashboard.now(snapshot) == "Operator Mode is open at the booth")
    }

    @Test func aWaitingPrintShowsItsPlaceAndWait() {
        let rows = BoothSnapshot.sample(boothName: "Booth A").queue.prints
        #expect(RemoteDashboard.placeInLine(rows[0]) == nil)
        #expect(RemoteDashboard.placeInLine(rows[1]) == "#2 in line · about 2 min")
    }
}
