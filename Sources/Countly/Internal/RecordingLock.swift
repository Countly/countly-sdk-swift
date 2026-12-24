//
//  RecordingLock.swift
//
//  This code is provided under the MIT License.
//
//  Please visit www.count.ly for more information.
//

import Foundation

/// Keeps a consent decision and a change of the user from coming in the middle of
/// a call that records something, so nothing of that call is left for later.
///
/// Used only in temporary consent mode. Without it the lock does nothing, and calls
/// on several threads run side by side as before.
///
/// Recursive, since one recording call can lead to another one. A recording call
/// takes it before any other lock of the SDK. The report of a detected crash never
/// takes it, because the thread that holds it may not go on.
final class RecordingLock {

    private let recursiveLock: NSRecursiveLock?

    /// - Parameter isUsed: whether the instance runs in temporary consent mode.
    init(isUsed: Bool) {
        recursiveLock = isUsed ? NSRecursiveLock() : nil
    }

    func lock() { recursiveLock?.lock() }

    func unlock() { recursiveLock?.unlock() }
}
