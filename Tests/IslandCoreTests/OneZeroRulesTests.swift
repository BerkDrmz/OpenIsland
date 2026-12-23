import CoreGraphics
import Foundation
import Testing
@testable import IslandCore

@Suite("Güvenli saklama")
struct SafeStorageTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OpenIslandTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func unreadableFileIsNotTreatedAsMissing() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("QuickNotes.md")
        guard case .missing = SafeStorage.loadText(at: url) else { Issue.record("yok olmalıydı"); return }
        try Data([0xC3, 0x28, 0xFF]).write(to: url)
        #expect(SafeStorage.loadText(at: url).isUnreadable)
        #expect(SafeStorage.setAside(url))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(kept == ["QuickNotes-okunamayan.md"])
        try Data([0xFF]).write(to: url)
        #expect(SafeStorage.setAside(url))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).count == 2, "Önceki kurtarma dosyası ezilmez")
    }

    @Test func utf16WithByteOrderMarkIsReadable() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.md")
        try "Şöyle böyle".data(using: .utf16)!.write(to: url)
        #expect(SafeStorage.loadText(at: url).value == "Şöyle böyle")
    }

    @Test func privateWriteReplacesAndRestrictsAccess() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("clipboard.json")
        try Data("eski".utf8).write(to: url)
        #expect(SafeStorage.writePrivate(Data("yeni".utf8), to: url))
        #expect(try String(contentsOf: url, encoding: .utf8) == "yeni")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["clipboard.json"])
        #expect(!SafeStorage.writePrivate(Data(), to: dir.appendingPathComponent("yok/a.json")))
    }

    @Test func coalescedWriterKeepsOnlyTheLatest() {
        let writer = CoalescedWriter(label: "test")
        let box = Box()
        for value in 1...200 { writer.submit { box.append(value) } }
        writer.flush()
        #expect(box.values.last == 200)
        #expect(box.values == box.values.sorted())
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Int] = []
        func append(_ value: Int) { lock.lock(); storage.append(value); lock.unlock() }
        var values: [Int] { lock.lock(); defer { lock.unlock() }; return storage }
    }
}

@Suite("Pano kuralları")
struct ClipboardRulesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func entry(_ age: TimeInterval, pinned: Bool = false, bytes: Int = 0) -> ClipboardRules.Entry {
        .init(id: UUID(), date: now.addingTimeInterval(-age), isPinned: pinned, imageBytes: bytes)
    }

    @Test func pinnedComesFirstThenNewest() {
        let old = entry(100, pinned: true), new = entry(1), middle = entry(10)
        #expect(ClipboardRules.ordered([middle, old, new]) == [old.id, new.id, middle.id])
    }

    @Test func pinnedSurvivesCountAgeAndSize() {
        let pinned = entry(90 * 86_400, pinned: true, bytes: 1_000)
        let entries = [pinned] + (1...5).map { entry(TimeInterval($0) * 86_400, bytes: 10) }
        let removed = ClipboardRules.evicted(entries, limit: 3, retention: .week, now: now, imageBudget: 25)
        #expect(!removed.contains(pinned.id))
        #expect(ClipboardRules.evicted(entries, limit: 3, retention: .unlimited, now: now).count == 2)
        #expect(ClipboardRules.evicted(entries, limit: 99, retention: .day, now: now).isSuperset(of: Set(entries.dropFirst(2).map(\.id))))
    }

    @Test func nextExpiryIgnoresPinned() {
        let loose = entry(100)
        #expect(ClipboardRules.nextExpiry([entry(900, pinned: true), loose], retention: .day) == loose.date.addingTimeInterval(86_400))
        #expect(ClipboardRules.nextExpiry([loose], retention: .unlimited) == nil)
    }

    @Test func searchIgnoresCaseAccentsAndDottedI() {
        #expect(ClipboardRules.matches(query: "istanbul", in: "Güneşli İSTANBUL"))
        #expect(ClipboardRules.matches(query: "sıgorta GUNES", in: "güneş sigorta"))
        #expect(ClipboardRules.matches(query: "  ", in: "x"))
        #expect(!ClipboardRules.matches(query: "kahve çay", in: "kahve"))
    }

    @Test func browserImageWinsOverItsAddressButTextWinsOverPreview() {
        #expect(ClipboardRules.prefersImage(over: nil))
        #expect(ClipboardRules.prefersImage(over: "https://a.b/c.png"))
        #expect(!ClipboardRules.prefersImage(over: "A1\tB1\nA2\tB2"))
    }

    @Test func textKindsAndAges() {
        #expect(ClipboardRules.kind(of: " https://apple.com ") == .link)
        #expect(ClipboardRules.kind(of: "let island = IslandCanvasView()") == .code)
        #expect(ClipboardRules.kind(of: "Toplantı notları: yeni sürüm planı (taslak)") == .plain)
        #expect(ClipboardRules.kind(of: "") == .plain)
        #expect([5, 240, 3700, 180_000].map { ClipboardRules.age(of: now.addingTimeInterval(-$0), now: now) } == ["şimdi", "4 dk", "1 sa", "2 gün"])
    }
}

