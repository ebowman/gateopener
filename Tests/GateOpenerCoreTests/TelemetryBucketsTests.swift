import Testing
@testable import GateOpenerCore

struct TelemetryBucketsTests {
    @Test(arguments: [
        (0.0, "<0.5s"), (0.499, "<0.5s"),
        (0.5, "0.5-1s"), (0.999, "0.5-1s"),
        (1.0, "1-2s"), (1.999, "1-2s"),
        (2.0, "2-4s"), (3.999, "2-4s"),
        (4.0, "4-8s"), (7.999, "4-8s"),
        (8.0, "8-15s"), (14.999, "8-15s"),
        (15.0, "15-30s"), (30.0, "15-30s"),
        (30.001, ">30s"), (1e12, ">30s"),
        (-0.001, "unknown"), (-100.0, "unknown"),
        (Double.nan, "unknown"),
        (Double.infinity, ">30s"), (-Double.infinity, "unknown"),
    ])
    func durationBoundaries(seconds: Double, label: String) {
        #expect(durationBucket(seconds: seconds) == label)
    }

    @Test(arguments: [
        (Int.min, "unknown"), (-1, "unknown"),
        (0, "0"), (1, "1"), (2, "2"), (3, "3"),
        (4, "4-5"), (5, "4-5"),
        (6, "6-10"), (10, "6-10"),
        (11, ">10"), (Int.max, ">10"),
    ])
    func countBoundaries(count: Int, label: String) {
        #expect(countBucket(count) == label)
    }
}
