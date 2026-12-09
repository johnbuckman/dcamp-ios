import XCTest
@testable import dcamp

/// NewForYouStore against the offline fixture server (forward-only read positions,
/// "<latest_at>,<mid>" cursor), reached through a URLProtocol so the real DcampAPI
/// encoding and envelope checks run.
@MainActor
final class NewForYouStoreTests: XCTestCase {
    private func store(_ mode: String = "populated", latency: Duration = .zero) -> (NewForYouStore, NewForYouFixtureServer) {
        let server = NewForYouFixtureServer(mode: mode, latency: latency)
        FixtureProtocol.server = server
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FixtureProtocol.self]
        return (NewForYouStore(api: DcampAPI(session: URLSession(configuration: cfg))), server)
    }

    // MARK: 4.1 loading, paging, count

    func testFirstPageAndCount() async {
        let (s, _) = store()
        await s.load()
        XCTAssertNil(s.loadError)
        XCTAssertEqual(s.rows.count, NewForYouStore.pageSize)
        XCTAssertEqual(s.rows.first?.mid, 101, "newest unread first")
        XCTAssertEqual(s.count, 36)
        XCTAssertNotNil(s.snapshot)
        XCTAssertTrue(s.canLoadMore)
    }

    func testPagingAcrossASameSecondTieNeitherDropsNorRepeats() async {
        let (s, _) = store()
        await s.load()
        await s.loadMore()
        XCTAssertEqual(s.rows.count, 36)
        XCTAssertEqual(Set(s.rows.map(\.mid)).count, 36, "no repeats")
        // 328 ends page 1 and 327 (same second, lower id) starts page 2.
        XCTAssertEqual(s.rows[NewForYouStore.pageSize - 1].mid, 328)
        XCTAssertEqual(s.rows[NewForYouStore.pageSize].mid, 327, "the tied topic after the cursor still arrives")
        XCTAssertFalse(s.canLoadMore)
    }

    func testCountFromAOneRowPage() async {
        let (s, _) = store()
        await s.refreshCount()
        XCTAssertEqual(s.count, 36)
        XCTAssertTrue(s.rows.isEmpty, "the count call doesn't fill the list")
    }

    func testLoadErrorIsNotCaughtUp() async {
        let (s, _) = store("error")
        await s.load()
        XCTAssertNotNil(s.loadError)
        XCTAssertFalse(s.loaded)
        XCTAssertTrue(s.visibleRows.isEmpty)
    }

    func testCountKeepsLastValueWhenItFails() async {
        let (s, _) = store()
        await s.refreshCount()
        FixtureProtocol.server = NewForYouFixtureServer(mode: "error", latency: .zero)
        await s.refreshCount()
        XCTAssertEqual(s.count, 36)
    }

    func testEmpty() async {
        let (s, _) = store("empty")
        await s.load()
        XCTAssertTrue(s.loaded)
        XCTAssertNil(s.loadError)
        XCTAssertTrue(s.visibleRows.isEmpty)
        XCTAssertEqual(s.count, 0)
    }

    // MARK: 4.2 held marks, undo, flush

    func testMarkHidesAndUndoBringsBackWithoutSending() async {
        let (s, server) = store()
        await s.load()
        let first = s.rows[0], second = s.rows[1]
        s.mark(first)
        s.mark(second)
        XCTAssertFalse(s.visibleRows.contains(first))
        XCTAssertEqual(s.count, 34)
        XCTAssertEqual(s.undoManager.undoActionName, "Mark Read")

        s.undoManager.undo()
        XCTAssertTrue(s.visibleRows.contains(second), "one undo restores only the latest mark")
        XCTAssertFalse(s.visibleRows.contains(first))
        s.undoManager.undo()
        XCTAssertEqual(s.visibleRows.first, first, "back in its place")
        XCTAssertEqual(s.count, 36)
        await s.leave()
        let sent = await server.lastRead
        XCTAssertNil(sent, "undone marks never reach the server")
    }

    func testFlushSendsOneBatchAndEndsUndo() async {
        let (s, server) = store()
        await s.load()
        let picked = Array(s.rows.prefix(3))
        picked.forEach { s.mark($0) }
        await s.leave()
        let sent = await server.lastRead
        XCTAssertEqual(sent?["items"], picked.map { "\($0.mid):\($0.latestAt)" }.joined(separator: ","))
        XCTAssertFalse(s.undoManager.canUndo)
        XCTAssertEqual(s.count, 33)
        await s.load()
        XCTAssertFalse(s.rows.contains { r in picked.contains { $0.mid == r.mid } }, "gone on the server")
    }

    func testFailedFlushReportsAndRowsReturn() async {
        let (s, _) = store()
        await s.load()
        let row = s.rows[0]
        s.mark(row)
        FixtureProtocol.server = NewForYouFixtureServer(mode: "read-error", latency: .zero)
        await s.flush()
        XCTAssertNotNil(s.actionError)
        XCTAssertTrue(s.visibleRows.contains(row), "still unread, so it shows again")
        XCTAssertFalse(s.undoManager.canUndo)
    }

    func testReplyAfterTheShownRowStaysUnread() async {
        let (s, _) = store("late")
        await s.load()
        s.mark(s.rows.first { $0.mid == 101 }!)
        await s.flush()
        await s.load()
        let again = s.rows.first { $0.mid == 101 }
        XCTAssertEqual(again?.unreadCount, 1, "only the reply posted after the shown latest_at")
        XCTAssertTrue(s.visibleRows.contains { $0.mid == 101 }, "a marked row with a newer reply shows again")
    }

    func testMarkAllIsBoundedBySnapshot() async {
        let (s, server) = store("late")
        await s.load()
        let snap = s.snapshot
        await s.markAll()
        XCTAssertNil(s.actionError)
        XCTAssertTrue(s.visibleRows.isEmpty)
        let sent = await server.lastRead
        XCTAssertEqual(sent?["through"], snap.map(String.init))
        await s.load()
        XCTAssertEqual(s.rows.map(\.mid), [101], "the reply after the snapshot survives")
        XCTAssertEqual(s.visibleRows.map(\.mid), [101], "and shows, though Mark all read hid it")
    }

    func testMarkEverything() async throws {
        let (s, server) = store()
        await s.refreshCount()
        try await s.markEverything()
        XCTAssertEqual(s.count, 0, "mentions and DMs aren't in the count")
        _ = try await server.data("mark_read", ["scope": "all"])
        await s.refreshCount()
        XCTAssertEqual(s.count, 0)
        let sent = await server.lastRead
        XCTAssertEqual(sent?["all"], "1")
    }

    func testMarkEverythingThrowsOnFailure() async {
        let (s, _) = store("read-error")
        await s.refreshCount()
        do {
            try await s.markEverything()
            XCTFail("the avatar menu must be able to report the New step failing")
        } catch {}
        XCTAssertEqual(s.count, 36)
    }

    // MARK: Audit fixes

    func testRowsStayHiddenWhileTheirMarkIsSent() async throws {
        let (s, _) = store(latency: .milliseconds(300))
        await s.load()
        let row = s.rows[0]
        s.mark(row)
        let sending = Task { await s.flush() }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(s.visibleRows.contains(row), "no flash back while it's being sent")
        XCTAssertEqual(s.count, 35)
        s.mark(row)                                   // a second swipe can't double-count it
        await sending.value
        XCTAssertFalse(s.visibleRows.contains(row))
        XCTAssertEqual(s.count, 35)
    }

    func testNotCaughtUpWhileAPageIsLeft() async {
        let (s, _) = store()
        await s.load()
        s.rows.forEach { s.mark($0) }
        XCTAssertTrue(s.visibleRows.isEmpty)
        XCTAssertTrue(s.canLoadMore)
        XCTAssertFalse(s.isCaughtUp, "six topics are still on page 2")
        await s.loadMore()
        XCTAssertEqual(s.visibleRows.count, 6)
    }

    func testALoadMoreAnsweringAfterMarkAllIsDropped() async throws {
        let (s, _) = store(latency: .milliseconds(200))
        await s.load()
        let more = Task { await s.loadMore() }
        try await Task.sleep(for: .milliseconds(20))
        await s.markAll()
        await more.value
        XCTAssertTrue(s.rows.isEmpty, "the old page 2 must not come back")
        XCTAssertFalse(s.canLoadMore)
        XCTAssertTrue(s.isCaughtUp)
    }

    /// A held mark that fails to send doesn't stop Mark everything: the read-all and the
    /// menu's `mark_read` cover it, so it isn't reported either.
    func testMarkEverythingGoesOnPastAFailedFlush() async throws {
        let (s, server) = store()
        await s.load()
        s.mark(s.visibleEntries.first { $0.id == "d8" }!)
        await server.setExtrasDown(true)              // the DM's re-read fails
        try await s.markEverything()
        XCTAssertNil(s.actionError)
        XCTAssertTrue(s.rows.isEmpty)
        let sent = await server.lastRead
        XCTAssertEqual(sent?["all"], "1")
    }

    func testAnOpenedTopicStaysGoneOnTheWayBack() async {
        let (s, server) = store()
        await s.load()
        let row = s.rows[0]
        s.noteOpened(.topic(row, mentions: []))
        XCTAssertFalse(s.visibleRows.contains(row))
        XCTAssertEqual(s.count, 35)
        // Back before the server has caught up: still hidden, still counted out once.
        await s.refreshInPlace()
        XCTAssertFalse(s.visibleRows.contains(row))
        XCTAssertEqual(s.count, 35)
        // The server has marked it read.
        await server.opened(row.mid)
        await s.refreshInPlace()
        XCTAssertFalse(s.rows.contains { $0.mid == row.mid })
        XCTAssertEqual(s.count, 35)
        XCTAssertEqual(s.visibleRows.count, 30, "re-read: the next topic moves up into the 30")
    }

    /// Opened from New, then Home without passing back through New: the pill refreshes
    /// from the server, which already leaves the topic out. It must not drop twice.
    func testAnOpenedTopicIsCountedOutOnceFromHome() async {
        let (s, server) = store()
        await s.load()
        let row = s.rows[0]
        s.noteOpened(.topic(row, mentions: []))
        await s.refreshCount()   // the server hasn't caught up yet
        XCTAssertEqual(s.count, 35)
        await server.opened(row.mid)
        await s.refreshCount()
        XCTAssertEqual(s.count, 35, "the server's total already leaves it out")
        XCTAssertFalse(s.rows.contains { $0.mid == row.mid })
    }

    /// A row tapped before topics arrive pushes a screen, which cancels the first load:
    /// that is not an error, and the page loads in full when it comes back.
    func testACancelledFirstLoadIsNotAnError() async {
        let (s, _) = store(latency: .milliseconds(500))
        let first = Task { await s.load() }
        try? await Task.sleep(for: .milliseconds(150))
        first.cancel()
        await first.value
        XCTAssertNil(s.loadError, "no 'cancelled' banner")
        XCTAssertFalse(s.loaded, "so Back loads in full, not in place")
        await s.load()
        XCTAssertTrue(s.loaded)
        XCTAssertEqual(s.rows.count, 30)
    }

    func testRefreshInPlaceKeepsLoadedPages() async {
        let (s, _) = store()
        await s.load()
        await s.loadMore()
        XCTAssertEqual(s.rows.count, 36)
        await s.refreshInPlace()
        XCTAssertEqual(s.rows.count, 36, "the reader's place isn't cut back to page 1")
        XCTAssertFalse(s.canLoadMore)
    }

    // MARK: Reactions

    /// The bell's reaction roundup is one row (not in the pill's count). Marking it read
    /// clears only the roundup (boosts=1), never the whole bell.
    func testReactionsRowMarksReadWithBoostsOnly() async {
        let (s, server) = store()
        await s.load()
        guard let r = s.visibleEntries.first(where: { $0.id == "r" }) else { return XCTFail("no reactions row") }
        s.mark(r)
        XCTAssertEqual(s.count, 36)
        await s.flush()
        let cleared = await server.reactionsCleared
        XCTAssertEqual(cleared, 1)
        let lastIDs = await server.lastActivityRead
        XCTAssertNil(lastIDs, "no plain activity_read: that would clear the whole bell")
        XCTAssertNil(s.reactions)
        await s.refreshCount()
        XCTAssertEqual(s.count, 36, "stays read on the server")
        XCTAssertEqual(s.mentions.map(\.ids), ["9002", "9001"], "the mentions are still unread")
    }

    func testMarkAllAndMarkEverythingClearReactions() async {
        let (s, server) = store()
        await s.load()
        await s.markAll()
        var cleared = await server.reactionsCleared
        XCTAssertEqual(cleared, 1)
        XCTAssertNil(s.reactions)

        let (s2, server2) = store()
        await s2.load()
        try? await s2.markEverything()
        cleared = await server2.reactionsCleared
        XCTAssertEqual(cleared, 1, "cleared even if mark_read leaves the roundup")
        XCTAssertNil(s2.reactions)
    }

    // MARK: Mentions and DMs

    func testMentionsAndDMsMergeByTime() async {
        let (s, _) = store()
        await s.load()
        let ids = s.visibleEntries.prefix(5).map(\.id)
        XCTAssertEqual(ids, ["t101", "r", "m9002", "d8", "t100"], "newest first, across kinds")
        guard case .topic(_, let ms) = s.visibleEntries[4] else { return XCTFail() }
        XCTAssertEqual(ms.map(\.ids), ["9001"], "the mention in topic 100 marks its row")
        XCTAssertFalse(s.visibleEntries.contains { $0.id == "m9001" }, "not a second row")
        XCTAssertFalse(s.visibleEntries.contains { $0.id == "m9003" || $0.id == "m9004" },
                       "a reply and a read mention are left out")
        XCTAssertEqual(s.count, 36, "topics only: mentions, the DM and reactions are rows, not counted (as on the web)")
    }

    /// The pill counts topics, as on the web: one one-row page, no bell or DM list.
    func testPillCountIsOneOneRowPage() async {
        let (s, server) = store()
        await s.refreshCount()
        XCTAssertEqual(s.count, 36, "the pill counts topics only")
        let asked = await server.requests
        XCTAssertEqual(asked["new_for_you"], 1)
        XCTAssertNil(asked["activity_feed"], "no bell fetch for the count")
        XCTAssertNil(asked["dm_conversations"], "no DM list for the count")
        let limit = await server.lastListLimit
        XCTAssertEqual(limit, 1)
    }

    func testMarkingAMentionAndADMSendsThemAndUndoSendsNothing() async {
        let (s, server) = store()
        await s.load()
        let chat = s.visibleEntries.first { $0.id == "m9002" }!
        let dm = s.visibleEntries.first { $0.id == "d8" }!
        s.mark(chat)
        s.mark(dm)
        XCTAssertEqual(s.count, 36)
        s.undoManager.undo()                          // the DM comes back, unsent
        XCTAssertTrue(s.visibleEntries.contains { $0.id == "d8" })
        await s.flush()
        let sent = await server.lastActivityRead
        XCTAssertEqual(sent, "9002")
        await s.refreshInPlace()
        XCTAssertFalse(s.visibleEntries.contains { $0.id == "m9002" })
        XCTAssertTrue(s.visibleEntries.contains { $0.id == "d8" }, "undone, so still unread")
        XCTAssertEqual(s.count, 36)
    }

    func testMarkingATopicClearsItsMentionToo() async {
        let (s, server) = store()
        await s.load()
        s.mark(s.rows.first { $0.mid == 100 }!)
        await s.flush()
        let sent = await server.lastActivityRead
        XCTAssertEqual(sent, "9001")
        await s.refreshCount()
        XCTAssertEqual(s.count, 35)
    }

    func testOpeningADMHidesItOnTheWayBack() async {
        let (s, server) = store()
        await s.load()
        let dm = s.visibleEntries.first { $0.id == "d8" }!
        s.noteOpened(dm)
        XCTAssertEqual(s.count, 36)
        await server.dmOpened(8)                      // the DM screen read it
        await s.refreshInPlace()
        XCTAssertFalse(s.visibleEntries.contains { $0.id == "d8" })
        XCTAssertEqual(s.count, 36)
    }

    func testMarkAllClearsMentionsAndDMs() async {
        let (s, _) = store()
        await s.load()
        await s.markAll()
        XCTAssertNil(s.actionError)
        await s.refreshCount()
        XCTAssertEqual(s.count, 0)
    }

    func testOlderMentionsWaitForLoadMore() async {
        let (s, server) = store()
        let old = Int(Date().timeIntervalSince1970) - 86_400     // older than every topic
        await server.addToBell(ActivityItem(kind: "mention", subject: "Chat Room", route: "#/chat?m=9",
                                            createdAt: old, preview: "@Fixture yesterday", read: 0, more: 0,
                                            ids: "9005", actor: nil))
        await s.load()
        XCTAssertTrue(s.canLoadMore)
        XCTAssertFalse(s.visibleEntries.contains { $0.id == "m9005" }, "older than page 1's last topic: waits")
        XCTAssertEqual(s.count, 36, "the pill counts topics only")
        await s.loadMore()
        XCTAssertEqual(s.visibleEntries.last?.id, "m9005", "after the last topic, in time order")
    }

    func testAMentionWithoutIDsIsLeftToTheBell() async {
        let (s, server) = store()
        await server.addToBell(ActivityItem(kind: "mention", subject: "Chat Room", route: "#/chat?m=8",
                                            createdAt: Int(Date().timeIntervalSince1970), preview: "@Fixture hi",
                                            read: 0, more: 0, ids: nil, actor: nil))
        await s.load()
        XCTAssertEqual(s.mentions.map(\.ids), ["9002", "9001"], "it couldn't be marked read from here")
        XCTAssertEqual(s.count, 36)
    }

    // MARK: Bounded marks, stale answers, partial failures

    /// Home reappearing re-reads the count while the New list on it re-reads itself: with
    /// a list showing, that's one fetch of each, not two.
    func testACountWhileAListShowsRidesOnTheListRefresh() async {
        let (s, server) = store(latency: .milliseconds(100))
        await s.load()
        s.listAppeared()
        let before = await server.requests
        async let list: Void = s.refreshInPlace()
        async let count: Void = s.refreshCount()
        _ = await (list, count)
        let after = await server.requests
        for action in ["new_for_you", "activity_feed", "dm_conversations"] {
            XCTAssertEqual(after[action, default: 0] - before[action, default: 0], 1, "\(action) fetched once")
        }
        XCTAssertEqual(s.count, 36, "the list's refresh set the count")
        s.listDisappeared()
        await s.refreshCount()
        let later = await server.requests
        XCTAssertEqual(later["new_for_you", default: 0] - after["new_for_you", default: 0], 1, "with no list showing, the count fetches")
        // …and it's the cheap count, not a list refresh, even with mentions loaded.
        let limit = await server.lastListLimit
        XCTAssertEqual(limit, 1, "a one-row page")
        for action in ["activity_feed", "dm_conversations"] {
            XCTAssertEqual(later[action, default: 0], after[action, default: 0], "no \(action) for the count")
        }
    }

    /// Lists coming and going (and a stray extra disappear) leave the count on the cheap
    /// path once none shows.
    func testListsShowingStaysBalanced() async {
        let (s, server) = store()
        await s.load()
        s.listAppeared(); s.listDisappeared(); s.listDisappeared(); s.listAppeared(); s.listDisappeared()
        let before = await server.requests
        await s.refreshCount()
        let after = await server.requests
        let limit = await server.lastListLimit
        XCTAssertEqual(limit, 1, "no list showing: a one-row count")
        XCTAssertEqual(after["activity_feed", default: 0], before["activity_feed", default: 0])
        // A stray disappear doesn't leave the counter below zero: one list appearing
        // afterwards still counts as showing.
        s.listDisappeared(); s.listAppeared()
        let list0 = await server.requests
        async let list: Void = s.refreshInPlace()
        async let count: Void = s.refreshCount()
        _ = await (list, count)
        let list1 = await server.requests
        XCTAssertEqual(list1["new_for_you", default: 0] - list0["new_for_you", default: 0], 1, "the count rode on the list")
    }

    /// Two refreshes asked together (home's count and its list) share one read.
    func testAPlainSecondRefreshSharesTheRunningOne() async throws {
        let (s, server) = store(latency: .milliseconds(200))
        await s.load()
        let before = await server.requests
        async let first: Void = s.refreshInPlace()
        try await Task.sleep(for: .milliseconds(50))
        await s.refreshInPlace(freshAfter: .distantPast)          // older than the running one
        await s.refreshInPlace()
        await first
        let after = await server.requests
        XCTAssertEqual(after["new_for_you", default: 0] - before["new_for_you", default: 0], 1)
    }

    /// Marks that finish sending during an in-place refresh: its total may still count
    /// them, so it's asked again (once).
    func testARefreshThatCrossesAMarkAsksAgain() async throws {
        let (s, server) = store(latency: .milliseconds(200))
        await s.load()
        let row = s.rows[0]
        s.mark(row)
        let before = await server.requests
        let sending = Task { await s.flush() }                     // on its way…
        try await Task.sleep(for: .milliseconds(50))
        await s.refreshInPlace()                                   // …and lands mid-read
        _ = await sending.value
        let after = await server.requests
        XCTAssertEqual(after["new_for_you", default: 0] - before["new_for_you", default: 0], 2, "asked again after the mark")
        XCTAssertEqual(s.count, 35)
        XCTAssertFalse(s.visibleEntries.contains { $0.id == NewForYouEntry.topic(row, mentions: []).id })
    }

    /// Marks landing on the redo too (marking rows one by one) don't keep it going: one
    /// redo, then the page applies.
    func testARefreshRedoesOnlyOnceForMarks() async throws {
        let (s, server) = store(latency: .milliseconds(50))
        await server.setListLatency(.milliseconds(400))            // marks land well inside a read
        await s.load()
        let (a, b) = (s.rows[0], s.rows[1])
        s.mark(a)
        let before = await server.requests
        func reads() async -> Int { (await server.requests)["new_for_you", default: 0] - before["new_for_you", default: 0] }
        let first = Task { await s.flush() }
        try await Task.sleep(for: .milliseconds(10))               // its batch is taken
        let refresh = Task { await s.refreshInPlace() }            // the mark lands mid-read
        for _ in 0..<200 where await reads() < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let started = await reads()
        XCTAssertEqual(started, 2, "the redo started")
        s.mark(b)
        let second = Task { await s.flush() }                      // lands mid-redo
        _ = await (first.value, second.value)
        await refresh.value
        let after = await server.requests
        XCTAssertEqual(after["new_for_you", default: 0] - before["new_for_you", default: 0], 2, "one read, one redo")
        XCTAssertNil(s.topicsError)
        XCTAssertEqual(s.count, 34, "the page applied, both marked rows left out")
    }

    /// After Mark everything the mention and DM rows go too, not only the count.
    func testAfterMarkEverythingReReadsMentionsAndDMs() async throws {
        let (s, server) = store()
        await s.load()
        XCTAssertFalse(s.mentions.isEmpty && s.dms.isEmpty, "the fixture has mention or DM rows")
        _ = try await server.data("mark_read", ["scope": "all"])
        let before = await server.requests
        await s.afterMarkEverything()
        let after = await server.requests
        XCTAssertEqual(after["activity_feed", default: 0] - before["activity_feed", default: 0], 1)
        XCTAssertTrue(s.mentions.isEmpty, "\(s.mentions.count) mentions left")
        XCTAssertTrue(s.dms.isEmpty, "\(s.dms.count) DMs left")
    }

    /// The sidebar re-reads after a navigation; a refresh still running from before it
    /// runs again rather than leaving an answer fetched before the visit. A plain second
    /// call (home's count beside its list) still shares the running one.
    func testARefreshNeedingANewerAnswerRunsAgain() async throws {
        let (s, server) = store(latency: .milliseconds(200))
        await s.load()
        let before = await server.requests
        async let first: Void = s.refreshInPlace()
        try await Task.sleep(for: .milliseconds(50))
        await s.refreshInPlace()                                   // shares the running one
        let mid = Date()
        await s.refreshInPlace(freshAfter: mid)                    // needs a newer answer
        await first
        let after = await server.requests
        XCTAssertEqual(after["new_for_you", default: 0] - before["new_for_you", default: 0], 2, "the running read, then one more")
        XCTAssertGreaterThan(s.lastAsked, mid, "the last read started after it was asked for")
    }

    /// Load more while the list is being re-read in place would append after the old cursor
    /// (skipping or repeating rows): it's skipped while the refresh runs.
    func testLoadMoreIsSkippedDuringAnInPlaceRefresh() async throws {
        let (s, _) = store(latency: .milliseconds(200))
        await s.load()
        let before = s.rows.map(\.mid)
        XCTAssertTrue(s.canLoadMore)
        async let refresh: Void = s.refreshInPlace()
        try await Task.sleep(for: .milliseconds(50))
        await s.loadMore()
        await refresh
        XCTAssertEqual(s.rows.map(\.mid), before, "no page appended over the refresh")
    }

    func testEmptyMentionIDsSendNothing() async throws {
        let (_, server) = store()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FixtureProtocol.self]
        let api = DcampAPI(session: URLSession(configuration: cfg))
        try await api.activityReadIDs([])
        try await api.activityReadIDs(["", ""])
        let sent = await server.lastActivityRead
        XCTAssertNil(sent, "an empty activity_read would clear the whole bell")
    }

    /// A DM message that arrives after the row showed keeps the DM unread: its read
    /// isn't bounded on the server, so it isn't sent, and the row comes back newer.
    func testANewerDMMessageKeepsTheDMUnread() async {
        let (s, server) = store()
        await s.load()
        guard case .dm(let shown) = s.visibleEntries.first(where: { $0.id == "d8" }) else { return XCTFail() }
        s.mark(.dm(shown))
        await server.newActivity()
        await s.flush()
        let reads = await server.dmReads
        XCTAssertEqual(reads, 0, "not read past the message it showed")
        XCTAssertNil(s.actionError, "not a failure")
        guard case .dm(let back) = s.visibleEntries.first(where: { $0.id == "d8" }) else { return XCTFail("the DM comes back") }
        XCTAssertGreaterThan(back.lastAt ?? 0, shown.lastAt ?? 0, "with the newer message")
    }

    func testANewerReactionKeepsTheRoundup() async {
        let (s, server) = store()
        await s.load()
        s.mark(s.visibleEntries.first { $0.id == "r" }!)
        await server.newActivity()
        await s.flush()
        let cleared = await server.reactionsCleared
        XCTAssertEqual(cleared, 0)
        XCTAssertTrue(s.visibleEntries.contains { $0.id == "r" })
        XCTAssertEqual(s.reactions?.moreCount, 3, "the newer roundup")
    }

    func testMarkAllLeavesDMsAndReactionsThatChanged() async {
        let (s, server) = store()
        await s.load()
        await server.newActivity()
        await s.markAll()
        XCTAssertNil(s.actionError)
        XCTAssertEqual(Set(s.visibleEntries.map(\.id)), ["r", "d8"], "topics and mentions went; the newer DM and reactions stay")
        let reads = await server.dmReads
        XCTAssertEqual(reads, 0)
    }

    /// Each part of Mark all read stands alone: the parts that fail keep their rows.
    func testMarkAllFailureKeepsItsRows() async {
        let (s, server) = store()
        await s.load()
        await server.setReadsFail(true)
        await s.markAll()
        XCTAssertNotNil(s.actionError)
        XCTAssertEqual(s.rows.count, NewForYouStore.pageSize, "the topics stay unread")
        XCTAssertEqual(s.mentions.count, 2)
        XCTAssertNotNil(s.reactions)
        XCTAssertFalse(s.visibleEntries.contains { $0.id == "d8" }, "the DM read still went")
    }

    /// An answer fetched before a mark landed lists the row again: it stays hidden and
    /// isn't counted, unless something newer lands on it.
    func testAStaleAnswerDoesNotBringAMarkedRowBack() async {
        let (s, server) = store()
        await s.load()
        let row = s.rows.first { $0.mid == 300 }!
        s.mark(row)
        await s.flush()
        await server.serveStale(mid: 300)
        await s.refreshInPlace()
        XCTAssertTrue(s.rows.contains { $0.mid == 300 }, "the stale answer lists it")
        XCTAssertFalse(s.visibleRows.contains { $0.mid == 300 })
        XCTAssertEqual(s.count, 35)
        await s.refreshCount()
        XCTAssertEqual(s.count, 35)
    }

    /// The count's page doesn't reach every loaded row: one past it is unknown, not gone.
    func testACountPageThatStopsShortKeepsTheRowsPastIt() async {
        let (s, _) = store("many")
        await s.load()
        for _ in 0..<7 { await s.loadMore() }
        XCTAssertEqual(s.rows.count, 236)
        let far = s.rows[220]
        s.mark(far)
        await s.refreshCount()                         // a hidden row, so rows + 20, capped at 200
        XCTAssertTrue(s.rows.contains(far), "held, not dropped")
        s.undoManager.undo()
        XCTAssertTrue(s.visibleRows.contains(far), "undo brings it back")
        XCTAssertEqual(s.count, 236)
    }

    /// A three-digit count from a one-row page.
    func testATopicsOnlyCountAsksForOneRow() async {
        let (s, server) = store("many")
        await s.refreshCount()
        let limit = await server.lastListLimit
        XCTAssertEqual(limit, 1, "no hidden rows, so one row")
        XCTAssertEqual(s.count, 236)
    }

    /// Loading more topics doesn't clear a mentions/DMs error.
    func testAnExtrasErrorOutlivesLoadMore() async {
        let (s, server) = store()
        await server.setExtrasDown(true)
        await s.load()
        XCTAssertNotNil(s.loadError)
        await server.setExtrasDown(false)
        await s.loadMore()
        XCTAssertNotNil(s.loadError, "still says New didn't all load")
        await s.load()
        XCTAssertNil(s.loadError)
    }

    func testALostSignInSignsOutInsteadOfAnAlert() async {
        let (s, server) = store()
        var signedOut = 0
        s.onAuthLost = { signedOut += 1 }
        await s.load()
        s.mark(s.rows[0])
        await server.setSignedOut(true)
        await s.flush()
        XCTAssertNil(s.actionError, "no 'Couldn't mark as read' over the sign-in screen")
        XCTAssertGreaterThan(signedOut, 0)
    }

    func testOpeningATopicMarksItRead() async {
        let (s, server) = store()
        await server.opened(300)
        await s.load()
        XCTAssertFalse(s.rows.contains { $0.mid == 300 })
    }
}

/// Hands each request's form to `server` (a fresh fixture per test).
final class FixtureProtocol: URLProtocol {
    nonisolated(unsafe) static var server = NewForYouFixtureServer(mode: "populated", latency: .zero)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let form = Self.form(from: request)
        let server = Self.server
        let url = request.url!
        Task {
            let body: Data
            do { body = try await server.data(form["action"] ?? "", form) }
            catch {
                // The fixture's own message, so a lost sign-in reads as one.
                let message = (error as? DcampAPI.APIError)?.message ?? "fixture failure"
                body = (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": message])) ?? Data()
            }
            let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}

    private static func form(from request: URLRequest) -> [String: String] {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n <= 0 { break }
                body.append(buf, count: n)
            }
        }
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            out[kv[0]] = kv.count > 1 ? kv[1] : ""
        }
        return out
    }
}