@Suite("Odak geçmişi")
struct FocusHistoryRulesTests {
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Istanbul")!; return c }
    private func date(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }

    @Test func midnightSplitsTheSession() {
        let days = FocusHistoryRules.adding(from: date(23, 23, 40), to: date(24, 0, 25), completed: true, to: [:], calendar: calendar)
        #expect(days["2026-12-23"] == .init(seconds: 20 * 60, sessions: 0))
        #expect(days["2026-12-24"] == .init(seconds: 25 * 60, sessions: 1))
    }

    @Test func weekStartsOnMonday() {
        var days = FocusHistoryRules.adding(from: date(21, 9), to: date(21, 10), completed: true, to: [:], calendar: calendar)
        days = FocusHistoryRules.adding(from: date(20, 9), to: date(20, 11), completed: true, to: days, calendar: calendar)
        let week = FocusHistoryRules.week(days, now: date(24, 12), calendar: calendar)
        #expect(week.map(\.seconds) == [3600, 0, 0, 0, 0, 0, 0], "20 Aralık pazar önceki haftadır")
        #expect(FocusHistoryRules.weekdayIndex(of: date(24, 12), calendar: calendar) == 3)
    }

    @Test func durationText() {
        #expect([0, 59, 45 * 60, 7200, 4800].map(FocusHistoryRules.text) == ["0 dk", "0 dk", "45 dk", "2 sa", "1 sa 20 dk"])
    }
}

@Suite("Toplantı hatırlatmaları")
struct MeetingRulesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func meeting(_ id: String, _ minutes: Double) -> MeetingRules.Meeting {
        let start = now.addingTimeInterval(minutes * 60)
        return .init(key: MeetingRules.key(identifier: id, start: start), start: start)
    }

    @Test func everyOccurrenceOfARecurringEventIsReminded() {
        let first = meeting("tekrar", 4), second = meeting("tekrar", 64)
        #expect(first.key != second.key)
        #expect(MeetingRules.due([first, second], now: now, lead: 300, reminded: [], snoozed: [:]) == [first])
        let later = now.addingTimeInterval(60 * 60)
        #expect(MeetingRules.due([first, second], now: later, lead: 300, reminded: [first.key], snoozed: [:]) == [second])
    }

    @Test func sixthMeetingOfTheDayStillWakes() {
        let meetings = (1...6).map { meeting("m\($0)", Double($0) * 60) }
        let done = Set(meetings.prefix(5).map(\.key))
        let at = meetings[4].start.addingTimeInterval(1)
        #expect(MeetingRules.nextWake(meetings, now: at, lead: 60, reminded: done, snoozed: [:]) == meetings[5].start.addingTimeInterval(-600))
    }

    @Test func snoozeRemindsOnceMoreBeforeStart() {
        let m = meeting("a", 5)
        let date = MeetingRules.snoozeDate(start: m.start, now: now)!
        #expect(date == m.start.addingTimeInterval(-60))
        #expect(MeetingRules.due([m], now: now, lead: 300, reminded: [m.key], snoozed: [m.key: date]).isEmpty)
        #expect(MeetingRules.due([m], now: date, lead: 300, reminded: [m.key], snoozed: [m.key: date]) == [m])
        #expect(MeetingRules.snoozeDate(start: now.addingTimeInterval(30), now: now) == nil)
    }

    @Test func joinOnlyOpensRealMeetingHosts() {
        for good in ["https://zoom.us/j/1", "https://us02web.zoom.us/j/1", "https://meet.google.com/abc", "https://firma.webex.com/m"] {
            #expect(MeetingRules.isMeetingLink(URL(string: good)!))
        }
        for bad in ["https://zoom.us.ornek.com/j/1", "https://sahtezoom.us/j", "http://zoom.us/j/1", "file:///zoom.us", "https://ornek.com/?u=zoom.us"] {
            #expect(!MeetingRules.isMeetingLink(URL(string: bad)!), "\(bad)")
        }
    }

    @Test func approachWindowAndStartBoundary() {
        let m = meeting("a", 10)
        #expect(MeetingRules.approaching([m, meeting("b", 30)], now: now) == m)
        #expect(MeetingRules.approaching([m], now: m.start) == nil)
        #expect(MeetingRules.due([m], now: m.start, lead: 300, reminded: [], snoozed: [:]).isEmpty)
        #expect(MeetingRules.nextWake([m], now: m.start, lead: 300, reminded: [], snoozed: [:]) == nil)
    }
}

