import PondKit
import Foundation

/// 玻璃方块 / 半折叠封面流倾斜接口。
/// 陀螺仪采样已停用（耗电发热），正式态零 CMMotionManager / 零 NotificationCenter 开销；
/// 保留所有公开键名、方法签名与 `YD_GLASS_TILT=roll,pitch` 调试注入能力。
@MainActor
final class GlassTiltMotion {
    static let shared = GlassTiltMotion()

    /// 设置键：封面样式 glass / tile（默认玻璃）
    static let glassTiltStyleKey = "pondCoverStyle"
    /// 设置键：封面随手机晃动（默认开；玻璃方块和半折叠封面流共用）
    static let glassTiltFollowKey = "glassTiltFollow"
    /// 设置键：鱼体质感（默认开）
    static let glassTiltSheenKey = "pondFishSheen"

    /// 软限位（弧度）：±12°
    static let glassTiltLimit: Float = 12 * .pi / 180
    /// 零点漂回的时间常数（秒）
    static let glassTiltZeroTau: Double = 3.0
    /// 低通时间常数（秒）
    static let glassTiltSmoothTau: Double = 0.09

    /// 耗电监控用：陀螺仪已整体停用，恒为 false
    var glassTiltActive: Bool { false }
    private weak var glassTiltController: PondController?

    // 外部条件（仅在启用调试注入 YD_GLASS_TILT 时生效）
    private var glassTiltCoverShown = false
    private var glassTiltIsGlass = true
    private var glassTiltFollow = true
    private var glassTiltFlowShown = false

    /// 调试注入的固定角度（弧度，roll / pitch）
    private let glassTiltFixed: SIMD2<Float>? = {
        guard let e = ProcessInfo.processInfo.environment["YD_GLASS_TILT"] else { return nil }
        let n = e.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 2 else { return nil }
        return SIMD2(n[0], n[1]) * .pi / 180
    }()

    private init() {}

    func glassTiltAttach(_ controller: PondController) {
        guard glassTiltController !== controller else { return }
        glassTiltController = controller
        glassTiltRefresh()
    }

    func glassTiltSet(coverShown: Bool? = nil, isGlass: Bool? = nil, follow: Bool? = nil, sceneActive: Bool? = nil,
                      flowShown: Bool? = nil) {
        guard glassTiltFixed != nil else { return }
        if let flowShown { glassTiltFlowShown = flowShown }
        if let coverShown { glassTiltCoverShown = coverShown }
        if let isGlass { glassTiltIsGlass = isGlass }
        if let follow { glassTiltFollow = follow }
        _ = sceneActive
        glassTiltRefresh()
    }

    private func glassTiltRefresh() {
        guard let fixed = glassTiltFixed, let controller = glassTiltController else { return }
        let glassOn = glassTiltCoverShown && glassTiltIsGlass
        controller.glassTilt = glassOn && glassTiltFollow ? fixed : .zero
        FoldFlowTilt.shared.set(glassTiltFlowShown && glassTiltFollow ? fixed : .zero)
    }
}
