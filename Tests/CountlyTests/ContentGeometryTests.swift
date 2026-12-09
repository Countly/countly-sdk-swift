//
//  ContentGeometryTests.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

#if os(iOS) || os(visionOS)

import XCTest
@testable import Countly

/// The one rule that decides both how big a content page is built and where it is
/// put.
///
/// These two have to stay in step. When the size reported to the server is larger
/// than the slot the page is finally placed in, the page overflows its own web view:
/// it scrolls, and whatever sits at the bottom of it is cut in half by the edge of
/// the view. That is a bug the wire cannot show, so it is pinned here.
final class ContentGeometryTests: XCTestCase {

    /// iPhone 16 Pro in portrait: Dynamic Island above, home indicator below.
    private let device = CGSize(width: 402, height: 874)
    private let notched = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)

    /// A device with a status bar rather than a cutout.
    private let plain = UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)

    // MARK: - The size the server builds against

    /// Immersive means under the status bar, not under the Dynamic Island: nothing
    /// legible fits behind a cutout, so it comes out of the height either way.
    func testACutoutIsSubtractedEvenWhenTheContentIsImmersive() {
        let size = ContentGeometry.contentSize(in: device, insets: notched, displayOption: .immersive)

        XCTAssertEqual(size.height, 874 - 59)
        XCTAssertEqual(size.width, 402)
    }

    /// The home indicator is only cleared when the display option asks for it, so an
    /// immersive page still reaches the bottom edge of the screen.
    func testTheBottomInsetIsOnlySubtractedInSafeAreaMode() {
        let immersive = ContentGeometry.contentSize(in: device, insets: notched, displayOption: .immersive)
        let safeArea = ContentGeometry.contentSize(in: device, insets: notched, displayOption: .safeArea)

        XCTAssertEqual(immersive.height, 874 - 59)
        XCTAssertEqual(safeArea.height, 874 - 59 - 34)
    }

    /// A status bar is not a cutout: an immersive page is allowed to sit under it,
    /// so the full height is reported.
    func testAStatusBarDoesNotShrinkAnImmersivePage() {
        let size = ContentGeometry.contentSize(in: device, insets: plain, displayOption: .immersive)

        XCTAssertEqual(size.height, 874)
    }

    /// Safe area mode clears the status bar as well, which is what it was asked for.
    func testAStatusBarShrinksASafeAreaPage() {
        let size = ContentGeometry.contentSize(in: device, insets: plain, displayOption: .safeArea)

        XCTAssertEqual(size.height, 874 - 20)
    }

    // MARK: - Where the page is put

    /// The page was built for the space below the cutout, so it has to be pushed
    /// down into it. Reporting the smaller size and then placing the page at the top
    /// of the screen is what leaves it overflowing at the bottom.
    func testAPageBuiltBelowTheCutoutIsPushedDownIntoIt() {
        let offset = ContentGeometry.placementOffset(insets: notched,
                                                     displayOption: .immersive)

        XCTAssertEqual(offset.y, 59)
        XCTAssertEqual(offset.x, 0)
    }

    /// The offset undoes exactly what the size subtracted, which is the invariant
    /// the two halves of this type exist to keep.
    func testThePlacementUndoesWhatTheSizeTookOut() {
        for option in [WebViewDisplayOption.immersive, .safeArea] {
            let size = ContentGeometry.contentSize(in: device, insets: notched, displayOption: option)
            let offset = ContentGeometry.placementOffset(insets: notched,
                                                         displayOption: option)

            XCTAssertLessThanOrEqual(offset.y + size.height, device.height,
                                     "a page placed at the offset must still end inside the screen")
        }
    }

    /// A status bar is not moved clear of in immersive mode, matching the height
    /// that was not taken out of it.
    func testAStatusBarDoesNotMoveAnImmersivePage() {
        let offset = ContentGeometry.placementOffset(insets: plain,
                                                     displayOption: .immersive)

        XCTAssertEqual(offset, .zero)
    }

    // MARK: - A phone held sideways

    /// iPhone 16 Pro held sideways, either way round: UIKit insets both sides by
    /// the cutout's width, so the screen's rounded corners stay clear on both.
    private let sideways = CGSize(width: 874, height: 402)
    private let sidewaysInsets = UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62)

    /// The page is placed between both side insets, so an X at its far edge is not
    /// put in the screen's rounded corner, where a tap does not reach it.
    func testAPageHeldSidewaysKeepsClearOfBothSides() {
        let size = ContentGeometry.contentSize(in: sideways, insets: sidewaysInsets, displayOption: .immersive)
        let offset = ContentGeometry.placementOffset(insets: sidewaysInsets, displayOption: .immersive)

        XCTAssertEqual(CGRect(origin: offset, size: size), CGRect(x: 62, y: 0, width: 874 - 62 - 62, height: 402))
    }

    /// Safe area mode takes the home indicator off the bottom as well, and still
    /// keeps both sides clear.
    func testASafeAreaPageHeldSidewaysKeepsClearOfBothSidesAndTheHomeIndicator() {
        let size = ContentGeometry.contentSize(in: sideways, insets: sidewaysInsets, displayOption: .safeArea)
        let offset = ContentGeometry.placementOffset(insets: sidewaysInsets,
                                                     displayOption: .safeArea)

        XCTAssertEqual(CGRect(origin: offset, size: size), CGRect(x: 62, y: 0, width: 750, height: 402 - 21))
    }

    /// A single side inset, wherever it is, is the only width taken out, and the
    /// page starts after it: the size reported to the server and the slot the page
    /// is placed in are the same rectangle.
    func testAPageIsPlacedExactlyInTheWidthItWasBuiltFor() {
        let cases: [(insets: UIEdgeInsets, expected: CGRect)] = [
            (UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 0), CGRect(x: 59, y: 0, width: 815, height: 402)),
            (UIEdgeInsets(top: 0, left: 0, bottom: 21, right: 59), CGRect(x: 0, y: 0, width: 815, height: 402)),
        ]

        for (insets, expected) in cases {
            let size = ContentGeometry.contentSize(in: sideways, insets: insets, displayOption: .immersive)
            let offset = ContentGeometry.placementOffset(insets: insets, displayOption: .immersive)

            XCTAssertEqual(CGRect(origin: offset, size: size), expected, "insets: \(insets)")
        }
    }

    // MARK: - The safe area the page is told of

    /// Without a cutout an immersive page stays under a status bar the app keeps
    /// visible, so the page is told of it and keeps its content clear.
    func testAPageIsToldOfAVisibleStatusBarOnAPhoneWithoutCutout() {
        let insets = ContentGeometry.pageSafeAreaInsets(viewInsets: plain, windowInsets: plain, displayOption: .immersive)

        XCTAssertEqual(insets, UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
    }

    /// On an iPad with its status bar visible the page is told of the status bar,
    /// not of the home indicator, which immersive content covers.
    func testAPageIsToldOfTheStatusBarButNotTheHomeIndicatorOnAnIPad() {
        let iPad = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)

        let insets = ContentGeometry.pageSafeAreaInsets(viewInsets: iPad, windowInsets: iPad, displayOption: .immersive)

        XCTAssertEqual(insets, UIEdgeInsets(top: 24, left: 0, bottom: 0, right: 0))
    }

    /// Below a cutout the page is moved clear of it, so it is told of nothing,
    /// wherever its web view sits while it measures.
    func testAPageBelowACutoutIsToldOfNoInset() {
        let atTheTop = UIEdgeInsets(top: 59, left: 0, bottom: 0, right: 0)
        let overTheIndicator = UIEdgeInsets(top: 0, left: 0, bottom: 34, right: 0)

        XCTAssertEqual(ContentGeometry.pageSafeAreaInsets(viewInsets: atTheTop, windowInsets: notched, displayOption: .immersive), .zero)
        XCTAssertEqual(ContentGeometry.pageSafeAreaInsets(viewInsets: overTheIndicator, windowInsets: notched, displayOption: .immersive), .zero)
    }

    /// Safe area mode moves the page below the status bar, so it is told of nothing.
    func testASafeAreaPageIsToldOfNoInset() {
        let insets = ContentGeometry.pageSafeAreaInsets(viewInsets: plain, windowInsets: plain, displayOption: .safeArea)

        XCTAssertEqual(insets, .zero)
    }

    /// Held sideways the side insets are left out by the SDK, so the page is told of none.
    func testAPageHeldSidewaysIsToldOfNoSideInset() {
        let sidewaysInsets = UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)

        let insets = ContentGeometry.pageSafeAreaInsets(viewInsets: sidewaysInsets, windowInsets: sidewaysInsets, displayOption: .immersive)

        XCTAssertEqual(insets, .zero)
    }

    // MARK: - The size reported for the other orientation

    /// Upright with a cutout, the sideways size leaves the cutout out on both
    /// sides, not once.
    func testUprightWithACutoutGivesTheExactSidewaysSize() {
        let size = ContentGeometry.otherOrientationSize(of: CGSize(width: 402, height: 815), insets: notched)

        XCTAssertEqual(size, CGSize(width: 756, height: 402))
    }

    /// Held sideways with a cutout, the upright size leaves the cutout out once,
    /// at the top.
    func testSidewaysWithACutoutGivesTheExactUprightSize() {
        let insets = UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)

        let size = ContentGeometry.otherOrientationSize(of: CGSize(width: 756, height: 402), insets: insets)

        XCTAssertEqual(size, CGSize(width: 402, height: 815))
    }

    /// In safe area mode the cutout follows the same rule, and the system bars
    /// carry over turned on their side.
    func testSafeAreaAppliesTheCutoutRule() {
        let sidewaysInsets = UIEdgeInsets(top: 0, left: 59, bottom: 21, right: 59)

        XCTAssertEqual(ContentGeometry.otherOrientationSize(of: CGSize(width: 402, height: 781), insets: notched),
                       CGSize(width: 722, height: 402))
        XCTAssertEqual(ContentGeometry.otherOrientationSize(of: CGSize(width: 756, height: 381), insets: sidewaysInsets),
                       CGSize(width: 381, height: 815))
    }

    /// Without a cutout the size is turned on its side, upright or sideways, phone
    /// or iPad.
    func testWithoutACutoutTheSizeIsTurnedOnItsSide() {
        let iPad = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)

        XCTAssertEqual(ContentGeometry.otherOrientationSize(of: CGSize(width: 375, height: 667), insets: plain),
                       CGSize(width: 667, height: 375))
        XCTAssertEqual(ContentGeometry.otherOrientationSize(of: CGSize(width: 667, height: 375), insets: .zero),
                       CGSize(width: 375, height: 667))
        XCTAssertEqual(ContentGeometry.otherOrientationSize(of: CGSize(width: 834, height: 1210), insets: iPad),
                       CGSize(width: 1210, height: 834))
    }
}

#endif
