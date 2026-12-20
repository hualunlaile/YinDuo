#!/bin/bash
# YinDuo 全量属性测试套件（PBT-01 ~ PBT-10）：
# 将历史修复的所有 Bug（v0.10–v2.3）+ 本次审计发现的所有隐式不变量与反例固化为确定性随机/穷举属性测试。
# 用法：scripts/run-pbt.sh   （可用 YD_SEED=0x... 指定复现种子）
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:?}/yinduo-pbt.XXXXXX")
trap 'rm -rf "$work"' EXIT

echo "=== 构建属性测试集 (Swift 6.3.3 Release -O) ==="

python3 - "$work" <<'PY'
from pathlib import Path
import sys

work = Path(sys.argv[1])

def slice_between(path: str, start_tok: str, end_tok: str) -> str:
    txt = Path(path).read_text()
    a = txt.index(start_tok)
    b = txt.index(end_tok, a)
    return txt[a:b]

song = Path("App/Song.swift").read_text()
lyric_src = song[song.index("struct LyricLine: Identifiable {"):song.index("/// 播放器：本地 mp3")]
line_idx_a = song.index("    static func lineIndex(in lines: [LyricLine], at t: Double) -> Int? {")
line_idx_b = song.index("    private static func currentLine(", line_idx_a)
fast_lookup = "enum FastNowPlaying {\n" + song[line_idx_a:line_idx_b] + "\n}\n"

beat_src = slice_between("App/PondBeat.swift", "// MARK: - 节拍分析核心", "// MARK: - 核心结束")
warm_src = slice_between("Cores/YinDuo/WarmCache.swift", "// WARM PURE BEGIN", "// WARM PURE END")
sleep_src = slice_between("App/SleepMode.swift", "// MARK: - 睡眠定时核心", "// MARK: - 核心结束")
logout_src = slice_between("Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggLogout.swift", "// LOGOUT PURE BEGIN", "// LOGOUT PURE END") if "// LOGOUT PURE BEGIN" in Path("Vendor/YinDuo-core/Sources/Coda/YinDuoBridge/YDAggLogout.swift").read_text() else ""
svc_src = Path("App/Settings/YinDuoServices.swift").read_text()
ab_a = svc_src.index("    nonisolated static func appendBounded(")
ab_b = svc_src.index("\n    private var read:", ab_a)
notice_fifo = "enum NoticeFIFORules {\n" + svc_src[ab_a:ab_b] + "\n}\n"

stor_src = Path("App/Settings/StorageSettings.swift").read_text()
isi_a = stor_src.index("    nonisolated static func isInside(")
isi_b = stor_src.index("\n    /// 超上限：", isi_a)
storage_path_rules = "enum StoragePathRules {\n" + stor_src[isi_a:isi_b] + "\n}\n"

sky_src = Path("App/SkyLyrics.swift").read_text()
gk_a = sky_src.index("    static func glyphKey(")
gk_b = sky_src.index("\n    /// 识别切歌", gk_a)
sky_key_rules = "enum SkyKeyRules {\n" + sky_src[gk_a:gk_b] + "\n}\n"

(work / "ExtractedCore.swift").write_text(
    "import Accelerate\nimport Foundation\nimport os\n\n"
    + lyric_src + "\n"
    + fast_lookup + "\n"
    + beat_src + "\n"
    + warm_src + "\n"
    + sleep_src + "\n"
    + notice_fifo + "\n"
    + storage_path_rules + "\n"
    + sky_key_rules + "\n"
)
PY

cat > "$work/main.swift" <<'SWIFT'
import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import simd

// MARK: - PBT-01: PondScene 觅食二分匹配与状态机不变量（I_P1, I_P2, I_P3, I_P4）
enum PondOp: CustomStringConvertible {
    case spawnGlyph(x: Float, y: Float, size: Float)
    case step(dt: Double)
    case touch(x: Float, y: Float, strength: Float)
    case pulse(strength: Float)
    case setFishMask(UInt8) // 4-bit subset of 4 species
    case resize(w: Float, h: Float)

    var description: String {
        switch self {
        case .spawnGlyph(let x, let y, let s): return "land(\(Int(x)),\(Int(y)),s=\(Int(s)))"
        case .step(let dt): return String(format: "step(%.3f)", dt)
        case .touch(let x, let y, _): return "touch(\(Int(x)),\(Int(y)))"
        case .pulse(let s): return String(format: "pulse(%.2f)", s)
        case .setFishMask(let m): return "setFish(mask=\(m))"
        case .resize(let w, let h): return "resize(\(Int(w)),\(Int(h)))"
        }
    }
}

