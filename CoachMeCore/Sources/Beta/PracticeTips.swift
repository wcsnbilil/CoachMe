import Foundation
import Model
import Diagnosis

/// 练习建议文案。外下、内下的练习来自 Diagnosis 的 PathDrill（仓库所有者 2026-12-05 审定，报告页和 AI 教练共用）；
/// 其余两条仍是占位。教练定稿后把 `isCoachApproved` 改成 true，界面上的「待教练确认」标签会跟着消失。
public enum PracticeTips {
    public static let isCoachApproved = false

    public static let zh: [SwingPathAnalyzer.Verdict: String] = [
        .withinProRange: "（占位）目前只看到手的路线，看不到杆身；可以多拍几杆，看结果是否一致。",
        .overTheTop:     PathDrill.overTheTop.zh,
        .tooInside:      PathDrill.tooInside.zh,
        .cannotJudge:    "（占位）先按下面的方法重拍。",
    ]

    public static let en: [SwingPathAnalyzer.Verdict: String] = [
        .withinProRange: "(Placeholder) Only the hands are tracked, not the club; film a few more swings to see if the result holds.",
        .overTheTop:     PathDrill.overTheTop.en,
        .tooInside:      PathDrill.tooInside.en,
        .cannotJudge:    "(Placeholder) Re-film using the steps below first.",
    ]

    public static func text(for verdict: SwingPathAnalyzer.Verdict, language: BetaLanguage) -> String {
        (language == .zh ? zh : en)[verdict] ?? ""
    }
}
