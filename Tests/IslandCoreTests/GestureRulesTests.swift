import Testing
@testable import IslandCore

@Suite("Yatay kaydırma jesti")
struct GestureRulesTests {
    @Test func swipeChangesTrackWithoutTimerWing() {
        for activity: CompactActivity? in [nil, .media, .shelf, .transfer] {
            #expect(HorizontalSwipeAction.resolve(restingActivity: activity, fingerMovedLeft: true, reversesTrackDirection: false) == .nextTrack)
            #expect(HorizontalSwipeAction.resolve(restingActivity: activity, fingerMovedLeft: false, reversesTrackDirection: false) == .previousTrack)
            #expect(HorizontalSwipeAction.resolve(restingActivity: activity, fingerMovedLeft: true, reversesTrackDirection: true) == .previousTrack)
        }
    }

    @Test func swipeEitherWayDismissesTimerWing() {
        for left in [true, false] {
            for reversed in [true, false] {
                #expect(HorizontalSwipeAction.resolve(restingActivity: .timer, fingerMovedLeft: left, reversesTrackDirection: reversed) == .dismissTimer)
            }
        }
    }

    @Test func hiddenTimerLeavesTheWingToTheNextActivity() {
        var machine = IslandMachine(configuration: .init(expandsOnHover: false))
        machine.send(.shelfCountChanged(2))
        machine.send(.timerRunningChanged(isRunning: true))
        #expect(machine.presentation == .compact(.timer))
        // Koordinatör gizlemede zamanlayıcıyı kanat için "çalışmıyor" bildirir.
        machine.send(.timerRunningChanged(isRunning: false))
        #expect(machine.presentation == .compact(.shelf))
    }
}
