import SwiftUI
import Diagnosis
import Beta

/// The beta report says one thing: the downswing path verdict, with the frame
/// it is based on, how sure we are, and a practice tip slot. When the result sits on a limit
/// (evidence.confidence is soft) it says so, and gives filming advice instead of a practice tip.
@MainActor
struct BetaReportView: View {
    @Environment(\.betaStrings) private var s
    let record: BetaRecord
    let evidence: PathEvidence
    let frameImage: UIImage?
    var onAgain: () -> Void
    var onReplay: (() -> Void)? = nil
    var recent: [RecentSwings.Row] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if lowConfidence, let note = s.confidenceNote(evidence.confidence, nearOutside: evidence.nearOutside) {
                    lowConfidenceCard(note)
                }
                verdictHeader
                evidenceCard
                Label(s.uncertainty, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(CoachStyle.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !evidence.isSoft { practiceCard }
                if !recent.isEmpty { recentCard }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(CoachStyle.background)
        .navigationTitle(s.reportTitle)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let onReplay {
                    Button(action: onReplay) { Label(s.replay3D, systemImage: "figure.golf") }
                        .buttonStyle(CoachSecondaryButton())
                }
                Button(action: onAgain) { Label(s.analyseAnother, systemImage: "arrow.counterclockwise") }
                    .buttonStyle(CoachSecondaryButton())
            }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(CoachStyle.background)
        }
    }

    private var nearBoundary: Bool { evidence.confidence == .nearBoundary }
    private var lowConfidence: Bool { evidence.confidence == .lowTracking || evidence.confidence == .lowCamera }

    private var verdictHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.dateText(record.createdAt)).font(.caption).foregroundStyle(CoachStyle.textSecondary)
            Text(s.headline(evidence.verdict, confidence: evidence.confidence, nearOutside: evidence.nearOutside))
                .font(.system(size: nearBoundary ? 34 : 44, weight: .bold))
                .foregroundStyle(nearBoundary ? CoachStyle.pending : evidence.verdict.betaColor)
            Text(nearBoundary ? s.nearBoundaryNote(outside: evidence.nearOutside)
                              : s.verdictSummary(evidence.verdict, leftHanded: evidence.side == -1))
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(nearBoundary ? CoachStyle.pendingFill : evidence.verdict.betaFill, in: RoundedRectangle(cornerRadius: 20))
    }

    /// Tracking or camera close to its limit: the result below is a rough guide; how to film it better.
    private func lowConfidenceCard(_ note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(s.lowConfidenceTitle, systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(CoachStyle.pending)
            Text(note).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CoachStyle.pendingFill, in: RoundedRectangle(cornerRadius: 16))
    }

    private var evidenceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(s.evidenceTitle).font(.subheadline.weight(.semibold))
            PathEvidenceCanvas(evidence: evidence, frameImage: frameImage)
                .frame(maxWidth: .infinity)
                .frame(height: 360)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                legend(color: PathEvidenceCanvas.handsColor(evidence.verdict), text: s.legendHands, dashed: false)
                legend(color: PathEvidenceCanvas.bandColor, text: s.legendRange, dashed: false, band: true)
                legend(color: .white, text: s.legendReference, dashed: true)
            }
            Text(s.evidenceNote).font(.caption).foregroundStyle(CoachStyle.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .coachCard()
    }

    private func legend(color: Color, text: String, dashed: Bool, band: Bool = false) -> some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 3).fill(CoachStyle.stage).frame(width: 26, height: 14)
                if band {
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 22, height: 10)
                } else {
                    Path { p in p.move(to: CGPoint(x: 2, y: 7)); p.addLine(to: CGPoint(x: 24, y: 7)) }
                        .stroke(color, style: StrokeStyle(lineWidth: 2.5, dash: dashed ? [4, 3] : []))
                        .frame(width: 26, height: 14)
                }
            }
            Text(text).font(.caption)
        }
    }

    private var practiceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(s.practiceTitle).font(.subheadline.weight(.semibold))
                Spacer()
                if !PracticeTips.isCoachApproved {
                Text(s.pendingCoach)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(CoachStyle.pending)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(CoachStyle.pendingFill, in: Capsule())
                }
            }
            Text(s.practicePlaceholder(evidence.verdict))
                .font(.callout).foregroundStyle(CoachStyle.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .coachCard()
    }

    private var recentCard: some View {
        let range = (inside: evidence.calibration.inside, outside: evidence.calibration.outside)
        let values = recent.map(\.offset) + [range.inside, range.outside]
        let lo = (values.min() ?? -1) - 0.1, hi = (values.max() ?? 1) + 0.1
        return VStack(alignment: .leading, spacing: 10) {
            Text(s.recentTitle).font(.subheadline.weight(.semibold))
            VStack(spacing: 8) {
                ForEach(recent) { row in
                    HStack(spacing: 10) {
                        Text(row.isCurrent ? s.thisSwing : s.dateText(row.date))
                            .font(.caption.weight(row.isCurrent ? .semibold : .regular))
                            .foregroundStyle(row.isCurrent ? CoachStyle.text : CoachStyle.textSecondary)
                            .lineLimit(1)
                            .frame(width: 104, alignment: .leading)
                        RecentOffsetTrack(offset: row.offset, inside: range.inside, outside: range.outside, lo: lo, hi: hi,
                                          highlighted: row.isCurrent)
                            .frame(height: 14)
                        Text(String(format: "%+.3f", row.offset))
                            .font(.caption.monospacedDigit().weight(row.isCurrent ? .semibold : .regular))
                            .frame(width: 52, alignment: .trailing)
                    }
                }
            }
            Text(s.recentNote(inside: range.inside, outside: range.outside))
                .font(.caption).foregroundStyle(CoachStyle.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .coachCard()
    }
}

/// One swing's offset as a dot on a track, with the pro range drawn as a green band.
struct RecentOffsetTrack: View {
    let offset: Double
    let inside: Double
    let outside: Double
    let lo: Double
    let hi: Double
    let highlighted: Bool

    var body: some View {
        GeometryReader { geo in
            let x = { (v: Double) in CGFloat((v - lo) / max(hi - lo, 1e-9)) * geo.size.width }
            let mid = geo.size.height / 2
            ZStack(alignment: .topLeading) {
                Capsule().fill(CoachStyle.fill).frame(height: 4).offset(y: mid - 2)
                Rectangle().fill(PathEvidenceCanvas.bandColor)
                    .frame(width: max(x(outside) - x(inside), 1), height: geo.size.height)
                    .offset(x: x(inside))
                Circle().fill(highlighted ? CoachStyle.text : CoachStyle.textSecondary)
                    .frame(width: highlighted ? 10 : 8, height: highlighted ? 10 : 8)
                    .position(x: x(offset), y: mid)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The video frame with the hand path, the address line and the pro band on top.
struct PathEvidenceCanvas: View {
    let evidence: PathEvidence
    let frameImage: UIImage?

    static let bandColor = Color(red: 0.45, green: 0.85, blue: 0.5).opacity(0.38)
    static func handsColor(_ v: SwingPathAnalyzer.Verdict) -> Color {
        v == .withinProRange ? Color(red: 0.62, green: 0.95, blue: 0.55) : Color(red: 1.0, green: 0.55, blue: 0.3)
    }

    var body: some View {
        GeometryReader { geo in
            let iw = max(evidence.imageWidth, 1), ih = max(evidence.imageHeight, 1)
            let scale = min(geo.size.width / iw, geo.size.height / ih)
            let ox = (geo.size.width - iw * scale) / 2, oy = (geo.size.height - ih * scale) / 2
            let map = { (p: PathEvidence.Point) in CGPoint(x: ox + p.x * scale, y: oy + p.y * scale) }
            ZStack {
                CoachStyle.stage
                if let frameImage {
                    Image(uiImage: frameImage).resizable()
                        .frame(width: iw * scale, height: ih * scale)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        .opacity(0.85)
                }
                if let band = evidence.rangeBand() {
                    Path { p in
                        let pts = band.inside.map(map) + band.outside.reversed().map(map)
                        guard let first = pts.first else { return }
                        p.move(to: first)
                        pts.dropFirst().forEach { p.addLine(to: $0) }
                        p.closeSubpath()
                    }
                    .fill(Self.bandColor)
                }
                if evidence.referenceLine.count == 2 {
                    Path { p in
                        p.move(to: map(evidence.referenceLine[0]))
                        p.addLine(to: map(evidence.referenceLine[1]))
                    }
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
                if evidence.downswing.count > 1 {
                    Path { p in
                        p.move(to: map(evidence.downswing[0]))
                        evidence.downswing.dropFirst().forEach { p.addLine(to: map($0)) }
                    }
                    .stroke(Self.handsColor(evidence.verdict), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                    if let last = evidence.downswing.last {
                        Circle().fill(Self.handsColor(evidence.verdict)).frame(width: 9, height: 9).position(map(last))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
