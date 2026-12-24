//
//  TempConsentModeAutomaticTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import XCTest
@testable import Countly

/// Features that start by themselves: the content zone of the behavior settings and
/// automatic views.
final class TempConsentModeAutomaticTests: TempConsentModeTestCase {

    #if os(iOS) || os(visionOS) || os(macOS)
    /// The content zone that the settings ask for waits for the consent, and is entered
    /// once in a run.
    func testTheContentZoneOfTheSettingsIsEnteredOnceInARun() {
        let settings = ServerConfigBuilder().enterContentZone(true)
        server.answerSettings(settings)
        let logger = ZoneLogger()
        let config = undecidedConfig()
        config.sdkBehaviorSettings = settings.json()
        config.internalLogLevel = .debug
        config.loggerDelegate = logger
        let countly = start(config)
        settle()
        XCTAssertEqual(logger.enterCount, 0, "not before the decision")

        countly.consent.giveAllConsents()
        waitUntil("the zone to be entered") { logger.enterCount == 1 }
        countly.content.exitContentZone()
        countly.deviceID.changeWithoutMerge("next_user")
        countly.consent.giveAllConsents()
        waitForRequest("consent", count: 2)
        settle()
        XCTAssertEqual(logger.enterCount, 1, "not again with the yes of the next user")
    }

    /// On a first start the content zone waits for the first settings too, and is entered
    /// with the yes of the next user when the user changes before the decision.
    func testTheContentZoneOfTheFirstSettingsIsEnteredForTheNextUser() {
        server.answerSettings(ServerConfigBuilder().enterContentZone(true))
        let logger = ZoneLogger()
        let config = undecidedConfig()
        config.internalLogLevel = .debug
        config.loggerDelegate = logger
        let countly = start(config)
        countly.deviceID.changeWithoutMerge("next_user")
        settle()
        XCTAssertEqual(logger.enterCount, 0, "not before the decision")

        countly.consent.giveAllConsents()
        waitUntil("the zone to be entered") { logger.enterCount == 1 }
    }
    #endif

    #if os(iOS) || os(tvOS) || os(visionOS)
    /// Automatic views are recorded before the decision with the segmentation of the
    /// configuration, stop with a no, and start again for the next user.
    func testAutomaticViewsAreRecordedForEachUser() {
        let config = undecidedConfig()
        config.enableAutomaticViewTracking = true
        config.globalViewSegmentation = ["theme": "dark"]
        let countly = start(config)
        settle()
        let views = core(of: countly).modules.views
        XCTAssertTrue(views.isAutoViewTrackingActive, "before the decision")
        appear("First", views)
        countly.consent.cancelAllConsents()
        XCTAssertFalse(views.isAutoViewTrackingActive, "after a no")
        appear("Ignored", views)

        countly.deviceID.changeWithoutMerge("next_user")
        settle()
        XCTAssertTrue(views.isAutoViewTrackingActive, "for the next user")
        appear("Second", views)
        countly.consent.giveAllConsents()
        waitForRequest("events")
        settle()
        XCTAssertTrue(views.isAutoViewTrackingActive, "after a yes")
        let events = server.received("events").flatMap(\.events).map { $0["segmentation"] as? [String: Any] ?? [:] }
        XCTAssertEqual(events.map { $0["name"] as? String }, ["Second"])
        XCTAssertEqual(events.first?["theme"] as? String, "dark")
        XCTAssertEqual(TestUtils.int(events.first?["start"]), 1, "the first view of the next user's session")
    }

    /// Reports a screen with a title as UIKit does when it appears.
    private func appear(_ title: String, _ views: ViewsModule) {
        let screen = UIViewController()
        screen.title = title
        views.handleAutoTrackedViewController(screen)
    }
    #endif
}

/// Counts how often the SDK enters the content zone.
private final class ZoneLogger: CountlyLoggerDelegate {
    private let lock = NSLock()
    private var count = 0

    var enterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func internalLog(_ log: String, level: CountlyLogLevel) {
        guard log.contains("content zone entered, initialDelay") else { return }
        lock.lock()
        count += 1
        lock.unlock()
    }
}
