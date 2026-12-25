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

    /// The owner has turned to this device.
    private enum Claim {
        case none
        /// Until it is known whose size it is.
        case waiting
        /// Until the new connection is open.
        case borrowing
    }

    /// The view is one that resizes, and its window has a single pane.
    public var mayResize = false
    /// What fits the view now.
    public var wanted: GridSize?
    /// The size sent over the current connection.
    public private(set) var sent: GridSize?

    private var pane: GridSize?
    private var standing = Standing.unknown
    private var claimed = Claim.none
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
        // tmux takes a row for `pane-border-status` and some columns for `pane-scrollbars`.
        // Such a pane never has the size sent, however often that is sent again.
        if wanted == sent, (0...5).contains(wanted.cols - pane.cols), (0...1).contains(wanted.rows - pane.rows) {
            return false
        }
        // Also covers this device's own dropped connection, which the hub counts
        // for up to a minute: its size is still the one wanted here.
        return pane != wanted
    }

    /// The new connection has no claim on the size, unless it was opened for that.
    public mutating func connected(now: Date) {
        sent = nil
        standing = claimed == .borrowing ? .ours : .unknown
        if claimed == .borrowing { claimed = .none }
        changedAt = now
    }

    /// The connection is lost or given up, and with it the size. Whether another device has
    /// it now is not known. A retry that nobody waits for must not take it.
    public mutating func disconnected() {
        sent = nil
        if standing == .ours { standing = .unknown }
        if claimed == .borrowing { claimed = .none }
    }

    /// Takes in a listing. One requested before the last connect or send
    /// describes a size that no longer applies.
    public mutating func reported(pane: GridSize?, sizedBy: Int, requestedAt: Date) {
        guard requestedAt >= changedAt else { return }
        let others = sizedBy - (sent == nil ? 0 : 1)
        let isHeldHere = sent != nil && pane == sent
        self.pane = pane
        standing = pane == nil || others <= 0 || isHeldHere ? .ours : .theirs
        if standing == .ours, claimed == .waiting { claimed = .none }
    }

    /// The size to send now, if any. While another device holds the size, tmux
    /// keeps the latest one sent here for when that device leaves.
    public mutating func takeResize(now: Date) -> GridSize? {
        guard mayResize, let wanted, wanted != sent else { return nil }
        switch standing {
        case .unknown: return nil
        case .theirs where sent == nil: return nil
        case .theirs: break
        case .ours: pane = wanted
        }
        if claimed == .waiting { claimed = .none }
        sent = wanted
        changedAt = now
        return wanted
    }

    /// The owner has turned to this device, which is to have the size. Nothing to do if it
    /// has it, as far as it knows: an act kept from then could take the size back after the
    /// owner has gone on to another device.
    public mutating func claim() {
        guard mayResize, claimed == .none, standing != .ours || sent == nil else { return }
        claimed = .waiting
    }

    /// The owner has turned to another session, or no new connection was to be had.
    public mutating func unclaim() { claimed = .none }

    /// Whether a claim is to be met now. tmux gives the size only to a new connection, so
    /// this must be followed by a handover to one.
    public mutating func borrows() -> Bool {
        guard claimed == .waiting, standing == .theirs, wanted != nil else { return false }
        claimed = isBorrowable ? .borrowing : .none
        return claimed == .borrowing
    }
}
