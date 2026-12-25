import Foundation

/// Decides which size a terminal is drawn at and when to ask tmux for one.
///
/// A tmux session has one size, shared by every device showing it. A device that
/// finds nobody else sizing a session fits it to its own view. One that finds
/// another device there leaves the size alone until its owner turns to it.
public struct SizeNegotiator: Equatable, Sendable {
    private enum Standing {
        case unknown, ours, theirs
    }

    /// The view is one that resizes, and its window has a single pane.
    public var mayResize = false
    /// What fits the view now.
    public var wanted: GridSize?
    /// The size sent over the current connection.
    public private(set) var sent: GridSize?

    private var pane: GridSize?
    private var standing = Standing.unknown
    /// The owner has turned to this device, and no listing since has told whose size it is.
    private var isClaimed = false
    private var isBorrowing = false
    /// A listing requested before this is out of date.
    private var changedAt = Date.distantPast

    public init(pane: GridSize?) {
        self.pane = pane
    }

    public var shown: GridSize? {
        mayResize && standing == .ours ? wanted ?? pane : pane ?? wanted
    }

    /// Another device has made it a size that does not fit here.
    public var isBorrowable: Bool {
        guard mayResize, standing == .theirs, let pane, let wanted else { return false }
        // Also covers this device's own dropped connection, which the hub counts
        // for up to a minute: its size is still the one wanted here.
        return pane != wanted
    }

    /// Also called after a drop. The new connection has no claim on the size.
    public mutating func connected(now: Date) {
        sent = nil
        standing = .unknown
        changedAt = now
    }

    /// Takes in a listing.
    public mutating func reported(pane: GridSize?, sizedBy: Int, requestedAt: Date) {
        guard requestedAt >= changedAt else { return }
        changedAt = requestedAt
        let others = sizedBy - (sent == nil ? 0 : 1)
        let isHeldHere = sent != nil && pane == sent
        self.pane = pane
        standing = pane == nil || others <= 0 || isHeldHere ? .ours : .theirs
        if standing == .ours { isClaimed = false }
    }

    /// The size to send now, if any. While another device holds the size, tmux
    /// keeps the latest one sent here for when that device leaves.
    public mutating func takeResize(now: Date) -> GridSize? {
        guard mayResize, let wanted, wanted != sent else { return nil }
        if isBorrowing {
            isBorrowing = false
            standing = .ours
        }
        switch standing {
        case .unknown: return nil
        case .theirs where sent == nil: return nil
        case .theirs: break
        case .ours: pane = wanted
        }
        sent = wanted
        changedAt = now
        return wanted
    }

    /// The owner has turned to this device, which is to have the size.
    /// - Returns: whether that needs a new listing, as another device can have taken the
    ///   size since the last one.
    public mutating func claim(now: Date) -> Bool {
        guard mayResize, !isBorrowing else { return false }
        guard standing == .ours else {
            isClaimed = true
            return false
        }
        // Or typing would ask with every key.
        guard now > changedAt + 1 else { return false }
        isClaimed = true
        pane = shown
        standing = .unknown
        changedAt = now
        return true
    }

    /// The owner has turned to another session.
    public mutating func unclaim() {
        isClaimed = false
        isBorrowing = false
    }

    /// Whether a claim is to be met now. tmux gives the size only to a new connection, so
    /// this must be followed by a reconnect.
    public mutating func borrows() -> Bool {
        guard isClaimed, standing == .theirs, wanted != nil else { return false }
        isClaimed = false
        isBorrowing = isBorrowable
        return isBorrowing
    }
}
