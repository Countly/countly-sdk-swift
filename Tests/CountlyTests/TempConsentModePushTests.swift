//
//  TempConsentModePushTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// The push token that the server has from this device, which only the default
/// instance sends.
final class TempConsentModePushTests: TempConsentModeTestCase {

    /// Starts the default instance undecided, after a token was sent for its device ID.
    private func startWithASentToken(_ config: CountlyConfig) -> CountlyInstance {
        config.instanceName = Countly.defaultInstanceName
        let countly = start(config)
        core(of: countly).keyValueStore.pushTokenDeviceID = core(of: countly).modules.deviceID.deviceID
        return countly
    }

    private func sentTokenDeviceID(_ countly: CountlyInstance) -> String? {
        core(of: countly).keyValueStore.pushTokenDeviceID
    }

    /// A no takes the token back once, also when the server turned the requirement on
    /// during the run. Until then nothing is sent for it.
    func testCancelAllTakesTheTokenBackOnce() {
        for isRequiredLater in [false, true] {
            let config = undecidedConfig()
            config.requiresConsent = !isRequiredLater
            let countly = startWithASentToken(config)
            if isRequiredLater { applySettings(ServerConfigBuilder().consentRequired(true), to: countly) }
            settle()
            XCTAssertEqual(server.received("token_session").count, 0)
            server.forgetReceived()

            countly.consent.cancelAllConsents()
            waitForRequest("token_session")
            settle()
            XCTAssertEqual(server.queued.map(\.kind), ["consent", "location", "token_session"])
            XCTAssertEqual(server.queued.last?.parameters["ios_token"] as? String, "")
            XCTAssertEqual(server.queued.last?.parameters["device_id"] as? String, Self.deviceID)
            XCTAssertNil(sentTokenDeviceID(countly))

            server.forgetReceived()
            countly.deviceID.changeWithoutMerge("next_user")
            countly.consent.cancelAllConsents()
            waitForRequest("location")
            settle()
            XCTAssertEqual(server.queued.map(\.kind), ["consent", "location"], "the server has no token any more")
            endRun(countly)
        }
    }

    /// A merge that waits moves the token with a yes only. A no deletes the merge, so
    /// the token is taken back from the device ID it was sent for.
    func testAMergeWhileUndecidedMovesTheTokenWithAYes() {
        for isGiven in [true, false] {
            let countly = startWithASentToken(undecidedConfig())
            countly.deviceID.changeWithMerge("merged")
            countly.deviceID.changeWithMerge("merged again")
            XCTAssertEqual(sentTokenDeviceID(countly), Self.deviceID)

            decide(isGiven, countly)
            waitForRequest("consent")
            if !isGiven { waitForRequest("token_session") }
            settle()
            let cleared = server.received("token_session").map { $0.parameters["device_id"] as? String }
            XCTAssertEqual(cleared, isGiven ? [] : [Self.deviceID])
            XCTAssertEqual(sentTokenDeviceID(countly), isGiven ? "merged again" : nil)
            endRun(countly)
        }
    }

    /// A start that resets the stored device ID brings another user as well: the token of
    /// the stored one waits for the decision.
    func testAResetOfTheStoredDeviceIDLeavesTheTokenForTheDecision() {
        let store = KeyValueStore(namespace: .default, logger: nil)
        store.deviceID = "stored"
        store.isCustomDeviceID = true
        store.pushTokenDeviceID = "stored"
        let config = undecidedConfig()
        config.instanceName = Countly.defaultInstanceName
        config.resetStoredDeviceID = true
        let countly = start(config)
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(sentTokenDeviceID(countly), "stored")

        countly.consent.cancelAllConsents()
        waitForRequest("token_session")
        XCTAssertEqual(server.received("token_session").map { $0.parameters["device_id"] as? String }, ["stored"])
    }

    /// A no that follows a yes takes back the token of the previous user too, when no
    /// token was sent for the next one meanwhile.
    func testANoAfterAYesTakesTheTokenOfThePreviousUserBack() {
        let countly = startWithASentToken(undecidedConfig())
        countly.deviceID.changeWithoutMerge("next_user")
        countly.consent.giveAllConsents()
        countly.consent.cancelAllConsents()
        waitForRequest("token_session")
        waitForRequest("consent", count: 2)
        settle()
        let cleared = server.received("token_session").map { $0.parameters["device_id"] as? String }
        XCTAssertEqual(cleared, [Self.deviceID])
        XCTAssertNil(sentTokenDeviceID(countly))
    }

    /// The token of a previous user is taken back with the no of the next user, under
    /// the device ID it was sent for. A yes, or no decision, leaves it for the token
    /// that is sent then.
    func testANextUserDecidesAboutTheTokenOfThePreviousOne() {
        for isGiven in [true, false, nil] {
            let config = undecidedConfig()
            config.deviceID = nil
            let countly = startWithASentToken(config)
            let previousID = sentTokenDeviceID(countly)
            countly.deviceID.changeWithoutMerge("next_user")
            settle()
            XCTAssertEqual(server.received.map(\.kind), [])
            XCTAssertEqual(sentTokenDeviceID(countly), previousID)

            guard let isGiven else {
                countly.halt()
                XCTAssertEqual(KeyValueStore(namespace: .default, logger: nil).pushTokenDeviceID, previousID)
                endRun(countly)
                continue
            }
            decide(isGiven, countly)
            waitForRequest(isGiven ? "consent" : "token_session")
            settle()
            let cleared = server.received("token_session")
            XCTAssertEqual(cleared.map { $0.parameters["device_id"] as? String }, isGiven ? [] : [previousID])
            XCTAssertEqual(cleared.map { $0.parameters["t"] as? String }, isGiven ? [] : ["1"])
            XCTAssertEqual(sentTokenDeviceID(countly), isGiven ? previousID : nil)
            endRun(countly)
        }
    }
}
