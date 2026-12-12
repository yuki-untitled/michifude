import Foundation

// 仕様: docs/spec/raw-logger.md#11-記録モードとプリセット (自動判定)
/// 活動判定の結果から実効モードを決める。切替先の判定が一定時間続いたときだけ切り替える。
struct ModeSelector {
    private(set) var current: EffectiveMode
    private let switchAfter: Double
    private let minConfidence: ActivityConfidence
    private var candidate: EffectiveMode?
    private var candidateSince: Double = 0
    private var lastActivity: ActivitySample?

    init(initial: EffectiveMode, switchAfter: Double, minConfidence: ActivityConfidence) {
        self.current = initial
        self.switchAfter = switchAfter
        self.minConfidence = minConfidence
    }

    static func mode(for a: ActivitySample, minConfidence: ActivityConfidence) -> EffectiveMode? {
        guard a.confidence >= minConfidence else { return nil }
        switch a.kind {
        case .walking, .running: return .walking
        case .cycling: return .cycling
        case .automotive: return .vehicle
        case .stationary, .unknown: return nil   // 直前のモードを維持する
        }
    }

    mutating func update(activity: ActivitySample, now: Double) {
        lastActivity = activity
        refreshCandidate(now: now)
    }

    /// 切替が成立したときだけ新しいモードを返す
    mutating func evaluate(now: Double) -> EffectiveMode? {
        refreshCandidate(now: now)
        guard let c = candidate, now - candidateSince >= switchAfter else { return nil }
        current = c
        candidate = nil
        return c
    }

    private mutating func refreshCandidate(now: Double) {
        guard let a = lastActivity,
              let m = Self.mode(for: a, minConfidence: minConfidence), m != current else {
            candidate = nil
            return
        }
        if candidate != m {
            candidate = m
            candidateSince = now
        }
    }
}