@Suite("Güncelleme denetimi")
struct UpdateRulesTests {
    @Test func versionsCompareByNumberNotText() {
        #expect(UpdateRules.isNewer("v1.10.0", than: "1.9.3"))
        #expect(UpdateRules.isNewer("2", than: "1.9.9"))
        #expect(!UpdateRules.isNewer("1.0", than: "1.0.0"))
        #expect(!UpdateRules.isNewer("0.9", than: "1.0"))
        #expect(!UpdateRules.isNewer("1.1-beta", than: "1.0"))
        #expect(!UpdateRules.isNewer("", than: "1.0"))
    }

    @Test func onlyThisProjectsReleasePageIsAccepted() {
        func parse(_ tag: String, _ page: String, _ more: String = "") -> UpdateRules.Release? {
            UpdateRules.release(from: Data("{\"tag_name\":\"\(tag)\",\"html_url\":\"\(page)\"\(more)}".utf8))
        }
        let page = "https://github.com/BerkDrmz/OpenIsland/releases/tag/v1.2"
        #expect(parse("v1.2", page)?.version == "1.2")
        #expect(parse("v1.2", page, ",\"prerelease\":true") == nil)
        #expect(parse("v1.2", page, ",\"draft\":true") == nil)
        #expect(parse("v1.2", "https://github.com.ornek.com/BerkDrmz/OpenIsland/releases/tag/v1.2") == nil)
        #expect(parse("v1.2", "https://github.com/baskasi/OpenIsland/releases/tag/v1.2") == nil)
        #expect(parse("v1.2", "http://github.com/BerkDrmz/OpenIsland/releases/tag/v1.2") == nil)
        #expect(UpdateRules.release(from: Data("{}".utf8)) == nil)
    }

    @Test func checksAtMostOncePerDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdateRules.isDue(last: nil, now: now))
        #expect(!UpdateRules.isDue(last: now.addingTimeInterval(-3600), now: now))
        #expect(UpdateRules.isDue(last: now.addingTimeInterval(-86_400), now: now))
        #expect(UpdateRules.isDue(last: now.addingTimeInterval(500), now: now), "Saat geri alındıysa kilitlenmez")
    }
}

@Suite("Kısayollar")
struct KeyShortcutTests {
    @Test func bareKeysAreRejected() {
        #expect(KeyShortcut.defaultToggle.isAllowed)
        #expect(!KeyShortcut(keyCode: 34, modifiers: []).isAllowed)
        #expect(!KeyShortcut(keyCode: 34, modifiers: .shift).isAllowed)
        #expect(KeyShortcut(keyCode: 96, modifiers: []).isAllowed, "F5 tek başına olur")
        #expect(KeyShortcut.defaultToggle.modifiers.symbols == "⌃⌥⌘")
    }

