import AgentMonCore
import Foundation
import Testing

private let mac = GridSize(cols: 200, rows: 50)
private let phone = GridSize(cols: 50, rows: 40)

@Suite struct SizeNegotiatorTests {
    /// Drives a negotiator along a timeline, one second per step.
    private struct Timeline {
        var sizes: SizeNegotiator
        var now = Date(timeIntervalSince1970: 0)

        init(wanted: GridSize?, pane: GridSize? = nil) {
            sizes = SizeNegotiator(pane: pane)
            sizes.mayResize = true
            sizes.wanted = wanted
            connect()
        }

        mutating func connect() {
            now += 1
            sizes.connected(now: now)
        }

        mutating func report(_ pane: GridSize?, sizedBy: Int) {
            now += 1
            sizes.reported(pane: pane, sizedBy: sizedBy, requestedAt: now)
        }

        mutating func claim() { sizes.claim() }
        mutating func borrows() -> Bool { sizes.borrows() }

        mutating func borrow() {
            claim()
            _ = borrows()
            connect()
        }

        mutating func send() -> GridSize? {
            now += 1
            return sizes.takeResize(now: now)
        }
    }

    @Test func aloneFits() {
        var line = Timeline(wanted: phone, pane: mac)
        #expect(line.send() == nil)
        #expect(line.sizes.shown == mac)
        line.report(mac, sizedBy: 0)
        #expect(line.send() == phone)
        #expect(line.send() == nil)
        line.report(phone, sizedBy: 1)
        #expect(line.sizes.shown == phone)
        #expect(!line.sizes.isBorrowable)
    }

    @Test func watcherNeverSends() {
        var line = Timeline(wanted: phone)
        line.sizes.mayResize = false
        line.report(mac, sizedBy: 0)
        #expect(line.send() == nil)
        #expect(line.sizes.shown == mac)
        line.report(mac, sizedBy: 1)
        #expect(!line.sizes.isBorrowable)
        line.claim()
        #expect(line.borrows() == false)
        line.connect()
        #expect(line.send() == nil)
    }

    @Test func oldAgentFits() {
        var line = Timeline(wanted: phone)
        line.report(nil, sizedBy: 0)
        #expect(line.send() == phone)
        #expect(line.sizes.shown == phone)
        #expect(!line.sizes.isBorrowable)
    }

