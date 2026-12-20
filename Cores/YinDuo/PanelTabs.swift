import CodaCore
import SwiftUI

// 搜索输入框与多平台扫码/QQ 登录面板（供 Agg* 聚合页与 LanLoginPage 共用）

struct GlassField: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.6))
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(.white.opacity(0.45)))
                .submitLabel(.search).onSubmit(onSubmit)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5)) }
            }
        }
        .padding(.horizontal, 16).frame(height: 46)
        .liquidGlass(Capsule(), interactive: true)
    }
}

/// 网易云 / QQ / 酷狗 / 波点 扫码登录（同汽水 QRLoginPane 的形状；出码 + 轮询全走核心桥接 YDPlatforms）。
struct PlatformQRPane: View {
    let platform: Platform
    @State private var image: UIImage?
    @State private var status = "正在获取二维码…"
    @State private var refresh = UUID()
    @State private var saved = false

    var body: some View {
        VStack(spacing: 12) {
            Text("用已登录的\(PlatformBrand.name(platform.rawValue)) App 扫码并确认").font(.footnote).foregroundStyle(.white.opacity(0.7))
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(.white)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(10)
                } else { ProgressView().tint(.black) }
            }
            .frame(width: 180, height: 180)
            Text(status).font(.footnote).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("刷新二维码") { refresh = UUID() }
                Button(saved ? "已存到相册" : "存到相册") {
                    if let image { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil); saved = true }
                }
                .disabled(image == nil)
            }
            .buttonStyle(.bordered).font(.system(size: 13))
        }
        .frame(maxWidth: .infinity)
        .task(id: refresh) { await run() }
        .onDisappear { YDPlatforms.shared.cancelLogin() }
    }

    private func run() async {
        image = nil; saved = false; status = "正在获取二维码…"
        do {
            let qr = try await YDPlatforms.shared.startQRLogin(platform.rawValue)
            image = qr.image.flatMap(UIImage.init(data:)) ?? qr.payload.flatMap(QRLoginPane.qrImage)
            status = "等待扫码"
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2.5))
                switch try await YDPlatforms.shared.pollQRLogin(qr) {
                case .waiting: status = "等待扫码"
                case .scanned: status = "已扫码，请在手机上点确认"
                case .processing: status = "正在完成登录…"
                case .expired: status = "二维码过期了，点「刷新二维码」"; return
                case .loggedIn(let name): status = "登录成功：\(name)"; return
                }
            }
        } catch is CancellationError {
        } catch { status = "失败：\(error.localizedDescription)" }
    }
}

/// QQ 音乐登录：QQ / 微信 / QQ 音乐 App 三种扫码 + 手机号。全走桥接 YDQQLogin（上游 QQMusicAuth / QQMusicAdditionalLogin）。
/// 只有点「刷新二维码」或换渠道才重新出码；切去别的 App 回来、或这块收起再展开，都接着等同一张码。
struct QQLoginPane: View {
    /// YD_QQ_CHANNEL=qq|wechat|qqmusic|phone 调试时直接选中渠道。
    @State private var channel = YDQQChannel(rawValue: ProcessInfo.processInfo.environment["YD_QQ_CHANNEL"] ?? "") ?? .qq
    @State private var image: UIImage?
    @State private var status = "正在获取二维码…"
    @State private var failed = false
    @State private var refresh = UUID()
    /// 只有显式刷新 / 换渠道才为 true；首次展开时若桥接层还挂着同渠道没过期的码，就接着等它。
    @State private var fresh = false
    @State private var saved = false

    var body: some View {
        VStack(spacing: 12) {
            Picker("登录方式", selection: $channel) {
                ForEach(YDQQChannel.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).padding(.horizontal, 16)
            if channel == .phone {
                PhoneCodeLoginForm(hint: "用 QQ 音乐账号绑定的手机号登录（平台要求人机验证时请改用扫码）",
                                   send: { try await YDQQLogin.shared.sendPhoneCode(phone: $0) },
                                   login: { try await YDQQLogin.shared.phoneLogin(phone: $0, code: $1) })
                    .padding(.horizontal, 16)
            } else {
                Text(channel.scanHint).font(.footnote).foregroundStyle(.white.opacity(0.7))
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(.white)
                    if let image {
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(10)
                    } else { ProgressView().tint(.black) }
                }
                .frame(width: 180, height: 180)
                Text(status).font(.footnote).foregroundStyle(failed ? Color.red : .white.opacity(0.6)).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("刷新二维码") { newCode() }
                    Button(saved ? "已存到相册" : "存到相册") {
                        if let image { UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil); saved = true }
                    }
                    .disabled(image == nil)
                }
                .buttonStyle(.bordered).font(.system(size: 13))
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: refresh) { await run() }
        .onChange(of: channel) { _, _ in newCode() }
    }

    private func newCode() {
        fresh = true
        refresh = UUID()
    }

    private func run() async {
        guard channel != .phone else { YDQQLogin.shared.cancel(); return }
        let resume = !fresh && YDQQLogin.shared.canResume(channel)
        if !resume { image = nil; saved = false; status = "正在获取二维码…" }
        failed = false
        do {
            let name = try await YDQQLogin.shared.scanLogin(channel, fresh: !resume, onImage: { data in
                image = UIImage(data: data) ?? image
            }, onStatus: { status = $0 })
            status = "登录成功：\(name)"
        } catch is CancellationError {
        } catch {
            if Task.isCancelled { return }
            failed = true
            status = PhoneCodeLoginForm.describe(error)
        }
        fresh = false
    }
}
