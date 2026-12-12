import Testing
@testable import SectrCore

@Suite("Chart coloring")
struct ChartColoringTests {
    private let now: UInt32 = 1_800_000_000
    private func daysAgo(_ d: Double) -> UInt32 { now - UInt32(d * 86_400) }

    @Test func ageBucketBoundaries() {
        #expect(AgeBucket.bucket(modTime: daysAgo(0), now: now) == .week)
        #expect(AgeBucket.bucket(modTime: daysAgo(6.9), now: now) == .week)
        #expect(AgeBucket.bucket(modTime: daysAgo(7), now: now) == .month)
        #expect(AgeBucket.bucket(modTime: daysAgo(29), now: now) == .month)
        #expect(AgeBucket.bucket(modTime: daysAgo(30), now: now) == .halfYear)
        #expect(AgeBucket.bucket(modTime: daysAgo(179), now: now) == .halfYear)
        #expect(AgeBucket.bucket(modTime: daysAgo(180), now: now) == .year)
        #expect(AgeBucket.bucket(modTime: daysAgo(364), now: now) == .year)
        #expect(AgeBucket.bucket(modTime: daysAgo(365), now: now) == .threeYears)
        #expect(AgeBucket.bucket(modTime: daysAgo(1094), now: now) == .threeYears)
        #expect(AgeBucket.bucket(modTime: daysAgo(1095), now: now) == .older)
    }

    @Test func missingDateIsUnknownNotOld() {
        #expect(AgeBucket.bucket(modTime: 0, now: now) == .unknown)
    }

    @Test func futureDateCountsAsRecent() {
        #expect(AgeBucket.bucket(modTime: now + 5_000, now: now) == .week)
    }

    @Test func statusPrecedence() {
        #expect(StatusCategory.category(flags: []) == .normal)
        #expect(StatusCategory.category(flags: [.isDataless]) == .cloudOnly)
        #expect(StatusCategory.category(flags: [.isDatalessDir, .isInaccessible]) == .cloudOnly)
        #expect(StatusCategory.category(flags: [.isInaccessible, .isCompressed]) == .protected)
        #expect(StatusCategory.category(flags: [.isCompressed, .isHardLinkDup]) == .compressed)
        #expect(StatusCategory.category(flags: [.isHardLinkDup]) == .duplicate)
        #expect(StatusCategory.category(flags: [.isDirectory, .isHidden]) == .normal)
    }

    @Test func everyCategoryHasALabelAndSymbol() {
        for c in StatusCategory.allCases { #expect(!c.label.isEmpty && !c.symbolName.isEmpty) }
        for b in AgeBucket.allCases { #expect(!b.label.isEmpty) }
    }
}
