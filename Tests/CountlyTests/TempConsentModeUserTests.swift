//
//  TempConsentModeUserTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// The temporary consent mode when the user changes: another device ID, with and
/// without merge, and temporary device ID mode.
final class TempConsentModeUserTests: TempConsentModeTestCase {

    /// The device IDs of the requests, in the order of their arrival.
    private func deviceIDs(_ requests: [ReceivedRequest]) -> [String?] {
        requests.map { $0.parameters["device_id"] as? String }
    }

    /// A device ID change with merge keeps what waits, and the merge request waits
    /// behind it. Nothing of the new device ID overtakes the merge.
    func testWithMergeKeepsTheDataAndPutsTheMergeBehindIt() {
        let config = undecidedConfig()
        config.enableRemoteConfigAutomaticTriggers = true
        let countly = start(config)
        recordVisit(countly)
        countly.deviceID.changeWithMerge("merged")
        countly.crashes.recordError("after the merge")
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKinds(countly), [])
        XCTAssertEqual(core(of: countly).keyValueStore.deviceID, "merged")

        countly.consent.giveAllConsents()
        for kind in ["consent", "method=sc", "method=rc", "hc"] { waitForRequest(kind) }
        settle()
        let before = ["begin_session"] + visitKinds.dropLast()
        XCTAssertEqual(server.queued.map(\.kind), before + ["old_device_id", "crash", "events", "consent"])
        XCTAssertEqual(deviceIDs(server.queued), before.map { _ in Self.deviceID } + ["merged", "merged", "merged", "merged"])
        XCTAssertEqual(server.received("old_device_id").first?.parameters["old_device_id"] as? String, Self.deviceID)
        let untilMerge = server.received.prefix { $0.kind != "old_device_id" }
        XCTAssertEqual(untilMerge.map(\.kind), before, "no direct request reaches the server before the merge")
        for kind in ["method=sc", "method=rc", "hc"] { XCTAssertEqual(server.received(kind).count, 1, kind) }
    }

    /// A device ID change without merge deletes what waits for the previous user, and
    /// the next user has not decided.
    func testWithoutMergeDeletesTheDataOfThePreviousUser() {
        let config = undecidedConfig()
        config.city = "Tokyo"
        config.isoCountryCode = "JP"
        let countly = start(config)
        recordVisit(countly)
        countly.events.startEvent("timed")
        countly.attribution.recordIndirectAttribution(["idfa": "of the previous user"])
        countly.userProfile.setCustomProperty("not_saved", value: "yet")

        countly.deviceID.changeWithoutMerge("next_user")
        countly.events.endEvent("timed")
        countly.views.stopView(name: "Home")
        countly.crashes.recordError("of the next user")
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKinds(countly), [])

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        settle()
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash", "consent"])
        XCTAssertEqual(Set(deviceIDs(server.received)), ["next_user"])
        XCTAssertNil(server.received("begin_session").first?.parameters["city"])
        XCTAssertNil(server.received("crash").first?.crash?["_logs"], "no breadcrumb of the previous user")
    }

    /// After a yes, a device ID change without merge sends everything of the old user,
    /// as without the option, and holds what the next user does.
    func testWithoutMergeAfterAYesSendsTheOldUserAndHoldsTheNext() {
        var ofTheOldUser: [[String]] = []
        for isEnabled in [false, true] {
            let config = undecidedConfig()
            config.enableTempConsentMode = isEnabled
            config.manualSessionHandling = true
            let countly = start(config)
            countly.consent.giveAllConsents()
            countly.sessions.beginSession()
            waitForRequest("begin_session")
            waitForRequest("hc")
            settle()
            server.forgetReceived()

            countly.events.recordEvent("of the old user")
            countly.views.startView("Home")
            countly.userProfile.setCustomProperty("not_saved", value: "yet")
            countly.deviceID.changeWithoutMerge("next_user")
            countly.crashes.recordError("of the next user")
            waitForRequest("end_session")
            settle()
            ofTheOldUser.append(server.queued.map(\.kind))
            XCTAssertEqual(Set(deviceIDs(server.queued)), [Self.deviceID])
            XCTAssertEqual(storedKinds(countly), [])
            XCTAssertEqual(server.received("method=sc").count, isEnabled ? 0 : 1)

            server.forgetReceived()
            countly.consent.giveAllConsents()
            waitForRequest("consent")
            settle()
            XCTAssertEqual(server.queued.map(\.kind), isEnabled ? ["crash", "consent"] : ["consent"])
            XCTAssertEqual(server.received("method=sc").count, isEnabled ? 1 : 0)
            XCTAssertEqual(server.received("hc").count, 0, "one health check in a run")
            XCTAssertEqual(Set(deviceIDs(server.received)), ["next_user"])
            endRun(countly)
        }
        XCTAssertTrue(ofTheOldUser[0].contains("user_details"), "\(ofTheOldUser[0])")
        XCTAssertEqual(ofTheOldUser[0], ofTheOldUser[1])
    }

    /// After a no, a device ID change without merge makes the next user undecided,
    /// without anything of the previous one.
    func testWithoutMergeAfterANoTheNextUserIsUndecided() {
        let countly = start(undecidedConfig())
        countly.consent.cancelAllConsents()
        for kind in ["location", "hc", "method=sc"] { waitForRequest(kind) }
        settle()
        server.forgetReceived()

        countly.deviceID.changeWithoutMerge("next_user")
        countly.crashes.recordError("of the next user")
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])

        countly.consent.giveAllConsents()
        waitForRequest("consent")
        waitForRequest("method=sc")
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash", "consent"])
    }

    /// Temporary device ID mode deletes what waits when it starts, and gives what waits
    /// the real device ID when it ends.
    func testTemporaryDeviceIDEnteredAndLeftWhileUndecided() {
        let countly = start(undecidedConfig())
        recordVisit(countly)
        countly.deviceID.enableTemporaryIDMode()
        countly.crashes.recordError("offline")
        countly.deviceID.setID("real_user")
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])

        countly.consent.giveAllConsents()
        for kind in ["consent", "hc", "method=sc"] { waitForRequest(kind) }
        settle()
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash", "consent"])
        XCTAssertEqual(server.received.count, 5, "one settings request and one health check beside them")
        XCTAssertEqual(Set(deviceIDs(server.received)), ["real_user"])
        XCTAssertEqual(Set(server.received.map { $0.parameters["t"] as? String }), ["0"])
    }

    /// A yes in temporary device ID mode stores what waits, and it is sent once the
    /// mode ends.
    func testTemporaryDeviceIDAYesInItSendsOnceItIsLeft() {
        let config = undecidedConfig()
        config.deviceID = nil
        config.temporaryDeviceIDMode = true
        let countly = start(config)
        countly.crashes.recordError("offline")
        countly.consent.giveAllConsents()
        settle()
        XCTAssertEqual(server.received.map(\.kind), [])
        XCTAssertEqual(storedKinds(countly), ["begin_session", "crash", "consent"])

        countly.deviceID.setID("real_user")
        for kind in ["consent", "hc", "method=sc"] { waitForRequest(kind) }
        settle()
        XCTAssertEqual(server.queued.map(\.kind), ["begin_session", "crash", "consent"])
        XCTAssertEqual(server.received.count, 5)
        XCTAssertEqual(Set(deviceIDs(server.received)), ["real_user"])
    }

    /// While no consent is required, the option changes nothing at a device ID change
    /// without merge.
    func testWithoutMergeWhileNoConsentIsRequiredTheOptionChangesNothing() {
        var runs: [[String]] = []
        for isEnabled in [false, true] {
            server.isReachable = false
            let config = undecidedConfig()
            config.enableTempConsentMode = isEnabled
            config.requiresConsent = false
            config.city = "Tokyo"
            config.isoCountryCode = "JP"
            let countly = start(config)
            recordVisit(countly)
            countly.deviceID.changeWithoutMerge("next_user")
            countly.events.recordEvent("of the next user")
            countly.suspend()
            runs.append(storedRequests(countly).map { request in
                let events = (request["events"] as? [[String: Any]])?.map { "\($0["key"] ?? "")" } ?? []
                return "\(request["device_id"] ?? "") \(ReceivedRequest.kind(of: request)) \(request["city"] ?? "") \(events)"
            })
            endRun(countly)
        }
        XCTAssertTrue(runs[0].contains { $0.hasPrefix("next_user begin_session") }, "\(runs[0])")
        XCTAssertEqual(runs[0], runs[1])
    }
}