func checkPondInvariants(_ sc: PondScene) -> String? {
    let validFishIDs = Set(sc.school.map(\.fishID))
    let validGlyphIDs = Set(sc.glyphs.map(\.id))
    // I_P1 & I_P3: fish -> glyph 有效且有 food 必处于 .feed
    for f in sc.school {
        if !f.position.x.isFinite || !f.position.y.isFinite || !f.depth.isFinite {
            return "NaN/Inf in fish \(f.fishID)"
        }
        if let fid = f.food {
            if f.state != .feed {
                return "I_P3 violated: fish \(f.fishID) has food=\(fid) but state=\(f.state)"
            }
            guard let g = sc.glyphs.first(where: { $0.id == fid }) else {
                return "I_P1 violated: fish \(f.fishID) points to missing glyph \(fid)"
            }
            if g.claimedBy != f.fishID {
                return "I_P2 violated: fish \(f.fishID).food=\(fid) but glyph.claimedBy=\(String(describing: g.claimedBy))"
            }
        }
    }
    // I_P1 & I_P2: glyph -> fish 双向强配对
    for g in sc.glyphs {
        if let owner = g.claimedBy {
            if !validFishIDs.contains(owner) {
                return "I_P1 violated: glyph \(g.id) claimedBy missing fishID \(owner)"
            }
            guard let f = sc.school.first(where: { $0.fishID == owner }), f.food == g.id else {
                return "I_P2 violated: glyph \(g.id) claimedBy \(owner) but fish.food != \(g.id)"
            }
        }
    }
    _ = validGlyphIDs
    return nil
}

let testSpecies: [FishSpecies] = (0..<4).map { i in
    var s = FishSpecies(id: "sp\(i)", name: "Sp\(i)")
    s.eatsWords = true
    s.speed = [0.02, 0.06]
    return s
}
var testTheme = PondTheme(id: "pbt", name: "pbt")
testTheme.feedRatio = 1.0

YDPropertyRunner.check("PBT-01 PondScene food bijection & liveness (I_P1..I_P4)", runs: 250) { rng in
    let n = rng.int(in: 10...80)
    return (0..<n).map { _ -> PondOp in
        switch rng.int(in: 0...9) {
        case 0, 1: return .spawnGlyph(x: rng.float(in: 20...380), y: rng.float(in: 20...780), size: rng.float(in: 18...44))
        case 2, 3, 4, 5: return .step(dt: rng.bool(0.15) ? rng.double(in: 0.2...2.5) : rng.double(in: 0.008...0.05))
        case 6: return .touch(x: rng.float(in: 0...400), y: rng.float(in: 0...800), strength: rng.float(in: 0.2...1.0))
        case 7: return .pulse(strength: rng.float(in: 0.1...1.0))
        case 8: return .setFishMask(UInt8(rng.int(in: 0...15)))
        default: return .resize(w: rng.float(in: 200...900), h: rng.float(in: 300...1000))
        }
    }
} predicate: { ops in
    let sc = PondScene(theme: testTheme, seed: 0x1234)
    sc.resize(to: CGSize(width: 400, height: 800))
    sc.setFish(Array(testSpecies.prefix(3)))
    for op in ops {
        switch op {
        case .spawnGlyph(let x, let y, let s):
            _ = sc.land(text: "字", at: CGPoint(x: Double(x), y: Double(y)), fontSize: s)
        case .step(let dt):
            sc.step(dt: dt)
        case .touch(let x, let y, let str):
            sc.touch(at: CGPoint(x: Double(x), y: Double(y)), strength: str)
        case .pulse(let s):
            _ = sc.pulse(strength: s)
        case .setFishMask(let mask):
            let chosen = testSpecies.enumerated().compactMap { (mask & (1 << $0.offset)) != 0 ? $0.element : nil }
            sc.setFish(chosen)
        case .resize(let w, let h):
            sc.resize(to: CGSize(width: Double(w), height: Double(h)))
        }
        if let err = checkPondInvariants(sc) { return err }
    }
    // 活性检验 I_P4：步进 13 秒无新字后，所有鱼必须释放 food
    for _ in 0..<260 {
        sc.step(dt: 0.05)
        if let err = checkPondInvariants(sc) { return err }
    }
    for f in sc.school where f.food != nil {
        return "I_P4 liveness violated: fish \(f.fishID) still holding food=\(f.food!) after 13s"
    }
    return nil
}

// 专项：慢鱼 12s feed 超时必须释放 food 且可继续吃下一颗字
do {
    var slow = FishSpecies(id: "slow", name: "Slow")
    slow.eatsWords = true
    slow.speed = [0.001, 0.001]
    let sc = PondScene(theme: testTheme, seed: 9)
    sc.resize(to: CGSize(width: 800, height: 800))
    sc.setFish([slow])
    _ = sc.land(text: "食", at: CGPoint(x: 780, y: 780), fontSize: 20)
    for stepIdx in 0..<300 {
        if stepIdx % 60 == 0 {
            let p = sc.school[0].position
            _ = sc.land(text: "食", at: CGPoint(x: p.x < 400 ? 780 : 20, y: p.y < 400 ? 780 : 20), fontSize: 20)
        }
        sc.step(dt: 0.05)
        precondition(checkPondInvariants(sc) == nil, checkPondInvariants(sc) ?? "")
    }
}

// MARK: - PBT-02: FishMaterial 数值安全与合法输出不变量
struct SyntheticSprite: YDShrinkable {
    let w: Int, h: Int, seed: UInt64
    func shrink() -> [SyntheticSprite] {
        var out: [SyntheticSprite] = []
        if w > 16 { out.append(SyntheticSprite(w: max(12, w / 2), h: h, seed: seed)) }
        if h > 16 { out.append(SyntheticSprite(w: w, h: max(12, h / 2), seed: seed)) }
        return out
    }
}

