import Foundation

/// 舞台展示纯函数投影：把 `YinDuoRoot.body` 中分散交织的 15+ 个布尔条件收拢为单一不可变值类型。
/// 零 SwiftUI / UIKit 依赖，支持独立 `swiftc` 穷举全部离散状态组合做 100% 真值表等价回归。
enum StageLyricKind: String, CaseIterable, Equatable {
    case lid, fall, karaoke, scroll, float, off
}

struct StageInputs: Equatable {
    var sleeping: Bool
    var fold: Bool
    var horizontalFold: Bool
    var candybar: Bool
    var landscape: Bool
    var shelfUp: Bool
    var listenMode: Bool
    var lyricMode: StageLyricKind
    var foldCoverIsFlow: Bool
    var dockPanelOpen: Bool
    var powerSaverActive: Bool
    var powerSaverPondFPS: Int = 30
}

struct StagePresentation: Equatable {
    let awake: Bool
    let lyricMode: StageLyricKind
    let listen: Bool
    let sideListen: Bool
    let landCandy: Bool
    let pondFPSLimit: Int
    let showTopPanel: Bool
    let showLyricBackdrop: Bool
    let showLineLyrics: Bool
    let centerDrop: Bool
    let showMainLid: Bool
    let showMainLidDropper: Bool
    let mainLidForceFlow: Bool
    let foldFlowStage: Bool
    let foldFlowLand: Bool
    let foldFlowGlass: Bool
    let foldFlowMirror: Bool
    let coverSinkFoldFlow: Bool
    let showFoldReflection: Bool
    let listenModeActive: Bool
    let showFlatShelf: Bool

    init(_ x: StageInputs) {
        let awake = !x.sleeping
        // 上下半折叠：上半屏固定用逐字歌词盖板（除非用户选了不显示）
        let lm: StageLyricKind = (x.horizontalFold && x.lyricMode != .off) ? .lid : x.lyricMode
        let listen = x.listenMode && !x.fold
        let sideListen = awake && x.fold && !x.horizontalFold && lm == .lid
        let landCandy = x.candybar && x.landscape

        let baseFPS = x.dockPanelOpen ? 15 : (sideListen || x.shelfUp) ? 30 : 0
        let fpsLimit: Int
        if x.powerSaverActive {
            fpsLimit = baseFPS == 0 ? x.powerSaverPondFPS : min(baseFPS, x.powerSaverPondFPS)
        } else {
            fpsLimit = baseFPS
        }

        self.awake = awake
        self.lyricMode = lm
        self.listen = listen
        self.sideListen = sideListen
        self.landCandy = landCandy
        self.pondFPSLimit = fpsLimit
        // 布尔代数化简：awake && fold && !(lm == .lid && hFold) && !sideListen ≡ awake && fold && lm != .lid
        self.showTopPanel = awake && x.fold && lm != .lid
        self.showLyricBackdrop = awake && !x.fold && !listen && lm != .float && lm != .lid
        self.showLineLyrics = awake && !listen && (lm == .karaoke || lm == .scroll)
        self.centerDrop = awake && !listen && !x.fold && lm == .karaoke
        let mainLid = awake && (lm == .lid || listen) && (!x.fold || x.horizontalFold)
        self.showMainLid = mainLid
        self.showMainLidDropper = mainLid && !listen
        self.mainLidForceFlow = listen && !landCandy
        self.foldFlowStage = awake && ((listen && !landCandy) || sideListen)
        self.foldFlowLand = awake && listen && landCandy
        self.foldFlowGlass = awake && x.horizontalFold
        self.foldFlowMirror = awake && ((x.candybar && listen && !landCandy) || (x.shelfUp && !listen))
        self.coverSinkFoldFlow = awake && ((lm == .lid && x.horizontalFold && x.foldCoverIsFlow) || listen)
        self.showFoldReflection = awake && x.horizontalFold && lm == .lid
        self.listenModeActive = awake && listen
        self.showFlatShelf = awake && x.shelfUp && !x.fold && !x.listenMode
    }
}

/// 盖板歌词隐藏条件纯函数化简（对应 LyricLid.swift:392 的 6 算子嵌套条件，32/32 真值表严格等价）。
enum LyricLidRules {
    static func hideLyric(flowStage: Bool, browsing: Bool, forceFlow: Bool, mirror: Bool, stage: Bool) -> Bool {
        guard flowStage else { return false }
        let dualMirrorStage = mirror && stage
        if dualMirrorStage { return false }
        let mirrorOnlyFlow = mirror && !stage && forceFlow
        return browsing || mirrorOnlyFlow
    }
}
