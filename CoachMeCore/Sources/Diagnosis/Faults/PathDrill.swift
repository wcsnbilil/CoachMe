import Foundation

/// The one practice drill for a downswing hand-path verdict, in both languages. The beta report, the full
/// report and the AI coach all read it from here, so none of them writes its own drill.
/// Directions say "toward / away from your body", never left or right, so left-handers read the same text.
public struct PathDrill: Sendable, Equatable {
    public let zh: String
    public let en: String

    /// Only a firm over-the-top or too-inside verdict gets a drill; a soft result gets filming advice instead.
    public static func drill(for verdict: SwingPathAnalyzer.Verdict, confidence: SwingPathAnalyzer.Confidence?) -> PathDrill? {
        guard confidence?.isSoft != true else { return nil }
        switch verdict {
        case .overTheTop: return overTheTop
        case .tooInside: return tooInside
        case .withinProRange, .cannotJudge: return nil
        }
    }

    public static let retestZH = "练完后，用同样的机位再拍 5 杆，回来看偏离量有没有往职业范围靠近。"
    public static let retestEN = "Afterwards, film 5 more swings from the same position and check whether the offset moves toward the pro range."

    public static let overTheTop = PathDrill(
        zh: "障碍物练习：在球的远离身体一侧、稍后方，放一个杆头套或叠好的毛巾，离球约一拳宽。下杆时让杆头从它的内侧过来，不要碰到它。先慢速半挥 10 次，再全挥 10 次。碰到了就再放慢。"
            + retestZH,
        en: "Obstacle drill: place a headcover or folded towel about a fist's width beyond the ball, slightly behind it, on the side away from you. On the way down, bring the clubhead in from inside it without touching it. 10 slow half swings, then 10 full swings. If you hit it, slow down. "
            + retestEN)

    public static let tooInside = PathDrill(
        zh: "球座门练习：在球前方约 20 厘米处插两个球座，两者之间留出比杆头稍宽的空隙，连线和目标线垂直。挥杆时让杆头沿目标线穿过这道门，往目标方向送出去，不要往身体外侧甩。先慢速半挥 10 次，再全挥 10 次。"
            + retestZH,
        en: "Tee gate drill: push two tees into the ground about 20 cm in front of the ball, slightly wider apart than the clubhead, forming a gate square to the target line. Swing the clubhead through the gate toward the target rather than out away from you. 10 slow half swings, then 10 full swings. "
            + retestEN)
}