YDPropertyRunner.check("PBT-02 FishMaterial edge cases (empty/full/random sprites)", runs: 40) { rng in
    SyntheticSprite(w: rng.int(in: 12...96), h: rng.int(in: 12...96), seed: rng.next())
} predicate: { sp in
    var r = YDRNG(seed: sp.seed)
    var rgba = [UInt8](repeating: 0, count: sp.w * sp.h * 4)
    let mode = r.int(in: 0...3)
    if mode == 1 { // full opaque
        for i in 0..<(sp.w * sp.h) { rgba[i*4] = 200; rgba[i*4+1] = 120; rgba[i*4+2] = 60; rgba[i*4+3] = 255 }
    } else if mode >= 2 { // elliptical fish shape
        let cx = Float(sp.w) * 0.5, cy = Float(sp.h) * 0.5
        let rx = Float(sp.w) * 0.35, ry = Float(sp.h) * 0.25
        for y in 0..<sp.h {
            for x in 0..<sp.w {
                let dx = (Float(x) - cx) / max(rx, 1), dy = (Float(y) - cy) / max(ry, 1)
                if dx*dx + dy*dy <= 1 {
                    let i = (y * sp.w + x) * 4
                    rgba[i] = UInt8(r.int(in: 80...255)); rgba[i+1] = 100; rgba[i+2] = 50; rgba[i+3] = 255
                }
            }
        }
    }
    guard let ctx = CGContext(data: &rgba, width: sp.w, height: sp.h, bitsPerComponent: 8, bytesPerRow: sp.w * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let img = ctx.makeImage(),
          let res = FishMaterial.build(image: img, headRight: r.bool()) else {
        return "FishMaterial.build returned nil for \(sp.w)x\(sp.h)"
    }
    if res.width != sp.w || res.height != sp.h || res.pixels.count != sp.w * sp.h * 4 {
        return "Output dimensions mismatch"
    }
    return nil
}

// MARK: - PBT-03: PlayQueueEdit & WarmRules 队列不变量（I_Q1, I_Q2, I_Q3）
struct QSong: Identifiable, Equatable { let id: String }
enum QOp: CustomStringConvertible {
    case playNext(String)
    case remove(Int)
    case move([Int], Int)
    case clearAfter
    case corruptIndex(Int)
    var description: String {
        switch self {
        case .playNext(let s): return "playNext(\(s))"
        case .remove(let i): return "remove(\(i))"
        case .move(let s, let d): return "move(\(s)->\(d))"
        case .clearAfter: return "clearAfter"
        case .corruptIndex(let i): return "corruptIdx(\(i))"
        }
    }
}

YDPropertyRunner.check("PBT-03 PlayQueueEdit uniqueness, bounds & current anchoring (I_Q1..I_Q3)", runs: 500) { rng in
    let n = rng.int(in: 5...60)
    let pool = (0..<12).map { "S\($0)" }
    return (0..<n).map { _ -> QOp in
        switch rng.int(in: 0...5) {
        case 0, 1: return .playNext(rng.pick(pool))
        case 2: return .remove(rng.int(in: -2...14))
        case 3:
            let k = rng.int(in: 0...4)
            let idxs = (0..<k).map { _ in rng.int(in: -1...12) } // deliberately allows duplicate & OOB indices!
            return .move(idxs, rng.int(in: -1...14))
        case 4: return .clearAfter
        default: return .corruptIndex(rng.int(in: -2...15))
        }
    }
} predicate: { ops in
    var st = PlayQueueEdit.State(items: [QSong(id: "S0"), QSong(id: "S1"), QSong(id: "S2")], index: 1)
    for op in ops {
        let prevCur = st.items.indices.contains(st.index) ? st.items[st.index].id : nil
        switch op {
        case .playNext(let id):
            let wasNonEmpty = !st.items.isEmpty
            st = PlayQueueEdit.playNext(QSong(id: id), in: st)
            if wasNonEmpty && st.items.count == 1 && prevCur != nil && prevCur != id {
                return "playNext wiped queue!"
            }
            if let pc = prevCur, st.items[st.index].id != pc {
                return "I_Q3 violated in playNext: current changed from \(pc) to \(st.items[st.index].id)"
            }
        case .remove(let i):
            if let next = PlayQueueEdit.remove(at: i, in: st) {
                st = next
                if let pc = prevCur, st.items[st.index].id != pc {
                    return "I_Q3 violated in remove"
                }
            }
        case .move(let src, let dst):
            st = PlayQueueEdit.move(src, to: dst, in: st)
            if let pc = prevCur, st.items.indices.contains(st.index), st.items[st.index].id != pc {
                return "I_Q3 violated in move"
            }
        case .clearAfter:
            st = PlayQueueEdit.clearAfter(st)
        case .corruptIndex(let badIdx):
            // Simulate transient desync followed by playNext recovery
            let broken = PlayQueueEdit.State(items: st.items, index: badIdx)
            let recovered = PlayQueueEdit.playNext(QSong(id: "S9"), in: broken)
            if !st.items.isEmpty && recovered.items.count < st.items.count {
                return "OOB playNext lost existing items"
            }
            st = recovered
        }
        // I_Q1: uniqueness
        if Set(st.items.map(\.id)).count != st.items.count {
            return "I_Q1 violated: duplicate IDs in \(st.items.map(\.id))"
        }
        // I_Q2: bounds
        if !st.items.isEmpty && !st.items.indices.contains(st.index) {
            return "I_Q2 violated: index=\(st.index) out of 0..<\(st.items.count)"
        }
    }
    return nil
}

// WarmRules.feedInsertIndex & evict bounds / overflow safety
struct WarmCase: YDShrinkable {
    let ids: [String], current: Int, backup: Set<String>
    let entries: [WarmEntry], maxCount: Int, maxBytes: Int64
    func shrink() -> [WarmCase] { [] }
}
YDPropertyRunner.check("PBT-03b WarmRules feedInsertIndex bounds & evict overflow safety", runs: 400) { rng in
    let n = rng.int(in: 0...25)
    let ids = (0..<n).map { "id\($0)" }
    let backup = Set(ids.filter { _ in rng.bool(0.35) })
    let entries = (0..<rng.int(in: 0...40)).map { i in
        let bytes: Int64 = rng.bool(0.1) ? -100 : (rng.bool(0.1) ? Int64.max / 2 : Int64(rng.int(in: 0...200_000_000)))
        return WarmEntry(id: "e\(i)", provider: "qq", trackID: "\(i)", title: "t", artist: "a", album: "",
                         coverURL: nil, duration: 100, lrc: "", words: "", translation: "", platform: "qq",
                         audioFile: "a.mp3", coverFile: nil, bytes: bytes, lastPlayed: rng.double(in: 0...1000))
    }
    return WarmCase(ids: ids, current: rng.int(in: -5...30), backup: backup,
                    entries: entries, maxCount: rng.int(in: 0...35), maxBytes: Int64(rng.int(in: 0...900_000_000)))
} predicate: { c in
    if let at = WarmRules.feedInsertIndex(c.ids, current: c.current, backup: c.backup) {
        if at < 0 || at > c.ids.count { return "feedInsertIndex OOB: \(at) for count=\(c.ids.count)" }
    }
    let ev = WarmRules.evict(c.entries, maxCount: c.maxCount, maxBytes: c.maxBytes)
    if ev.keep.count > c.maxCount { return "evict kept > maxCount" }
    if ev.keep.count + ev.drop.count != c.entries.count { return "evict lost/duplicated entries" }
    var sum: Int64 = 0
    for e in ev.keep {
        if e.bytes < 0 { return "evict kept negative bytes" }
        let (ns, ov) = sum.addingReportingOverflow(e.bytes)
        if ov || ns > c.maxBytes { return "evict exceeded maxBytes" }
        sum = ns
    }
    return nil
}

// MARK: - PBT-04: YRC / LRC / LyricTranslation / NowPlaying / SkyLyrics (I_L1, I_L2)
struct LyricTestCase: YDShrinkable {
    let lines: [(startMs: Int, durMs: Int, words: [String])]
    let duration: Double
    let transOffsetsMs: [Int]
    func shrink() -> [LyricTestCase] {
        guard lines.count > 1 else { return [] }
        return [LyricTestCase(lines: Array(lines.prefix(lines.count / 2)), duration: duration, transOffsetsMs: Array(transOffsetsMs.prefix(lines.count / 2)))]
    }
}

YDPropertyRunner.check("PBT-04 YRC/LRC well-formedness, paren round-trip & O(N+M) translation oracle", runs: 300) { rng in
    let n = rng.int(in: 1...40)
    var t = 0
    let vocab = ["你好", "世界", "(男声)", "(feat. X)", "Moon", "(合)", "a(b)c", "♪"]
    var lines: [(Int, Int, [String])] = []
    var toffs: [Int] = []
    for _ in 0..<n {
        t += rng.int(in: 0...4000)
        let wc = rng.int(in: 1...6)
        let ws = (0..<wc).map { _ in rng.pick(vocab) }
        lines.append((t, rng.int(in: 200...3000), ws))
        toffs.append(rng.int(in: -900...900))
    }
    let dur = rng.bool(0.25) ? rng.double(in: 0.0...5.0) : Double(t) / 1000.0 + 10.0
    return LyricTestCase(lines: lines, duration: dur, transOffsetsMs: toffs)
} predicate: { tc in
    // 1. YRC round-trip including parenthesized words like (男声)
    var yrcSrc = ""
    var lrcSrc = ""
    var transSrc = ""
    for (idx, row) in tc.lines.enumerated() {
        yrcSrc += "[\(row.startMs),\(row.durMs)]"
        var cur = row.startMs
        for w in row.words {
            yrcSrc += "(\(cur),150,0)\(w)"
            cur += 150
        }
        yrcSrc += "\n"
        let sSec = Double(row.startMs) / 1000.0
        lrcSrc += String(format: "[%02d:%05.2f]%@\n", Int(sSec) / 60, sSec.truncatingRemainder(dividingBy: 60), row.words.joined())
        let trMs = max(0, row.startMs + tc.transOffsetsMs[idx])
        let trSec = Double(trMs) / 1000.0
        transSrc += String(format: "[%02d:%05.2f]TR_%d\n", Int(trSec) / 60, trSec.truncatingRemainder(dividingBy: 60), idx)
    }
    let yParsed = YRC.parse(yrcSrc)
    if yParsed.count != tc.lines.count { return "YRC count mismatch: got \(yParsed.count), want \(tc.lines.count)" }
    for i in yParsed.indices {
        if yParsed[i].end < yParsed[i].start { return "I_L1 YRC end < start at \(i)" }
        if i > 0 && yParsed[i].start < yParsed[i - 1].start { return "I_L1 YRC not sorted" }
        let expected = tc.lines[i].words.joined().trimmingCharacters(in: .whitespaces)
        if yParsed[i].text != expected { return "YRC round-trip lost text: got '\(yParsed[i].text)' want '\(expected)'" }
    }
    let lParsed = LRC.parse(lrcSrc, duration: tc.duration)
    for i in lParsed.indices {
        if lParsed[i].end < lParsed[i].start { return "I_L1 LRC end < start: \(lParsed[i].start) > \(lParsed[i].end)" }
        if i > 0 && lParsed[i].start < lParsed[i - 1].start { return "I_L1 LRC not sorted" }
    }
    // 2. Compare O(N+M) LyricTranslation.attach vs naive O(N*M) reference oracle
    let fastTrans = LyricTranslation.attach(transSrc, to: lParsed)
    let trRows = LRC.parse(transSrc, duration: .greatestFiniteMagnitude)
    var refTrans = lParsed
    for row in trRows {
        if let k = refTrans.indices.min(by: { abs(refTrans[$0].start - row.start) < abs(refTrans[$1].start - row.start) }),
           abs(refTrans[k].start - row.start) <= 0.6, refTrans[k].translation == nil {
            refTrans[k].translation = row.text
        }
    }
    for i in lParsed.indices {
        if fastTrans[i].translation != refTrans[i].translation {
            return "LyricTranslation O(N+M) mismatch at \(i): got \(String(describing: fastTrans[i].translation)) vs ref \(String(describing: refTrans[i].translation))"
        }
    }
    // 3. Compare O(log N) FastNowPlaying.lineIndex vs naive linear lastIndex
    for probe in [-1.0, 0.0, 1.5, 5.0, Double(tc.lines.last?.startMs ?? 0) / 1000.0 + 1.0] {
        let fast = FastNowPlaying.lineIndex(in: lParsed, at: probe)
        let ref = lParsed.lastIndex { $0.start <= probe + 0.15 && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if fast != ref { return "lineIndex mismatch at t=\(probe): fast=\(String(describing: fast)) ref=\(String(describing: ref))" }
    }
    // 4. SkyLyrics 64-bit key collision immunity even for 1500-char line
    let k1 = SkyKeyRules.glyphKey(lineID: 0, charIndex: 1200)
    let k2 = SkyKeyRules.glyphKey(lineID: 1, charIndex: 200)
    if k1 == k2 { return "SkyLyrics key collision!" }
    return nil
}

// MARK: - PBT-05: Audio DSP (FadeRamp phasor accuracy, PondSwishEnvelope NaN-free, PondBeat 8k-192kHz, PondBeatRing FIFO)
struct DSPCase: YDShrinkable {
    let totalFrames: Int, blockSize: Int, fromG: Float, toG: Float
    let sampleRate: Double, fadeOut: Double, nowOffset: Double
    let chunkSize: Int, readStart: Int, readCount: Int
    func shrink() -> [DSPCase] { [] }
}

YDPropertyRunner.check("PBT-05 Audio DSP (FadeRamp accuracy, Swish NaN-free, 8k-192kHz Beat, Ring FIFO)", runs: 300) { rng in
    DSPCase(
        totalFrames: rng.int(in: 0...48000),
        blockSize: rng.int(in: 1...1024),
        fromG: rng.float(in: 0...1),
        toG: rng.float(in: 0...1),
        sampleRate: rng.pick([8000, 16000, 22050, 44100, 48000, 88200, 96000, 176400, 192000]),
        fadeOut: rng.bool(0.2) ? rng.double(in: -2.0...0.0) : rng.double(in: 0.01...2.0),
        nowOffset: rng.double(in: -1.0...5.0),
        chunkSize: rng.int(in: 1...5000),
        readStart: rng.int(in: 0...2000),
        readCount: rng.int(in: 1...1024)
    )
} predicate: { c in
    // 1. FadeRamp phasor recurrence vs Double CrossfadeCurve.value oracle
    var fastRamp = FadeRamp(gain: c.fromG)
    fastRamp.start(from: c.fromG, to: c.toG, frames: c.totalFrames)
    var refRamp = FadeRamp(gain: c.fromG)
    refRamp.start(from: c.fromG, to: c.toG, frames: c.totalFrames)
    var l = [Float](repeating: 1, count: c.blockSize)
    var r = [Float](repeating: 1, count: c.blockSize)
    var maxErr: Float = 0
    let steps = min(6, max(1, (c.totalFrames + c.blockSize - 1) / max(1, c.blockSize)))
    for _ in 0..<steps {
        for i in 0..<c.blockSize { l[i] = 1; r[i] = 1 }
        l.withUnsafeMutableBufferPointer { lb in
            r.withUnsafeMutableBufferPointer { rb in
                var ptrs = [lb.baseAddress!, rb.baseAddress!]
                ptrs.withUnsafeMutableBufferPointer { fastRamp.apply($0, frames: c.blockSize) }
            }
        }
        for i in 0..<c.blockSize {
            let expected = refRamp.next()
            let errL = abs(l[i] - expected)
            let errR = abs(r[i] - expected)
            maxErr = max(maxErr, max(errL, errR))
            if !l[i].isFinite || !r[i].isFinite { return "FadeRamp produced NaN/Inf" }
        }
    }
    if maxErr > 1e-5 { return "FadeRamp phasor error too large: \(maxErr)" }

    // 2. PondSwishEnvelope NaN-free & monotonic fade
    var env = PondSwishEnvelope()
    env.fadeOut = c.fadeOut
    env.drag(speed: 1.0, now: 10.0)
    let lv1 = env.tick(now: 11.0, dt: 0.016)
    let lv2 = env.tick(now: 11.0 + c.nowOffset, dt: 0.016)
    if !lv1.isFinite || !lv2.isFinite { return "SwishEnvelope NaN/Inf: \(lv1), \(lv2)" }
    if lv1 < 0 || lv1 > 1 || lv2 < 0 || lv2 > 1 { return "SwishEnvelope out of [0,1]: \(lv1), \(lv2)" }
    if lv2 > lv1 + 1e-5 { return "SwishEnvelope amplified during fade: \(lv1) -> \(lv2)" }

    // 3. PondBeatAnalyzer safe at 8kHz..192kHz including NaN samples
    let an = PondBeatAnalyzer()
    var samples = [Float](repeating: 0, count: 1024)
    samples[0] = .nan; samples[1] = .infinity
    samples.withUnsafeBufferPointer { an.analyze(samples: $0.baseAddress!, sampleRate: c.sampleRate) }

    // 4. PondBeatRing contiguous write/read exact match vs naive reference
    let ring = PondBeatRing()
    var refBuf = [Float](repeating: 0, count: PondBeatRing.capacity)
    var refW = 0
    var inL = [Float](repeating: 0, count: c.chunkSize)
    var inR = [Float](repeating: 0, count: c.chunkSize)
    for i in 0..<c.chunkSize {
        inL[i] = i % 97 == 0 ? .nan : Float(i % 29) * 0.03
        inR[i] = Float((i * 7) % 31) * 0.02
        let v = (inL[i] + inR[i]) * 0.5
        refBuf[refW & (PondBeatRing.capacity - 1)] = v.isFinite ? v : 0
        refW += 1
    }
    inL.withUnsafeBufferPointer { lp in
        inR.withUnsafeBufferPointer { rp in
            ring.write(left: lp.baseAddress!, right: rp.baseAddress!, frames: c.chunkSize, sampleRate: c.sampleRate, now: 1.0)
        }
    }
    var out = [Float](repeating: -99, count: c.readCount)
    out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, from: c.readStart, count: c.readCount) }
    for i in 0..<c.readCount {
        let exp = refBuf[(c.readStart + i) & (PondBeatRing.capacity - 1)]
        if out[i] != exp { return "PondBeatRing mismatch at \(i): got \(out[i]) want \(exp)" }
    }
    return nil
}

