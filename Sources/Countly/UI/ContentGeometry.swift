//
//  ContentGeometry.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

#if os(iOS) || os(visionOS) || os(macOS)
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where a content page is allowed to sit on screen.
///
/// The server lays a piece of content out against a size this SDK reports at fetch
/// time, and the SDK then places what comes back. Both halves live here because
/// they have to agree: a page told it has the whole 874pt window and then placed in
/// the 812pt between the Dynamic Island and the home indicator is a page that
/// scrolls, with its buttons cut in half at the bottom edge.
enum ContentGeometry {

#if os(macOS)

    /// The overlay is a panel of its own and the surface frame already has the menu
    /// bar and the Dock taken out, so there is nothing further to subtract.
    static func windowSize(displayOption: WebViewDisplayOption,
                           withinApp: Bool = false) -> CGSize {
        ScreenReader.surfaceFrame(withinApp: withinApp).size
    }

    /// Nothing to clear: the size above had nothing removed from it.
    static func placementOffset(displayOption: WebViewDisplayOption) -> CGPoint {
        .zero
    }

    /// What the size above was derived from, for the log line that reports it.
    static var windowBounds: CGSize { ScreenReader.screenBounds.size }

    static var safeAreaDescription: String { "none" }

    /// The size turned on its side: a panel has no cutout to account for.
    static func otherOrientationSize(of size: CGSize) -> CGSize {
        CGSize(width: size.height, height: size.width)
    }

#else

    /// A top inset at least this large is a hardware cutout rather than an ordinary
    /// status bar, which is 20pt.
    private static let notchInsetThreshold: CGFloat = 44

    private static var window: UIWindow? { ScreenReader.keyWindow }

    private static var safeAreaInsets: UIEdgeInsets { window?.safeAreaInsets ?? .zero }

    /// What the reported size was derived from.
    ///
    /// Logged next to the result, because a content page laid out against the wrong
    /// size is the failure this type exists to prevent, and the number alone does
    /// not say whether the window or the insets were what went wrong.
    static var windowBounds: CGSize { window?.bounds.size ?? ScreenReader.screenBounds.size }

    static var safeAreaDescription: String {
        let insets = safeAreaInsets
        return "top=\(insets.top.logValue) left=\(insets.left.logValue) bottom=\(insets.bottom.logValue) right=\(insets.right.logValue)"
    }

    /// - Parameter withinApp: accepted and ignored. On these platforms the
    ///   application's window is the screen, so there is no distinction to draw
    ///   between showing content over one and over the other. It is in the
    ///   signature so that callers shared with macOS need no conditional of their
    ///   own, which is what left this build broken once already.
    static func windowSize(displayOption: WebViewDisplayOption,
                           withinApp: Bool = false) -> CGSize {
        // Falls back to the screen when there is no window to read, which is the
        // one case where the insets are unknowable. Reporting a zero size instead
        // would have the server lay the content out against nothing.
        contentSize(in: window?.bounds.size ?? ScreenReader.screenBounds.size,
                    insets: safeAreaInsets,
                    displayOption: displayOption)
    }

    static func placementOffset(displayOption: WebViewDisplayOption) -> CGPoint {
        placementOffset(insets: safeAreaInsets, displayOption: displayOption)
    }

    /// The size a content page is laid out against.
    ///
    /// A cutout is subtracted whatever the display option says, because nothing
    /// legible fits behind one: immersive means "under the status bar", not "under
    /// the Dynamic Island". The bottom inset only goes in safe area mode, which is
    /// what asks for the home indicator to be left clear.
    static func contentSize(in bounds: CGSize,
                            insets: UIEdgeInsets,
                            displayOption: WebViewDisplayOption) -> CGSize {
        var size = bounds

        if hasTopNotch(insets) || displayOption == .safeArea {
            size.height -= insets.top
        }
        if displayOption == .safeArea {
            size.height -= insets.bottom
        }
        // Both sides, whatever the display option: a phone held sideways insets
        // both by the cutout's width, and the side away from the cutout is the
        // screen's rounded corner, where a close button cannot be tapped.
        size.width -= insets.left + insets.right

        return size
    }

    /// How far a placement has to move to clear the insets `contentSize` removed.
    ///
    /// Applied to the placement the server sent, never to the frame already on
    /// screen: the shifts are additive, so re-applying them walks the page off the
    /// display one rotation at a time.
    static func placementOffset(insets: UIEdgeInsets,
                                displayOption: WebViewDisplayOption) -> CGPoint {
        var offset = CGPoint(x: insets.left, y: 0)

        if hasTopNotch(insets) || displayOption == .safeArea {
            offset.y = insets.top
        }

        return offset
    }

    /// The safe area a content or feedback widget page is told of, given its web
    /// view's own insets and those of the window it is shown in.
    ///
    /// Only the top inset the web view lies under, such as a visible status bar,
    /// and only while `placementOffset` leaves the top of the screen in place. Every
    /// other inset is one the SDK already left out of the size and the placement.
    static func pageSafeAreaInsets(viewInsets: UIEdgeInsets,
                                   windowInsets: UIEdgeInsets,
                                   displayOption: WebViewDisplayOption) -> UIEdgeInsets {
        guard placementOffset(insets: windowInsets, displayOption: displayOption).y == 0 else { return .zero }
        return UIEdgeInsets(top: viewInsets.top, left: 0, bottom: 0, right: 0)
    }

    /// The size a page is laid out against in the orientation the device is not in,
    /// from the size and the insets of the one it is in.
    static func otherOrientationSize(of size: CGSize) -> CGSize {
        otherOrientationSize(of: size, insets: safeAreaInsets)
    }

    /// The size a page is laid out against in the orientation the device is not in.
    ///
    /// `contentSize` leaves a cutout out once at the top when upright and once on
    /// each side when held sideways, so turning the size on its side alone would be
    /// one cutout off. Without a cutout it is the size turned on its side, and in
    /// safe area mode the system bars carry over turned on their side.
    static func otherOrientationSize(of size: CGSize, insets: UIEdgeInsets) -> CGSize {
        var other = CGSize(width: size.height, height: size.width)
        if size.width > size.height {
            other.height += max(insets.left, insets.right)
        } else if hasTopNotch(insets) {
            other.width -= insets.top
        }
        return other
    }

    /// Whether the top inset is a hardware cutout rather than a status bar.
    private static func hasTopNotch(_ insets: UIEdgeInsets) -> Bool {
        insets.top >= notchInsetThreshold
    }

#endif
}
#endif
