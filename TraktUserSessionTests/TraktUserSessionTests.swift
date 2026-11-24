//
//  TraktUserSessionTests.swift
//  TraktUserSessionTests
//
//  Created by Kevin Cador on 24/11/2026.
//  Copyright © Trakt. All rights reserved.
//

import Foundation
@testable import Rippple
import Testing

/// The Trakt user session: login, sign-out, token refresh and the settings fetch that judges the session. These flows
/// can't be checked by hand: they depend on a day-old token, on what Trakt answers and on the order answers arrive in.
///
/// The tests share the app's session, so they run one at a time. They only run from their own scheme, which gives the
/// app a session store of its own.
@Suite(.serialized, .enabled(if: KeychainStore.usesTestStore, "Run from the TraktUserSessionTests scheme"), SessionTestScope())
@MainActor
struct TraktUserSessionTests {
    init() async {
        await SessionTestBench.reset()
    }

    /// The profile can only come from the stub: Trakt knows nothing of this token.
    @Test("Requests are answered by the stub, not by Trakt")
    func requestsEndAtTheStub() async {
        let token = SessionTestBench.signIn(SessionTestBench.name("A"), hasCachedProfile: false)

        SessionManager.shared.wakeUp { _ in }

        #expect(await SessionTestBench.eventually { UserManager.shared.currentUser == SessionTestBench.profile(of: token.accessToken) })
        #expect(TraktStub.log == ["settings \(token.accessToken)"])
    }
}