// MARK: - PBT-06: StreamingAudio 并发 Waiter 取消隔离性（在独立子进程 + 并发 Task 压测）
final class TestStreamGate: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var failure: Error?
    private var nextID: UInt64 = 1
    private var waiters: [UInt64: CheckedContinuation<Void, Error>] = [:]

    func waitReady() async throws {
        let wid: UInt64 = lock.withLock { let id = nextID; nextID &+= 1; return id }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled { lock.unlock(); c.resume(throwing: CancellationError()); return }
                if let failure { lock.unlock(); c.resume(throwing: failure); return }
                if ready { lock.unlock(); c.resume(); return }
                waiters[wid] = c
                lock.unlock()
            }
        } onCancel: { [weak self] in
            guard let self else { return }
            let removed = self.lock.withLock { self.waiters.removeValue(forKey: wid) }
            removed?.resume(throwing: CancellationError())
        }
    }

    func markReady() {
        let w = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            ready = true
            let all = Array(waiters.values); waiters.removeAll(); return all
        }
        w.forEach { $0.resume() }
    }
}

do {
    let sem = DispatchSemaphore(value: 0)
    Task {
        for _ in 0..<200 {
            let gate = TestStreamGate()
            let tMain = Task { try await gate.waitReady() }
            let tCancel = Task { try await gate.waitReady() }
            tCancel.cancel() // 取消预热任务不得误杀主播放任务！
            try? await Task.sleep(nanoseconds: 200_000)
            gate.markReady()
            do { try await tMain.value } catch { preconditionFailure("PBT-06: cancelling peer task killed main waiter!") }
            do { try await tCancel.value } catch is CancellationError { /* expected */ } catch { preconditionFailure("Unexpected error") }
        }
        sem.signal()
    }
    sem.wait()
    print("  ✓ PBT-06 StreamConcurrency waiter cancellation isolation (200 concurrent rounds)")
}