    @Test func actionKeysRoundTrip() {
        #expect(ShortcutAction.all.count == ExpandedTab.allCases.count + 1)
        for action in ShortcutAction.all { #expect(ShortcutAction(key: action.key) == action) }
        #expect(ShortcutAction(key: "tab.yok") == nil)
    }
}

@Suite("Alt sekme şeridi, çentik ışığı, düğmeli bildirim")
struct OneZeroLayoutTests {
    private func metrics(light: Bool = true, size: ExpandedSurfaceSize = .compact, style: IslandStyle = .notch) -> NotchMetrics {
        var m = NotchMetrics(notchSize: CGSize(width: 185, height: 33.5), style: style, expandedSurfaceSize: size)
        m.tabStripHeight = IslandLayoutEngine.TabStrip.totalHeight
        m.usesNotchLight = light
        m.showsNoticeActions = true
        m.content = .maximum
        return m
    }

    @Test func tabsNeverMoveSidewaysAndFitEveryBody() {
        for size in [ExpandedSurfaceSize.compact, .standard] {
            let m = metrics(size: size)
            let canvas = IslandLayoutEngine.canvasSize(for: m).width
            var reference: [CGFloat]?
            for tab in ExpandedTab.allCases {
                let body = IslandLayoutEngine.layout(for: .expanded(tab), metrics: m).size
                let frames = IslandLayoutEngine.tabStripFrames(for: IslandLayoutEngine.TabStrip.order, bodyWidth: body.width, metrics: m)
                #expect(frames.count == 9)
                #expect(frames[0].minX >= 0 && frames[8].maxX <= body.width)
                #expect(frames[0].width >= 34, "Hedef eskisinin (14 pt) iki katından geniş")
                let screen = frames.map { ($0.minX + (canvas - body.width) / 2 * 1) }
                if let reference { for (a, b) in zip(reference, screen) { #expect(abs(a - b) <= 0.5, "\(tab)") } } else { reference = screen }
            }
        }
    }

    @Test func stripAddsExactlyItsHeight() {
        var plain = metrics(); plain.tabStripHeight = 0
        for tab in ExpandedTab.allCases where tab != .clipboard {
            let a = IslandLayoutEngine.layout(for: .expanded(tab), metrics: plain).size
            let b = IslandLayoutEngine.layout(for: .expanded(tab), metrics: metrics()).size
            #expect(a.width == b.width)
            #expect(abs(b.height - a.height - IslandLayoutEngine.TabStrip.totalHeight) < 0.01, "\(tab)")
        }
    }

    @Test func lightHugsTheNotchAndPillKeepsWings() {
        let m = metrics()
        let light = IslandLayoutEngine.layout(for: .compact(.timer), metrics: m).size
        #expect(light.width <= 185 + 14 && light.height <= 33.5 + 4)
        #expect(IslandLayoutEngine.waveformSlot(for: .compact(.media), metrics: m) == nil)
        #expect(IslandLayoutEngine.layout(for: .compact(.shelf), metrics: m).size.width > 220, "Rafta ilerleme yok; kanat kalır")
        #expect(!IslandLayoutEngine.usesLight(.timer, metrics: metrics(style: .pill)))
        #expect(IslandLayoutEngine.layout(for: .compact(.timer), metrics: metrics(light: false)).size.width > 220)
    }

    @Test func canvasHoldsEveryPresentationAndIgnoresTheLight() {
        let m = metrics()
        let canvas = IslandLayoutEngine.canvasSize(for: m)
        #expect(canvas == IslandLayoutEngine.canvasSize(for: metrics(light: false)))
        let notices: [IslandNotice] = [.meeting(title: "a", minutes: 5), .timerFinished(title: "b"), .transferFinished(name: "c", url: URL(fileURLWithPath: "/c"))]
        for presentation in ExpandedTab.allCases.map(IslandPresentation.expanded) + notices.map(IslandPresentation.notice) {
            let size = IslandLayoutEngine.layout(for: presentation, metrics: m).size
            #expect(size.width <= canvas.width && size.height <= canvas.height)
        }
        let action = IslandLayoutEngine.layout(for: .notice(notices[0]), metrics: m).size
        #expect(action.height >= 33.5 + IslandLayoutEngine.noticeButtonHeight + 30)
    }
}

@Suite("Işık önceliği ve düğmeli bildirim durumu")
struct OneZeroMachineTests {
    private func machine(light: Bool = true, hover: Bool = true) -> IslandMachine {
        IslandMachine(configuration: .init(expandsOnHover: hover, usesNotchLight: light, supportsNoticeActions: true))
    }

    @Test func lightOrderIsTransferMeetingTimerMedia() {
        var m = machine()
        m.send(.mediaPlaybackChanged(isPlaying: true))
        #expect(m.phase == .compact(.media))
        m.send(.timerRunningChanged(isRunning: true))
        #expect(m.phase == .compact(.timer))
        m.send(.meetingSoonChanged(isActive: true))
        #expect(m.phase == .compact(.meeting))
        m.send(.transferActiveChanged(isActive: true))
        #expect(m.phase == .compact(.transfer))
        m.send(.transferActiveChanged(isActive: false)); m.send(.meetingSoonChanged(isActive: false))
        #expect(m.phase == .compact(.timer))
    }

    @Test func wingsKeepTheOldOrder() {
        var m = machine(light: false)
        m.send(.meetingSoonChanged(isActive: true))
        #expect(m.phase == .idle, "Kanatlarda toplantı açılmaz")
        m.send(.timerRunningChanged(isRunning: true)); m.send(.mediaPlaybackChanged(isPlaying: true))
        #expect(m.phase == .compact(.media))
    }

    @Test func pointerOnActionNoticeDoesNotOpenTheIsland() {
        var m = machine()
        m.send(.noticeRequested(.timerFinished(title: "Odak tamamlandı")))
        #expect(m.presentsNoticeActions)
        #expect(m.send(.pointerEntered).isEmpty)
        #expect(m.presentation == .notice(.timerFinished(title: "Odak tamamlandı")))
        m.send(.noticeHandled)
        #expect(m.notice == nil && !m.presentsNoticeActions)
        #expect(m.presentation == .idle)
        m.send(.pointerExited)
        #expect(!m.send(.pointerEntered).isEmpty, "Bildirimden sonra hover yine açar")
    }

    @Test func actionNoticeCancelsAPendingHoverOpen() {
        var m = machine()
        guard case let .schedule(.hoverExpand, token, _)? = m.send(.pointerEntered).first else { Issue.record("sayım yok"); return }
        m.send(.noticeRequested(.meeting(title: "Toplantı", minutes: 5)))
        #expect(m.send(.timerFired(.hoverExpand, token: token)).isEmpty)
        #expect(!m.isExpanded)
        m.send(.tapped)
        #expect(m.isExpanded, "Tıklama yine açar")
    }

    @Test func expiredActionNoticeWaitsForThePointer() {
        var m = machine()
        guard case let .schedule(.noticeDismiss, token, duration)? = m.send(.noticeRequested(.timerFinished(title: "a"))).last else { Issue.record("süre yok"); return }
        #expect(duration == IslandNotice.timerFinished(title: "a").duration)
        m.send(.pointerEntered)
        m.send(.timerFired(.noticeDismiss, token: token))
        #expect(m.notice != nil)
        guard case let .schedule(.noticeDismiss, later, _)? = m.send(.pointerExited).last else { Issue.record("ek süre yok"); return }
        m.send(.timerFired(.noticeDismiss, token: later))
        #expect(m.notice == nil)
    }

    @Test func noticesPointToTheirOwnTab() {
        #expect(IslandNotice.timerFinished(title: "").relatedTab == .focus)
        #expect(IslandNotice.meeting(title: "", minutes: 1).relatedTab == .nook)
        #expect(IslandNotice.transferFinished(name: "").relatedTab == .shelf)
        #expect(!IslandNotice.transferFinished(name: "").hasActions, "Dosya bulunamadıysa düğme yok")
    }
}
