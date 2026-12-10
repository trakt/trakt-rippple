//
//  ActivityPollTests.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing
import UIKit

extension TraktUserSessionTests {
    /// The poll that runs every minute while the app is open. It is always about the signed-in user, so its 401
    /// starts a session check, and its 50x says Trakt may be down.
    @Suite("Activity poll")
    @MainActor
    struct ActivityPoll {
        private static var isSetUp = false
        private static let outageMessage = "Trakt may be down"

        private let token: Token
        private let poll = TraktStatusCheckManager.shared

        init() async {
            await SessionTestBench.reset()
            if !ActivityPoll.isSetUp {
                ActivityPoll.isSetUp = true
                poll.setup()
                // The tests ask for each poll themselves.
                poll.refreshTimer?.invalidate()
            }
            token = SessionTestBench.signIn(SessionTestBench.name("A"))
        }

        private var accessToken: String {
            return token.accessToken
        }

        /// Seconds until the next poll.
        private var nextPollIn: TimeInterval? {
            guard let timer = poll.refreshTimer, timer.isValid else { return nil }
            return timer.fireDate.timeIntervalSinceNow
        }

        @Test("Signed out, nothing is polled")
        func signedOut() async {
            SessionManager.shared.logout()
            await SessionTestBench.quiet()
            TraktStub.reset()

            poll.refresh()
            await SessionTestBench.settle()

            #expect(TraktStub.calls(to: .activityPoll).isEmpty)
        }

        // MARK: - A refused token

        @Test("A 401 checks the session through the settings, once a minute at most")
        func refusalChecksTheSession() async {
            TraktStub.on(.activityPoll) { _, _ in .status(401) }

            poll.refresh()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .settings).count == 1 })
            await SessionTestBench.quiet()
            poll.refresh()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .activityPoll).count == 2 })
            await SessionTestBench.quiet()

            #expect(TraktStub.log == ["poll \(accessToken)", "settings \(accessToken)", "poll \(accessToken)"])
            #expect(SessionManager.shared.token?.accessToken == accessToken)
            #expect(SessionTestBench.alertTitle == nil)
        }

        @Test("A 401 with both tokens refused ends the session while the app is open")
        func refusalEndsADeadSession() async {
            TraktStub.on(.activityPoll) { _, _ in .status(401) }
            TraktStub.on(.settings) { _, _ in .status(401) }
            TraktStub.on(.tokenRefresh) { _, _ in .status(400, body: TraktStub.invalidGrantBody) }

            poll.refresh()

            #expect(await SessionTestBench.eventually { SessionTestBench.alertTitle == "Logged Out" })
            #expect(SessionManager.shared.isLoggedOut)
            #expect(TraktStub.calls(to: .tokenRefresh).count == 1)
        }

        @Test("A 401 with a token that can be refreshed recovers the session without a word")
        func refusalRecoversTheSession() async {
            let newAccessToken = SessionTestBench.name("B")
            TraktStub.on(.activityPoll) { [accessToken] call, _ in call.bearer == accessToken ? .status(401) : .status(200, body: TraktStub.activitiesBody) }
            TraktStub.on(.settings) { [accessToken] call, _ in
                call.bearer == accessToken ? .status(401) : .status(200, body: TraktStub.settingsBody(for: call.bearer))
            }
            TraktStub.on(.tokenRefresh) { _, _ in .status(200, body: TraktStub.tokenBody(newAccessToken)) }

            poll.refresh()

            #expect(await SessionTestBench.eventually { SessionManager.shared.token?.accessToken == newAccessToken })
            await SessionTestBench.quiet()
            #expect(SessionTestBench.alertTitle == nil)
            #expect(TraktStub.calls(to: .tokenRefresh).count == 1)
        }

        // MARK: - Trakt is down

        @Test("A 503 shows the outage toast and slows the poll to 2 minutes")
        func outage() async {
            TraktStub.on(.activityPoll) { _, _ in .status(503) }

            poll.refresh()

            #expect(await SessionTestBench.eventually { SessionTestBench.toastCount(ActivityPoll.outageMessage) == 1 })
            #expect(TraktStub.calls(to: .activityPoll).count == 3)
            #expect(nextPollIn.map { $0 > 100 && $0 <= 120 } == true)
            #expect(SessionManager.shared.token?.accessToken == accessToken)
        }

        @Test("While the 503 lasts the same toast stays, with no second one in its place")
        func outageLasts() async {
            TraktStub.on(.activityPoll) { _, _ in .status(503) }
            poll.refresh()
            #expect(await SessionTestBench.eventually { SessionTestBench.toastCount(ActivityPoll.outageMessage) == 1 })
            let toast = SessionTestBench.toasts(ActivityPoll.outageMessage).first

            poll.refresh()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .activityPoll).count == 6 })
            await SessionTestBench.quiet()

            #expect(SessionTestBench.toasts(ActivityPoll.outageMessage).count == 1)
            #expect(SessionTestBench.toasts(ActivityPoll.outageMessage).first === toast)
            #expect(nextPollIn.map { $0 > 100 && $0 <= 120 } == true)
        }

        @Test("The first good answer removes the toast and the poll is back to once a minute")
        func recovery() async {
            TraktStub.on(.activityPoll) { _, _ in .status(503) }
            poll.refresh()
            #expect(await SessionTestBench.eventually { SessionTestBench.toastCount(ActivityPoll.outageMessage) == 1 })

            TraktStub.on(.activityPoll) { _, _ in .status(200, body: TraktStub.activitiesBody) }
            poll.refresh()

            #expect(await SessionTestBench.eventually { SessionTestBench.toastCount(ActivityPoll.outageMessage) == 0 })
            #expect(nextPollIn.map { $0 > 40 && $0 <= 60 } == true)
        }

        @Test("No connection shows no toast and keeps polling once a minute")
        func offline() async {
            TraktStub.on(.activityPoll) { _, _ in .noAnswer(.notConnectedToInternet) }

            poll.refresh()
            #expect(await SessionTestBench.eventually { TraktStub.calls(to: .activityPoll).count == 3 })
            await SessionTestBench.quiet()

            #expect(SessionTestBench.toastCount(ActivityPoll.outageMessage) == 0)
            #expect(nextPollIn.map { $0 > 40 && $0 <= 60 } == true)
        }

        @Test("Signing out removes the toast at once, and a 503 that arrives later can't bring it back")
        func signOutDuringOutage() async {
            TraktStub.on(.activityPoll) { _, _ in .status(503) }
            poll.refresh()
            #expect(await SessionTestBench.eventually { SessionTestBench.toastCount(ActivityPoll.outageMessage) == 1 })
            TraktStub.on(.activityPoll) { _, _ in .status(503, after: 0.3) }
            poll.refresh()

            UIApplication.shared.switchToLogin()

            #expect(await SessionTestBench.eventually(within: 1) { SessionTestBench.toastCount(ActivityPoll.outageMessage) == 0 })
            // The late 503 has been handled once its 2 minutes are on the clock.
            #expect(await SessionTestBench.eventually(within: 8) { nextPollIn.map { $0 > 100 } == true })
            #expect(TraktStub.calls(to: .activityPoll).count == 6)
            await SessionTestBench.settle()
            #expect(SessionTestBench.toastCount(ActivityPoll.outageMessage) == 0)
        }
    }
}