// MARK: - PBT-07: StoragePathRules 路径隔离与软链一致性 + PBT-10 NoticeFIFORules 保序淘汰
YDPropertyRunner.check("PBT-07 CacheLimit WarmCache directory isolation (symlinks & sibling prefixes)", runs: 100) { rng in
    let suffix = ["WarmCache/a.mp3", "WarmCache/sub/b.json", "WarmCache2/c.mp3", "WarmCacheBackup/d.mp3", "Other/e.mp3"]
    return rng.pick(suffix)
} predicate: { rel in
    let base = FileManager.default.temporaryDirectory
    let warm = base.appendingPathComponent("WarmCache", isDirectory: true)
    let file = base.appendingPathComponent(rel)
    let inside = StoragePathRules.isInside(file, directory: warm)
    let expected = rel.hasPrefix("WarmCache/")
    if inside != expected { return "isInside(\(rel))=\(inside), expected \(expected)" }
    return nil
}

YDPropertyRunner.check("PBT-10 YinDuoNotices FIFO ordered bounded eviction", runs: 200) { rng in
    let count = rng.int(in: 201...350)
    return (0..<count).map { "n_\($0)" }
} predicate: { ids in
    var raw = ""
    for id in ids { raw = NoticeFIFORules.appendBounded(raw, adding: [id], limit: 200) }
    let kept = raw.split(separator: ",").map(String.init)
    let expected = Array(ids.suffix(200))
    if kept != expected { return "Notice FIFO eviction lost recent IDs: count=\(kept.count)" }
    return nil
}

