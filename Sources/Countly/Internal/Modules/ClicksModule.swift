//
//  ClicksModule.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import Foundation

#if os(iOS)
import UIKit
#endif

/// Finds rage clicks, 4 taps on one spot of the screen within a second, and records
/// each as a `[CLY]_action` event of the type `rage_click`.
///
/// Only iOS has touches to follow. On the other platforms the module does nothing.
final class ClicksModule: ModuleBase {

    override class var moduleName: String { "Clicks" }

    #if os(iOS)

    private static let tapsInRageClick = 4
    private static let maxDuration: TimeInterval = 1
    private static let maxDistance: CGFloat = 30
    private static let maxPerView = 10

    /// Taps that come fast on one spot, with what the first of them records when the
    /// row becomes a rage click.
    private struct Row {
        let point: CGPoint
        let timestamp: TimeInterval
        let segmentation: [String: Any]
        let stay: String
        var lastTimes: [TimeInterval] = []
        var isRecorded = false
    }

    /// The row that is followed. Used on the main thread only, like the counts below.
    private var row: Row?
    private var countedStay: String?
    private var countInStay = 0

    /// Adds a tap to the row it continues, or starts a new row with it. A row is a
    /// rage click once its last 4 taps fall within a second, which records it once.
    func handle(_ tap: Tap) {
        guard core.modules.consent.hasConsent(for: .clicks) else { return }

        var current = rowContinued(by: tap) ?? rowStarted(by: tap)
        current.lastTimes = current.lastTimes.suffix(Self.tapsInRageClick - 1) + [tap.time]

        let isRageClick = !current.isRecorded
            && current.lastTimes.count == Self.tapsInRageClick
            && tap.time - current.lastTimes[0] <= Self.maxDuration
        current.isRecorded = current.isRecorded || isRageClick
        row = current

        if isRageClick {
            recordRageClick(current)
        }
    }

    /// The followed row when a tap continues it: soon after its last tap and close to
    /// its first one.
    private func rowContinued(by tap: Tap) -> Row? {
        guard let row, let lastTime = row.lastTimes.last,
              tap.time - lastTime <= Self.maxDuration,
              hypot(tap.point.x - row.point.x, tap.point.y - row.point.y) <= Self.maxDistance else { return nil }
        return row
    }

    /// A new row, with the time, place, element and view of the tap that starts it.
    private func rowStarted(by tap: Tap) -> Row {
        let views = core.modules.views
        var segmentation: [String: Any] = [
            "type": "rage_click",
            "x": Int(tap.point.x.rounded()),
            "y": Int(tap.point.y.rounded()),
            "width": Int(tap.windowSize.width.rounded()),
            "height": Int(tap.windowSize.height.rounded()),
            "sel": tap.elementName,
        ]
        if let viewName = views.currentViewName, !viewName.isEmpty {
            segmentation["view"] = viewName
        }

        // An application that records no views has only its screens to tell one stay from the next.
        let screen = tap.viewController.map { "\(ObjectIdentifier($0))" } ?? ""
        return Row(point: tap.point,
                   timestamp: Date().timeIntervalSince1970 - (ProcessInfo.processInfo.systemUptime - tap.time),
                   segmentation: segmentation,
                   stay: views.currentViewID ?? screen)
    }

    /// Records a row of taps as a rage click, at most 10 in one stay on a view.
    private func recordRageClick(_ row: Row) {
        if countedStay != row.stay {
            countedStay = row.stay
            countInStay = 0
        }

        guard countInStay < Self.maxPerView else {
            logD("recordRageClick", "the rage click is not recorded, this stay on the view has the most already, maxPerView: [\(Self.maxPerView)]")
            return
        }
        countInStay += 1

        logI("recordRageClick", "recording a rage click, element: [\(row.segmentation["sel"] ?? "")]")
        core.modules.events.recordReservedEvent(ReservedEventKey.action, segmentation: row.segmentation, timestamp: row.timestamp)
    }

    // MARK: - Lifecycle

    override func didInit() {
        guard core.config.enableRageClickTracking else { return }

        guard !core.config.disableSwizzling else {
            logI("didInit", "rage clicks will not be recorded, reason: swizzling is disabled by configuration")
            return
        }

        TapTracker.shared.register(self)
        logD("didInit", "rage clicks will be recorded")
    }

    override func halt(clearStorage: Bool) {
        TapTracker.shared.deregister(self)
        logD("halt", "clicks module is halted, rage clicks will no longer be recorded")
    }

    #endif
}
