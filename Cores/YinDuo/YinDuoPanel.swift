import CodaCore
import SwiftUI

// 音多核心的面板主页（聚合版 Agg* 页 + 通用歌曲行）。

struct YinDuoPanelContent: View {
    @ObservedObject var player: SongPlayer
    let onClose: () -> Void
    let onPalette: () -> Void
    @AppStorage("panelTab") private var tab: PanelTab = .today
    /// 长按菜单「去歌手页 / 去专辑页」：切到歌手 Tab，AggArtistPage 接走路由。
    @ObservedObject private var songMenu = AggMenuRoute.shared

    var body: some View {
        VStack(spacing: 0) {
            aggregateBody
            // Tab 条放在下面：手指在面板底部，点 Tab 不用够到最上面
            TabStrip(tab: $tab).frame(maxWidth: 440).frame(maxWidth: .infinity).padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 6)
        }
        .scrollIndicators(.hidden)
        .onAppear { if let t = AggDebug.tab { tab = t }; if songMenu.pending != nil { tab = .artist } }
        .onChange(of: songMenu.pending) { _, r in if r != nil { withAnimation(.snappy) { tab = .artist } } }
    }

    private var aggregateBody: some View {
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .today: AggTodayPage(player: player, played: onClose)
                case .search: AggSearchPage(player: player, played: onClose)
                case .artist: AggArtistPage(player: player, played: onClose)
                case .mine: AggMinePage(player: player, played: onClose)
                case .settings: AggSettingsPage(onOpen: onPalette)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
        }
    }
}

/// 平台色点：网易云红、QQ 绿、酷狗蓝、汽水青、波点黄。
enum Platform: String, CaseIterable {
    case netease, qq, kugou, qishui, bodian
    var name: String { ["netease": "网易云", "qq": "QQ", "kugou": "酷狗", "qishui": "汽水", "bodian": "波点"][rawValue]! }
    var color: Color {
        switch self {
        case .netease: .red
        case .qq: .green
        case .kugou: .blue
        case .qishui: .cyan
        case .bodian: .yellow
        }
    }
    /// 跟真实登录态走：汽水看 YDQishui，其余四家看核心账号表。
    @MainActor var connected: Bool { self == .qishui ? YDQishui.shared.isLoggedIn : YDPlatforms.shared.isLoggedIn(rawValue) }
}


struct PlatformDots: View {
    var lit: [Platform]
    var size: CGFloat = 7
    var body: some View {
        HStack(spacing: 4) {
            ForEach(lit, id: \.self) { p in Circle().fill(p.color).frame(width: size, height: size) }
        }
    }
}

struct SongRow: View {
    let song: YDSong
    var index: Int?
    var playing = false
    @ObservedObject private var offline = YDAggOffline.shared   // 置灰 / 改用（探测定论后由 settle 发布，不盯整张探测表）
    var body: some View {
        let state = offline.state(song)
        HStack(spacing: 12) {
            if let index {
                Text("\(index + 1)").font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.45)).frame(width: 22)
            }
            CoverThumb(url: song.coverURL, size: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(playing ? .cyan : .white)
                Text(song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                AggOfflineNote(state: state)
                DownloadNoteLine(song: song)
            }
            Spacer(minLength: 6)
            if playing { Image(systemName: "waveform").foregroundStyle(.cyan).symbolEffect(.variableColor.iterative) }
            DownloadBadge(song: song)
            PlatformDots(lit: [Platform(rawValue: song.provider) ?? .qishui])
        }
        .padding(.vertical, 6)
        .opacity(state.isGrey ? 0.4 : 1)
        .contentShape(Rectangle())
        .onAppear { offline.resolve(song) }
        // 长按菜单统一由 songRowMenu 提供（含「下载 / 删除下载」），这里不再单独挂 contextMenu，避免内层菜单盖住外层
    }
}

/// 本家已退出的歌：行上一行小字（「汽水未登录」/「改用QQ」/「汽水未登录，别家没有这首」）。
struct AggOfflineNote: View {
    let state: YDAggRowState
    var body: some View {
        if let note = state.note {
            HStack(spacing: 4) {
                Image(systemName: state.isGrey ? "person.crop.circle.badge.xmark" : state.isLocalOnly ? "arrow.down.circle" : "arrow.triangle.swap")
                Text(note).lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(state.isGrey ? Color.orange : state.isLocalOnly ? Color.white.opacity(0.5) : Color.cyan.opacity(0.85))
            .accessibilityIdentifier("aggOfflineNote")
        }
    }
}