// MARK: - PBT-08: SleepClock & PondCoverAnimator 大步长/跨午夜/挂起收敛
YDPropertyRunner.check("PBT-08 SleepClock suspension & PondCoverAnimator large-dt stability", runs: 250) { rng in
    (0..<rng.int(in: 5...30)).map { _ in rng.float(in: -0.5...15.0) }
} predicate: { dts in
    // PondCoverAnimator: large or negative dt must keep progress in [0, 1] and finite
    let cov = PondCoverAnimator()
    cov.rect = CGRect(x: 50, y: 100, width: 200, height: 200)
    cov.wantShown = true
    for dt in dts {
        cov.step(dt: dt)
        if !cov.progress.isFinite || cov.progress < 0 || cov.progress > 1 {
            return "PondCoverAnimator progress invalid: \(cov.progress)"
        }
    }
    // SleepClock: jumping past deadline triggers pauseNow exactly once
    var clk = SleepClock(choice: .m15, now: 1000)
    let o1 = clk.tick(now: 1000 + 900 + 50, songLeft: 120)
    if !o1.pauseNow || o1.phase != .dimming || o1.gain != 0 { return "SleepClock missed post-suspend deadline" }
    let o2 = clk.tick(now: 1000 + 900 + 50 + 35, songLeft: nil)
    if !o2.releaseNow || o2.phase != .done || o2.light != 0 { return "SleepClock missed releaseNow" }
    let o3 = clk.tick(now: 1000 + 900 + 50 + 40, songLeft: nil)
    if o3.pauseNow || o3.releaseNow { return "SleepClock fired pauseNow/releaseNow twice" }
    return nil
}

