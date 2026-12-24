import Foundation

/// How fast bytes move, going by the last few seconds, and so how long the rest of them will take.
public struct Pace: Sendable {
    private static let window = 5.0
    private var samples: [(time: Double, bytes: Int64)] = []

    public init() {}

    /// `bytes` is the sum so far.
    public mutating func add(_ bytes: Int64, at time: Double) {
        samples.append((time, bytes))
        // One sample from before the window stays, so that a slow disk still has something to compare with.
        while samples.count > 2, time - samples[1].time > Self.window { samples.removeFirst() }
    }

    /// Nil in the first second, when it could only be a guess, and while nothing moves.
    public var perSecond: Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 1, last.bytes > first.bytes else { return nil }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }

    public func seconds(for bytes: Int64) -> Double? {
        perSecond.map { Double(max(0, bytes)) / $0 }
    }
}

/// `약 1분 남음`: as exact as such a guess can be.
public func timeLeftText(_ seconds: Double) -> String {
    switch seconds {
    case ..<5: return "곧 끝남"
    case ..<55: return "약 \(Int((seconds / 5).rounded(.up)) * 5)초 남음"
    case ..<3570: return "약 \(Int((seconds / 60).rounded()))분 남음"
    default:
        let minutes = Int((seconds / 60).rounded())
        return "약 \(minutes / 60)시간" + (minutes % 60 == 0 ? "" : " \(minutes % 60)분") + " 남음"
    }
}
