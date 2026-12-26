//
//  RageClickTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

#if os(iOS)

import XCTest
import UIKit
@testable import Countly

/// A touch that reports what a test gives it. As a real one, it has no view any more
/// when it ends after the view left the window.
private final class FakeTouch: UITouch {
    private let fakePhase: UITouch.Phase
    private let fakeTime: TimeInterval
    private let fakePoint: CGPoint
    private let fakeView: UIView
    private let fakeWindow: UIWindow

    init(_ phase: UITouch.Phase, on view: UIView, in window: UIWindow, at point: CGPoint, time: TimeInterval) {
        fakePhase = phase
        fakeTime = time
        fakePoint = point
        fakeView = view
        fakeWindow = window
        super.init()
    }

    override var phase: UITouch.Phase { fakePhase }
    override var timestamp: TimeInterval { fakeTime }
    override var view: UIView? { fakePhase == .ended && !fakeView.isDescendant(of: fakeWindow) ? nil : fakeView }
    override var window: UIWindow? { fakeWindow }
    override func location(in view: UIView?) -> CGPoint { fakePoint }
}

/// A touch event with the touches a test gives it.
private final class FakeEvent: UIEvent {
    private let fakeTouches: Set<UITouch>

    init(_ touches: [UITouch]) {
        fakeTouches = Set(touches)
        super.init()
    }

    override var type: UIEvent.EventType { .touches }
    override var allTouches: Set<UITouch>? { fakeTouches }
}

private final class GenericView<Content>: UIView {}

/// Rage clicks: 4 taps on one spot of the screen within a second.
///
/// An application can not make touches itself, so these hand the tracker events that
/// report what a test gives them, through the same call the swizzled `sendEvent`
/// makes.
final class RageClickTests: CountlyBaseTestCase {

    private let spot = CGPoint(x: 160, y: 322)
    private var window: UIWindow!
    private var button: UIButton!

    /// The time of the last touch, on the clock of touch events. A whole number at
    /// the start, so that sums of pauses are exact.
    private var time: TimeInterval = 0

    override func setUp() {
        super.setUp()
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        button = UIButton(frame: CGRect(x: 100, y: 300, width: 120, height: 44))
        button.accessibilityIdentifier = "pay"
        window.addSubview(button)
        time = ProcessInfo.processInfo.systemUptime.rounded(.down) - 60
    }

    override func tearDown() {
        window = nil
        button = nil
        super.tearDown()
    }

    // MARK: - What is a rage click

    func testFourQuickTapsRecordTheFirstOfThemOnce() throws {
        let countly = rageClickInstance()
        countly.views.startView("Checkout")

        let firstTapTime = time + 0.25
        for step in 0..<4 {
            tap(button, at: CGPoint(x: spot.x + 0.4 + CGFloat(step), y: spot.y))
        }

        XCTAssertEqual(rageClicks(of: countly).count, 1)
        let event = try XCTUnwrap(rageClicks(of: countly).first)
        XCTAssertEqual(try XCTUnwrap(event["segmentation"] as? NSDictionary), [
            "type": "rage_click", "x": 160, "y": 322, "width": 393, "height": 852,
            "view": "Checkout", "sel": "UIButton#pay",
        ])
        XCTAssertEqual(TestUtils.int(event["count"]), 1)

        let age = ProcessInfo.processInfo.systemUptime - firstTapTime
        let timestamp = try XCTUnwrap(TestUtils.double(event["timestamp"]))
        XCTAssertEqual(timestamp / 1000, Date().timeIntervalSince1970 - age, accuracy: 1,
                       "the event should have the time of the first tap")
    }