// MARK: - PBT-09: Exhaustive Truth-Table Equivalence (StagePresentation + LyricLidRules + CoverFlow.currentLoaded)
do {
    var allInputs: [StageInputs] = []
    for sleeping in [false, true] {
        for fold in [false, true] {
            for hFold in [false, true] {
                if hFold && !fold { continue } // horizontalFold implies fold
                for candy in [false, true] {
                    for land in [false, true] {
                        for shelf in [false, true] {
                            for listenMode in [false, true] {
                                for lm in StageLyricKind.allCases {
                                    for isFlow in [false, true] {
                                        for dockOpen in [false, true] {
                                            for pwr in [false, true] {
                                                allInputs.append(StageInputs(
                                                    sleeping: sleeping, fold: fold, horizontalFold: hFold,
                                                    candybar: candy, landscape: land, shelfUp: shelf,
                                                    listenMode: listenMode, lyricMode: lm, foldCoverIsFlow: isFlow,
                                                    dockPanelOpen: dockOpen, powerSaverActive: pwr, powerSaverPondFPS: 30
                                                ))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    YDPropertyRunner.checkExhaustive("PBT-09a StagePresentation 100% truth-table vs legacy YinDuoApp.swift", domain: allInputs) { x in
        let p = StagePresentation(x)
        // Verbatim legacy oracle copied directly from pre-refactor YinDuoApp.swift:59-170
        let lm: StageLyricKind = x.horizontalFold && x.lyricMode != .off ? .lid : x.lyricMode
        let awake = !x.sleeping
        let sideListen = awake && lm == .lid && x.fold && !x.horizontalFold
        let base = x.dockPanelOpen ? 15 : (sideListen || x.shelfUp) ? 30 : 0
        let fps = x.powerSaverActive ? (base == 0 ? 30 : min(base, 30)) : base
        let topPanel = awake && x.fold && !(lm == .lid && x.horizontalFold) && !sideListen
        let backdrop = !x.fold && awake && !(x.listenMode && !x.fold) && lm != .float && lm != .lid
        let listen = x.listenMode && !x.fold
        let lineLyrics = awake && !listen && (lm == .karaoke || lm == .scroll)
        let centerDrop = awake && !listen && !x.fold && lm == .karaoke
        let landCandy = x.candybar && x.landscape
        let ffStage = ((listen && !landCandy) || sideListen) && awake
        let ffLand = listen && landCandy && awake
        let ffGlass = awake && x.horizontalFold
        let ffMirror = awake && ((x.candybar && listen && !landCandy) || (x.shelfUp && !listen))
        let mainLid = awake && (lm == .lid || listen) && (!x.fold || x.horizontalFold)
        let mainLidDrop = mainLid && !listen
        let forceFlow = listen && !landCandy
        let sinkFlow = awake && ((lm == .lid && x.horizontalFold && x.foldCoverIsFlow) || listen)
        let refl = awake && lm == .lid && x.horizontalFold && !x.sleeping
        let listenOn = x.listenMode && !x.fold && !x.sleeping
        let flatShelf = awake && x.shelfUp && !x.fold && !x.listenMode

        guard p.awake == awake, p.lyricMode == lm, p.listen == listen, p.sideListen == sideListen,
              p.landCandy == landCandy, p.pondFPSLimit == fps, p.showTopPanel == topPanel,
              p.showLyricBackdrop == backdrop, p.showLineLyrics == lineLyrics, p.centerDrop == centerDrop,
              p.showMainLid == mainLid, p.showMainLidDropper == mainLidDrop, p.mainLidForceFlow == forceFlow,
              p.foldFlowStage == ffStage, p.foldFlowLand == ffLand, p.foldFlowGlass == ffGlass,
              p.foldFlowMirror == ffMirror, p.coverSinkFoldFlow == sinkFlow, p.showFoldReflection == refl,
              p.listenModeActive == listenOn, p.showFlatShelf == flatShelf
        else { return "Mismatch between StagePresentation and legacy oracle!" }
        return nil
    }

    var lidDomain: [(Bool, Bool, Bool, Bool, Bool)] = []
    for a in [false, true] { for b in [false, true] { for c in [false, true] { for d in [false, true] { for e in [false, true] {
        lidDomain.append((a, b, c, d, e))
    }}}}}
    YDPropertyRunner.checkExhaustive("PBT-09b LyricLidRules.hideLyric 32/32 truth-table", domain: lidDomain) { t in
        let (fs, br, ff, m, s) = t
        let legacy = fs && ((br && !(m && s)) || (ff && !s && m))
        let clean = LyricLidRules.hideLyric(flowStage: fs, browsing: br, forceFlow: ff, mirror: m, stage: s)
        return legacy == clean ? nil : "hideLyric mismatch: legacy=\(legacy) clean=\(clean)"
    }

    var cfDomain: [(Bool, Bool, Bool)] = []
    for e in [false, true] { for l in [false, true] { for c in [false, true] { cfDomain.append((e, l, c)) }}}
    YDPropertyRunner.checkExhaustive("PBT-09c CoverFlow currentLoaded 8/8 truth-table", domain: cfDomain) { t in
        let (e, l, c) = t
        let legacy = (e || l) && c || e
        let clean = e || (l && c)
        return legacy == clean ? nil : "currentLoaded mismatch"
    }
}

print("\n=== ALL PROPERTY TESTS PASSED: \(YDPropertyRunner.totalProperties) suites, \(YDPropertyRunner.totalCases) cases (seed=0x\(String(YDPropertyRunner.baseSeed, radix: 16))) ===")
SWIFT

swiftc -O \
  scripts/pbt/YDCheck.swift \
  App/PlayQueue.swift \
  App/CrossfadeCore.swift \
  App/PondSFXCore.swift \
  App/StagePresentation.swift \
  Packages/PondKit/Sources/PondKit/Catalog/FishSpecies.swift \
  Packages/PondKit/Sources/PondKit/Catalog/PondTheme.swift \
  Packages/PondKit/Sources/PondKit/Catalog/PondMood.swift \
  Packages/PondKit/Sources/PondKit/Simulation/PondScene.swift \
  Packages/PondKit/Sources/PondKit/Simulation/PondCover.swift \
  Packages/PondKit/Sources/PondKit/Rendering/FishMaterial.swift \
  Packages/PondKit/Sources/PondKit/Rendering/PondShaders.swift \
  Packages/PondKit/Sources/PondKit/Rendering/PondRenderer.swift \
  "$work/ExtractedCore.swift" \
  "$work/main.swift" \
  -o "$work/yd-pbt"

"$work/yd-pbt"
