import Foundation

/// Ada üzerindeki yatay iki parmak kaydırmasının anlamı.
public enum HorizontalSwipeAction: Sendable, Equatable {
    case nextTrack, previousTrack
    /// Kanatta Pomodoro süresi görünürken kaydırma kanadı gizler; zamanlayıcı çalışmaya devam eder.
    case dismissTimer

    public static func resolve(restingActivity: CompactActivity?, fingerMovedLeft: Bool, reversesTrackDirection: Bool) -> Self {
        if restingActivity == .timer { return .dismissTimer }
        return fingerMovedLeft != reversesTrackDirection ? .nextTrack : .previousTrack
    }
}