    func testMoreTapsBelongToTheSameRageClickUntilAPause() {
        let countly = rageClickInstance()

        taps(9, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 1)

        time += 1
        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 2)
    }

    /// The limits are 4 taps, a second from the oldest to the newest of them, and 30
    /// points from the first one.
    func testTheLimitsOfARageClick() {
        let countly = rageClickInstance()

        taps(3, on: button)
        time += 2
        taps(4, on: button, pause: 0.375)
        time += 2
        taps(3, on: button)
        tap(button, at: CGPoint(x: spot.x, y: spot.y + 31))
        time += 2
        XCTAssertEqual(rageClicks(of: countly).count, 0, "too few, too slow and too far apart")

        taps(3, on: button)
        tap(button, at: CGPoint(x: spot.x + 30, y: spot.y), after: 0.5)
        XCTAssertEqual(rageClicks(of: countly).count, 1, "exactly a second and 30 points")
    }

    /// A drag, a long press, a cancelled touch and two fingers, 4 times each.
    func testOtherGesturesAreNoTaps() {
        let countly = rageClickInstance()
        let secondSpot = CGPoint(x: spot.x + 20, y: spot.y)

        for _ in 0..<4 {
            time += 0.125
            send(.began, button)
            send(.moved, button, at: CGPoint(x: spot.x, y: spot.y + 11))
            send(.ended, button)
        }
        for _ in 0..<4 {
            send(.began, button)
            time += 0.5
            send(.ended, button)
        }
        for _ in 0..<4 {
            time += 0.125
            send(.began, button)
            send(.cancelled, button)
        }
        for _ in 0..<4 {
            time += 0.125
            send(.began, button)
            follow([touch(.stationary, button, spot), touch(.began, button, secondSpot)])
            follow([touch(.ended, button, spot), touch(.stationary, button, secondSpot)])
            send(.ended, button)
        }
        XCTAssertEqual(rageClicks(of: countly).count, 0)

        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 1, "taps after them should count as usual")
    }

    // MARK: - When they are recorded

    func testRageClicksAreOffByDefaultAndEndWithTheInstance() {
        XCTAssertFalse(CountlyConfig().enableRageClickTracking)
        let without = startInstance { $0.eventSendThreshold = 1 }
        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: without).count, 0)

        let halted = rageClickInstance()
        taps(3, on: button)
        halted.halt()
        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: without).count, 0)
    }

    /// The exchange of `sendEvent` is the only source of touches, so an instance that
    /// refuses swizzling gets none, also when another one installed it.
    func testDisablingSwizzlingLeavesRageClicksOff() {
        let refusing = rageClickInstance { $0.disableSwizzling = true }
        let allowing = rageClickInstance()

        taps(4, on: button)

        XCTAssertEqual(rageClicks(of: refusing).count, 0)
        XCTAssertEqual(rageClicks(of: allowing).count, 1)
    }

    /// Each instance follows its own consent, and only the one for clicks.
    func testRageClicksNeedTheClicksConsentOfTheInstance() {
        let consenting = rageClickInstance()
        let countly = rageClickInstance {
            $0.requiresConsent = true
            $0.consents = [.events, .viewTracking, .sessions, .userDetails]
        }
        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 0)
        XCTAssertEqual(rageClicks(of: consenting).count, 1)

        time += 2
        countly.consent.giveConsent(for: .clicks)
        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 1)

        time += 2
        countly.consent.cancelConsent(for: .clicks)
        taps(4, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 1)
        XCTAssertEqual(rageClicks(of: consenting).count, 3)
    }

    func testAtMostTenAreRecordedInOneStayOnAView() {
        let countly = rageClickInstance()

        countly.views.startAutoStoppedView("Cart")
        makeRageClicks(11, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 10)

        countly.views.startAutoStoppedView("Cart")
        makeRageClicks(1, on: button)
        XCTAssertEqual(rageClicks(of: countly).count, 11, "coming back to the view should count again")
    }

    /// An application that records no views has only its screens to tell one stay from
    /// the next.
    func testAtMostTenAreRecordedOnOneScreenWithoutViews() throws {
        let countly = rageClickInstance()
        let screens = [UIViewController(), UIViewController()]
        for screen in screens {
            window.addSubview(screen.view)
        }

        makeRageClicks(11, on: screens[0].view)
        XCTAssertEqual(rageClicks(of: countly).count, 10)
        let segmentation = try XCTUnwrap(rageClicks(of: countly).first?["segmentation"] as? [String: Any])
        XCTAssertNil(segmentation["view"])

        makeRageClicks(1, on: screens[1].view)
        XCTAssertEqual(rageClicks(of: countly).count, 11)
    }

    // MARK: - What was tapped

    /// A control or a cell stands for what is in it. An ID that looks generated or
    /// like a text is left out.
    func testAnElementIsNamedByItsClassAndID() {
        let countly = rageClickInstance()

        let label = UILabel()
        button.addSubview(label)
        XCTAssertEqual(nameOfRageClick(on: label, countly), "UIButton#pay")

        let cell = UITableViewCell()
        let cellImage = UIImageView()
        cell.contentView.addSubview(cellImage)
        cell.accessibilityIdentifier = "cart.row"
        window.addSubview(cell)
        XCTAssertEqual(nameOfRageClick(on: cellImage, countly), "UITableViewCell#cart.row")

        let image = UIImageView()
        let scrollView = UIScrollView()
        let stack = UIStackView()
        scrollView.addSubview(image)
        stack.addSubview(scrollView)
        window.addSubview(stack)
        XCTAssertEqual(nameOfRageClick(on: image, countly), "UIStackView > UIScrollView > UIImageView")

        image.accessibilityIdentifier = "item-4711"
        scrollView.accessibilityIdentifier = "Jane Doe"
        XCTAssertEqual(nameOfRageClick(on: image, countly), "UIStackView > UIScrollView > UIImageView")

        scrollView.accessibilityIdentifier = "photos"
        XCTAssertEqual(nameOfRageClick(on: image, countly), "UIScrollView#photos > UIImageView")

        image.accessibilityIdentifier = String(repeating: "a", count: 200)
        XCTAssertEqual(nameOfRageClick(on: image, countly), "UIImageView#" + String(repeating: "a", count: 116))

        let generic = GenericView<[String: Int]>()
        window.addSubview(generic)
        XCTAssertEqual(nameOfRageClick(on: generic, countly), "UIWindow > GenericView")
    }

    func testViewsThatAreTappedFastOnPurposeAreLeftOut() {
        let countly = rageClickInstance()

        let container = UIView()
        container.accessibilityIdentifier = "quantity cly_frustration_ignore"
        container.addSubview(button)
        window.addSubview(container)
        taps(4, on: button)

        let stepper = UIStepper()
        let stepperPart = UIView()
        stepper.addSubview(stepperPart)
        window.addSubview(stepper)
        time += 2
        taps(4, on: stepperPart)

        XCTAssertEqual(rageClicks(of: countly).count, 0)
    }

    /// The application can replace the view under the finger before the finger goes up.
    func testATapCountsForTheElementItStartedOn() {
        let countly = rageClickInstance()
        let container = UIView()
        container.addSubview(button)
        window.addSubview(container)
        let tapWhileTheButtonLeaves = { [self] in
            time += 0.1875
            send(.began, button)
            button.removeFromSuperview()
            time += 0.0625
            send(.ended, button)
            container.addSubview(button)
        }

        (0..<4).forEach { _ in tapWhileTheButtonLeaves() }
        let segmentations = rageClicks(of: countly).map { $0["segmentation"] as? [String: Any] }
        XCTAssertEqual(segmentations.map { $0?["sel"] as? String }, ["UIButton#pay"])

        container.accessibilityIdentifier = "cly_frustration_ignore"
        time += 2
        (0..<4).forEach { _ in tapWhileTheButtonLeaves() }
        XCTAssertEqual(rageClicks(of: countly).count, 1)
    }

    /// The keyboard and the content of this SDK are in windows above the normal level.
    func testWindowsAboveTheNormalLevelAreNotFollowed() {
        let countly = rageClickInstance()

        window.windowLevel = .statusBar
        taps(4, on: button)

        XCTAssertEqual(rageClicks(of: countly).count, 0)
    }

    /// Every event of an application goes through `sendEvent`, which runs code of the
    /// SDK once an instance looks for rage clicks. The code that was there before is not
    /// always code of UIKit: the main thread checker of Xcode puts its own in front of it.
    func testTheEventsOfTheApplicationReachTheSDK() throws {
        rageClickInstance()

        let sdk = URL(fileURLWithPath: String(cString: try XCTUnwrap(class_getImageName(TapTracker.self)))).lastPathComponent
        XCTAssertEqual(try binary(of: #selector(UIApplication.sendEvent(_:))), sdk)
        XCTAssertNotEqual(try binary(of: #selector(UIApplication.countlySendEvent(_:))), sdk)
    }
}

private extension RageClickTests {
    @discardableResult
    func rageClickInstance(_ adjust: (CountlyConfig) -> Void = { _ in }) -> CountlyInstance {
        startInstance {
            $0.eventSendThreshold = 1
            $0.enableRageClickTracking = true
            adjust($0)
        }
    }

    /// Every rage click the instance recorded, oldest first.
    func rageClicks(of instance: CountlyInstance) -> [[String: Any]] {
        requestQueue(of: instance)
            .map(TestUtils.parseQuery)
            .compactMap { $0["events"] as? [[String: Any]] }
            .flatMap { $0 }
            .filter { $0["key"] as? String == "[CLY]_action" }
    }

    /// The name of the binary whose code a method of `UIApplication` runs.
    func binary(of selector: Selector) throws -> String {
        let method = try XCTUnwrap(class_getInstanceMethod(UIApplication.self, selector))
        var info = Dl_info()
        dladdr(UnsafeRawPointer(method_getImplementation(method)), &info)
        return URL(fileURLWithPath: String(cString: info.dli_fname)).lastPathComponent
    }

    func touch(_ phase: UITouch.Phase, _ view: UIView, _ point: CGPoint) -> UITouch {
        FakeTouch(phase, on: view, in: window, at: point, time: time)
    }

    func follow(_ touches: [UITouch]) {
        TapTracker.shared.follow(FakeEvent(touches))
    }

    func send(_ phase: UITouch.Phase, _ view: UIView, at point: CGPoint? = nil) {
        follow([touch(phase, view, point ?? spot)])
    }

    /// One tap that ends the given time after the last touch.
    func tap(_ view: UIView, at point: CGPoint, after pause: TimeInterval = 0.25) {
        time += pause - 0.0625
        send(.began, view, at: point)
        time += 0.0625
        send(.ended, view, at: point)
    }

    func taps(_ count: Int, on view: UIView, pause: TimeInterval = 0.25) {
        for _ in 0..<count {
            tap(view, at: spot, after: pause)
        }
    }

    /// Rage clicks, each more than a second after the one before it.
    func makeRageClicks(_ count: Int, on view: UIView) {
        for _ in 0..<count {
            time += 1
            taps(4, on: view)
        }
    }

    func nameOfRageClick(on view: UIView, _ instance: CountlyInstance) -> String? {
        makeRageClicks(1, on: view)
        return (rageClicks(of: instance).last?["segmentation"] as? [String: Any])?["sel"] as? String
    }
}

#endif
