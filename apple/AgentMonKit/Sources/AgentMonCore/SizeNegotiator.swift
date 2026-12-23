import Foundation

/// Decides which size a terminal is drawn at and when to ask tmux for one.
///
/// A tmux session has one size, shared by every device showing it. A device that
/// finds nobody else sizing a session fits it to its own view. One that finds
/// another device there leaves the size alone and offers to borrow it.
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
    private var fitRequested = false
    private var changedAt = Date.distantPast

    public init(pane: GridSize?) {
        self.pane = pane
    }

    /// The size to draw at.
    public var shown: GridSize? {
        mayResize && standing == .ours ? wanted ?? pane : pane ?? wanted
    }

    public var offersFit: Bool {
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

    /// Takes in a listing. One requested before the last connect or send
    /// describes a size that no longer applies.
    public mutating func reported(pane: GridSize?, sizedBy: Int, requestedAt: Date) {
        guard requestedAt >= changedAt else { return }
        let others = sizedBy - (sent == nil ? 0 : 1)
        let isHeldHere = sent != nil && pane == sent
        self.pane = pane
        standing = pane == nil || others <= 0 || isHeldHere ? .ours : .theirs
    }

    /// The size to send now, if any. While another device holds the size, tmux
    /// keeps the latest one sent here for when that device leaves.
    public mutating func takeResize(now: Date) -> GridSize? {
        guard mayResize, let wanted, wanted != sent else { return nil }
        if fitRequested {
            fitRequested = false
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

    /// Borrows the size. tmux gives it only to a new connection, so this must be
    /// followed by a reconnect.
    public mutating func fit() {
        fitRequested = mayResize
    }
}
