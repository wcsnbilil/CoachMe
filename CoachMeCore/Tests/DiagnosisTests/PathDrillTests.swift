import XCTest
@testable import Diagnosis

final class PathDrillTests: XCTestCase {
    func testOnlyAFirmFaultGetsADrill() {
        XCTAssertEqual(PathDrill.drill(for: .overTheTop, confidence: .normal), .overTheTop)
        XCTAssertEqual(PathDrill.drill(for: .tooInside, confidence: nil), .tooInside)
        XCTAssertNil(PathDrill.drill(for: .withinProRange, confidence: .normal))
        XCTAssertNil(PathDrill.drill(for: .cannotJudge, confidence: nil))
        for soft in SwingPathAnalyzer.Confidence.allCases where soft.isSoft {
            XCTAssertNil(PathDrill.drill(for: .overTheTop, confidence: soft))
            XCTAssertNil(PathDrill.drill(for: .tooInside, confidence: soft))
        }
    }

    func testDrillTextNamesNoSideAndNoClubPath() {
        for drill in [PathDrill.overTheTop, .tooInside] {
            for banned in ["左", "右", "杆头路径", "杆身外下", "范围内", "没问题"] {
                XCTAssertFalse(drill.zh.contains(banned), "\(banned) in \(drill.zh)")
            }
            for banned in ["left", "right", "club path"] {
                XCTAssertFalse(drill.en.lowercased().contains(banned), "\(banned) in \(drill.en)")
            }
            XCTAssertTrue(drill.zh.hasSuffix(PathDrill.retestZH))
            XCTAssertTrue(drill.en.hasSuffix(PathDrill.retestEN))
        }
        XCTAssertNotEqual(PathDrill.overTheTop, PathDrill.tooInside)
    }
}