    @Test func phoneOpensMacSession() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 1)
        #expect(line.send() == nil)
        #expect(line.sizes.shown == mac)
        #expect(line.sizes.isBorrowable)
    }

    @Test func fitBorrows() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 1)
        line.borrow()
        #expect(line.send() == phone)
        #expect(line.sizes.shown == phone)
        line.report(phone, sizedBy: 2)
        #expect(line.sizes.shown == phone)
        #expect(!line.sizes.isBorrowable)
        #expect(line.send() == nil)
    }

    @Test func macKeepsSendingWhileBorrowed() {
        var line = Timeline(wanted: mac)
        line.report(mac, sizedBy: 0)
        #expect(line.send() == mac)
        line.report(phone, sizedBy: 2)
        #expect(line.sizes.shown == phone)
        #expect(line.sizes.isBorrowable)

        let narrower = GridSize(cols: 180, rows: 50)
        line.sizes.wanted = narrower
        #expect(line.send() == narrower)
        #expect(line.sizes.shown == phone)

        line.report(narrower, sizedBy: 1)
        #expect(line.sizes.shown == narrower)
        #expect(!line.sizes.isBorrowable)
    }

    /// A new connection asked for before, and the one for the size, are not the same.
    @Test func onlyAClaimThatWasMetTakesTheSizeAtOnce() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 1)
        line.claim()
        line.connect()
        #expect(line.send() == nil)
        line.report(mac, sizedBy: 1)
        #expect(line.borrows() == true)
        line.sizes.disconnected()
        line.connect()
        #expect(line.send() == nil)
    }

    @Test func dropDoesNotSteal() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 1)
        line.borrow()
        #expect(line.send() == phone)
        line.connect()
        #expect(line.send() == nil)
        #expect(line.sizes.shown == phone)
        line.report(mac, sizedBy: 1)
        #expect(line.send() == nil)
        #expect(line.sizes.isBorrowable)
    }

    @Test func ownGhostIsQuiet() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 0)
        #expect(line.send() == phone)
        line.connect()
        line.report(phone, sizedBy: 1)
        #expect(line.sizes.shown == phone)
        #expect(!line.sizes.isBorrowable)
        line.report(phone, sizedBy: 0)
        #expect(line.send() == phone)
    }

    @Test func holderRotates() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 1)
        line.borrow()
        #expect(line.send() == phone)
        line.report(phone, sizedBy: 2)
        let sideways = GridSize(cols: 100, rows: 20)
        line.sizes.wanted = sideways
        #expect(line.send() == sideways)
        #expect(line.sizes.shown == sideways)
        #expect(!line.sizes.isBorrowable)
    }

    @Test func aPaneThatLosesARowToABorderIsStillHeldAfterTurning() {
        var line = Timeline(wanted: phone, pane: mac)
        line.report(mac, sizedBy: 1)
        line.borrow()
        #expect(line.send() == phone)
        line.report(GridSize(cols: phone.cols, rows: phone.rows - 1), sizedBy: 2)
        line.sizes.wanted = GridSize(cols: 100, rows: 20)
        #expect(line.send() == GridSize(cols: 100, rows: 20))
        line.claim()
        #expect(line.borrows() == false)
    }

    @Test func staleReportIgnored() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 0)
        let requested = line.now
        #expect(line.send() == phone)
        line.sizes.reported(pane: mac, sizedBy: 1, requestedAt: requested)
        #expect(line.sizes.shown == phone)
        line.connect()
        line.sizes.reported(pane: mac, sizedBy: 0, requestedAt: requested)
        #expect(line.send() == nil)
    }

    @Test func nothingIsSentBeforeTheViewHasASize() {
        var line = Timeline(wanted: nil)
        line.report(mac, sizedBy: 0)
        #expect(line.send() == nil)
        #expect(line.sizes.shown == mac)
    }

    @Test func aClaimWaitsForTheNextListingAndCountsOnce() {
        var line = Timeline(wanted: phone)
        line.claim()
        #expect(line.borrows() == false)
        line.report(mac, sizedBy: 1)
        #expect(line.borrows() == true)
        #expect(line.borrows() == false)
        line.connect()
        #expect(line.send() == phone)
        line.report(mac, sizedBy: 2)
        #expect(line.sizes.isBorrowable)
        #expect(line.borrows() == false)
    }

    @Test func aClaimEndsWithAListingThatNamesNobodyElse() {
        var line = Timeline(wanted: phone)
        line.claim()
        line.report(mac, sizedBy: 0)
        #expect(line.send() == phone)
        line.report(mac, sizedBy: 2)
        #expect(line.borrows() == false)
    }

    @Test func aClaimWaitsForTheViewToHaveASize() {
        var line = Timeline(wanted: nil)
        line.report(mac, sizedBy: 1)
        line.claim()
        #expect(line.borrows() == false)
        line.sizes.wanted = phone
        #expect(line.borrows() == true)
    }

    /// Or it would take the size back after the owner has gone on to the other device.
    @Test func aClaimOnItsOwnSizeIsNotKept() {
        var line = Timeline(wanted: phone)
        line.report(mac, sizedBy: 0)
        #expect(line.send() == phone)
        line.claim()
        line.report(mac, sizedBy: 2)
        #expect(line.borrows() == false)
        line.claim()
        #expect(line.borrows() == true)
    }

    @Test func aClaimEndsOnceTheSizeIsSent() {
        var line = Timeline(wanted: nil)
        line.report(mac, sizedBy: 0)
        line.claim()
        line.sizes.wanted = phone
        #expect(line.send() == phone)
        line.report(mac, sizedBy: 2)
        #expect(line.borrows() == false)
    }

    @Test func aClaimIsGivenUp() {
        var line = Timeline(wanted: phone)
        line.claim()
        line.sizes.unclaim()
        line.report(mac, sizedBy: 1)
        #expect(line.borrows() == false)
        line.claim()
        #expect(line.borrows() == true)
        line.sizes.unclaim()
        line.connect()
        #expect(line.send() == nil)
    }
}
