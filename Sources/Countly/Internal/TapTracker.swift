//
//  TapTracker.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import Foundation

#if os(iOS)
import UIKit
import ObjectiveC

/// Watches the touches the application gets and hands the taps among them to
/// whichever instances look for rage clicks.
///
/// The swizzle it installs is process-wide and can only be installed once, so the
/// tracker is a shared object with a registry, like ``AutoViewTracker``. What makes
/// a touch a tap is the same for every instance. Consent, the current view and the
/// row a tap belongs to are not, so they stay with each subscriber.
final class TapTracker {

    static let shared = TapTracker()

    /// The default limits of a long press gesture recognizer. A touch that moves
    /// further or stays longer is no tap.
    private static let maxMovement: CGFloat = 10
    private static let maxDuration: TimeInterval = 0.5

    private let subscribers = WeakRegistry<ClicksModule>()
    private let swizzleLock = NSLock()
    private var hasSwizzled = false

    /// The tap the followed touch becomes when it ends, or `nil` once it can be none.
    /// Used on the main thread only, where every event arrives.
    private var startedTap: Tap?

    private init() {}

    /// Adds a module and installs the swizzle on first use.
    func register(_ module: ClicksModule) {
        subscribers.add(module)

        swizzleLock.lock()
        let shouldSwizzle = !hasSwizzled
        hasSwizzled = true
        swizzleLock.unlock()

        if shouldSwizzle {
            TapTracker.installSwizzle()
        }
    }

    /// Removes a module. The swizzle stays installed: with no subscribers it does
    /// nothing.
    func deregister(_ module: ClicksModule) {
        subscribers.remove(module)
    }

    /// Follows one event to find the taps: one finger that goes down and up in one
    /// place before it is a long press.
    func follow(_ event: UIEvent) {
        guard !subscribers.isEmpty, event.type == .touches else { return }

        guard let touches = event.allTouches, touches.count == 1, let touch = touches.first else {
            startedTap = nil
            return
        }

        let point = touch.location(in: nil)
        if touch.phase == .began {
            startedTap = Tap(touch, at: point)
            return
        }

        guard var tap = startedTap,
              touch.phase != .cancelled,
              hypot(point.x - tap.point.x, point.y - tap.point.y) <= Self.maxMovement,
              touch.timestamp - tap.time < Self.maxDuration else {
            startedTap = nil
            return
        }

        guard touch.phase == .ended else { return }
        tap.time = touch.timestamp
        for module in subscribers.current() {
            module.handle(tap)
        }
    }

    private static func installSwizzle() {
        guard let original = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.sendEvent(_:))),
              let replacement = class_getInstanceMethod(UIApplication.self, #selector(UIApplication.countlySendEvent(_:))) else { return }
        method_exchangeImplementations(original, replacement)
    }
}

extension UIApplication {

    /// Swizzled in place of `sendEvent`. The call to itself reaches the original
    /// implementation, because the two are exchanged.
    @objc dynamic func countlySendEvent(_ event: UIEvent) {
        TapTracker.shared.follow(event)
        countlySendEvent(event)
    }
}

/// A tap on a screen of the application, with the element the finger went down on. The
/// touch can have no view any more when it ends: the application can replace the view
/// meanwhile, and on iOS 27 the touch of a SwiftUI button loses it.
struct Tap {

    /// A view with this text in its accessibility identifier is tapped fast on
    /// purpose, so it and the views inside it are left out.
    private static let ignoreMarker = "cly_frustration_ignore"
    private static let nameLevels = 3
    private static let maxNameLength = 128

    /// When it started and, once the finger went up, when it ended, on the clock of
    /// touch events, which a change of the device clock does not move.
    var time: TimeInterval

    /// Where it was in its window, in points.
    let point: CGPoint

    /// The size of the window, in points.
    let windowSize: CGSize

    /// The name of the control or the cell the touched view is part of, or of the view
    /// itself.
    let elementName: String

    /// Tells the screen the element is on from other screens, by its view controller.
    let screen: String

    /// - Parameter touch: The touch that starts.
    /// - Returns: `nil` for a tap that is left out: one on a view that is tapped
    ///   fast on purpose, or in a window above the normal level, which is no screen
    ///   of the application, such as the keyboard or the content this SDK shows.
    init?(_ touch: UITouch, at point: CGPoint) {
        guard let window = touch.window, window.windowLevel == .normal else { return nil }

        let touched = touch.view ?? window
        let element = Self.withContainers(touched).first { $0 is UIControl || $0 is UITableViewCell || $0 is UICollectionViewCell } ?? touched
        let isIgnored = Self.withContainers(element).contains {
            $0 is UIStepper || $0.accessibilityIdentifier?.contains(Self.ignoreMarker) == true
        }
        guard !isIgnored else { return nil }

        self.time = touch.timestamp
        self.point = point
        self.windowSize = window.bounds.size
        self.elementName = Self.name(of: element)
        self.screen = Self.screen(of: element)
    }

    /// Names an element by its class and ID, such as "UIButton#pay", or without an
    /// ID after up to two views it is in, such as "CartView > UIImageView".
    private static func name(of element: UIView) -> String {
        var names: [String] = []
        for view in withContainers(element).prefix(nameLevels) {
            let className = className(of: view)
            guard let identifier = view.accessibilityIdentifier, isStable(identifier) else {
                names.insert(className, at: 0)
                continue
            }
            names.insert("\(className)#\(identifier)", at: 0)
            break
        }
        return String(names.joined(separator: " > ").prefix(maxNameLength))
    }

    /// The identity of the view controller an element is in, or nothing without one.
    private static func screen(of element: UIView) -> String {
        sequence(first: element as UIResponder) { $0.next }
            .first { $0 is UIViewController }
            .map { "\(ObjectIdentifier($0))" } ?? ""
    }

    /// A view and the views it is in, from the inside out.
    private static func withContainers(_ view: UIView) -> UnfoldFirstSequence<UIView> {
        sequence(first: view) { $0.superview }
    }

    /// The name of a view's class, without the generic arguments that a SwiftUI
    /// hosting view has. `classForCoder` is the class the application knows, also
    /// while an observed view is of a class the system made for it.
    private static func className(of view: UIView) -> String {
        String(String(describing: view.classForCoder).prefix { $0 != "<" })
    }

    /// Whether an accessibility identifier names the same view for every user and in
    /// every release. One with white space can be a text the user sees, and one with
    /// 3 digits in a row looks generated.
    private static func isStable(_ identifier: String) -> Bool {
        identifier.range(of: "^(?!.*[0-9]{3})[A-Za-z0-9_.-]+$", options: .regularExpression) != nil
    }
}
#endif
