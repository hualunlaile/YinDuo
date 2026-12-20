import Foundation

// 轻量零依赖确定性属性测试引擎（SplitMix64 + 自动收缩 Shrinking + 种子复现）
// 运行：scripts/run-pbt.sh（或传 YD_SEED=0x... 精准复现任意历史失败用例）

struct YDRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(in r: ClosedRange<Int>) -> Int {
        Int.random(in: r, using: &self)
    }
    mutating func bool(_ p: Double = 0.5) -> Bool {
        unit() < p
    }
    mutating func unit() -> Double {
        Double(next() >> 11) / Double(1 << 53)
    }
    mutating func double(in r: ClosedRange<Double>) -> Double {
        r.lowerBound + (r.upperBound - r.lowerBound) * unit()
    }
    mutating func float(in r: ClosedRange<Float>) -> Float {
        Float(double(in: Double(r.lowerBound)...Double(r.upperBound)))
    }
    mutating func pick<T>(_ items: [T]) -> T {
        items[int(in: 0...(items.count - 1))]
    }
}

protocol YDShrinkable {
    func shrink() -> [Self]
}

extension String: YDShrinkable {
    func shrink() -> [String] { [] }
}

extension Array: YDShrinkable {
    /// 经典二分删块收缩：先删一半，再删四分之一，最后逐个删，将 200 步反例快速压至 2-4 步最小反例
    func shrink() -> [[Element]] {
        guard !isEmpty else { return [] }
        var out: [[Element]] = []
        if count > 1 {
            let half = count / 2
            out.append(Array(self[0..<half]))
            out.append(Array(self[half..<count]))
        }
        for i in 0..<Swift.min(count, 16) {
            var copy = self
            copy.remove(at: i)
            out.append(copy)
        }
        return out
    }
}

enum YDPropertyRunner {
    static var totalProperties = 0
    static var totalCases = 0
    static let baseSeed: UInt64 = {
        if let raw = ProcessInfo.processInfo.environment["YD_SEED"] {
            let clean = raw.hasPrefix("0x") || raw.hasPrefix("0X") ? String(raw.dropFirst(2)) : raw
            if let v = UInt64(clean, radix: 16) ?? UInt64(raw) { return v }
        }
        return 0x2026_1220_CAFE_BABE
    }()

    static func check<T: YDShrinkable>(
        _ name: String,
        runs: Int = 300,
        gen: (inout YDRNG) -> T,
        predicate: (T) -> String?
    ) {
        totalProperties += 1
        var rng = YDRNG(seed: baseSeed ^ UInt64(totalProperties) &* 0x9E37_79B9_7F4A_7C15)
        for run in 0..<runs {
            let sample = gen(&rng)
            if let err = predicate(sample) {
                var best = sample
                var bestErr = err
                var shrinkSteps = 0
                while shrinkSteps < 64 {
                    var improved = false
                    for cand in best.shrink() {
                        if let e = predicate(cand) {
                            best = cand; bestErr = e; improved = true; shrinkSteps += 1
                            break
                        }
                    }
                    if !improved { break }
                }
                fputs("""
                ✗ PROPERTY FAILED: \(name)
                  run=\(run)/\(runs) shrinkSteps=\(shrinkSteps)
                  REPRODUCE WITH: YD_SEED=0x\(String(baseSeed, radix: 16))
                  reason: \(bestErr)
                  minimalCounterexample: \(best)
                \n
                """, stderr)
                exit(1)
            }
            totalCases += 1
        }
        print("  ✓ \(name) (\(runs) runs)")
    }

    static func checkExhaustive<T>(
        _ name: String,
        domain: [T],
        predicate: (T) -> String?
    ) {
        totalProperties += 1
        for item in domain {
            if let err = predicate(item) {
                fputs("✗ EXHAUSTIVE FAILED: \(name)\n  reason: \(err)\n  input: \(item)\n", stderr)
                exit(1)
            }
            totalCases += 1
        }
        print("  ✓ \(name) (\(domain.count) exhaustive cases)")
    }
}
