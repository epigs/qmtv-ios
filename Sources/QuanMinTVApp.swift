import SwiftUI

#if swift(>=6.0)
extension String: @retroactive Error {}
#else
extension String: Error {}
#endif
import AVFoundation
import UIKit

// ============================================================
// 全民电视 iOS 版
// 功能对标安卓版：全屏播放 / 点屏出菜单 / 切台 / 横竖屏切换 /
// 国内台按省份分组 / 支持粘贴 m3u 自定义源 / 退出
// ============================================================

// MARK: - 屏幕方向控制

final class OrientationManager {
    static let shared = OrientationManager()
    // 允许的方向，切换时改写
    var mask: UIInterfaceOrientationMask = .allButUpsideDown
    // 是否已手动锁定方向
    var locked: UIInterfaceOrientationMask? = nil
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return OrientationManager.shared.locked ?? .allButUpsideDown
    }
}

// MARK: - 数据模型

struct TVChannel: Codable, Identifiable {
    var n: String
    var u: [String]
    var ty: [String]?
    var logo: String?
    var num: Int?
    var gi: Int?

    var id: String { "\(num ?? 0)_\(n)" }
}

struct TVGroup: Codable, Identifiable {
    var name: String
    var channels: [TVChannel]
    var id: String { name }
}

struct TVPayload: Codable {
    var groups: [TVGroup]
}

// MARK: - 频道数据 / 自定义源

final class ChannelStore: ObservableObject {
    @Published var groups: [TVGroup] = []
    @Published var flat: [TVChannel] = []
    @Published var loadingCustom = false

    static let customKey = "custom_src"

    init() {
        loadAll()
    }

    func loadAll() {
        var result: [TVGroup] = []

        // 内置频道
        if let url = Bundle.main.url(forResource: "channels", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let payload = try? JSONDecoder().decode(TVPayload.self, from: data) {
            result.append(contentsOf: payload.groups)
        }

        // 自定义源（每条源单独成组）
        let saved = UserDefaults.standard.array(forKey: ChannelStore.customKey) as? [String] ?? []
        for entry in saved {
            // 存储格式：名称|||地址
            let parts = entry.components(separatedBy: "|||")
            let title = parts.count > 1 ? parts[0] : "自定义源"
            let addr = parts.count > 1 ? parts[1] : parts[0]
            if let cached = ChannelStore.cache(for: addr),
               let g = try? JSONDecoder().decode(TVGroup.self, from: cached) {
                result.append(TVGroup(name: title, channels: g.channels))
            }
        }

        // 重排编号
        var out: [TVGroup] = []
        var i = 1
        for (gi, g) in result.enumerated() {
            var chans: [TVChannel] = []
            for var c in g.channels where !c.u.isEmpty {
                c.num = i
                c.gi = gi
                i += 1
                chans.append(c)
            }
            if !chans.isEmpty {
                out.append(TVGroup(name: g.name, channels: chans))
            }
        }

        groups = out
        flat = out.flatMap { $0.channels }
    }

    // 缓存解析结果，避免每次启动都重新下载（用确定性哈希，跨启动一致）
    static func stableHash(_ s: String) -> String {
        var h: UInt64 = 5381
        for b in s.utf8 {
            h = (h &* 33) &+ UInt64(b)
        }
        return String(h, radix: 16)
    }

    static func cacheURL(_ addr: String) -> URL {
        let name = "src_" + stableHash(addr) + ".json"
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name)
    }

    static func cache(for addr: String) -> Data? {
        return try? Data(contentsOf: cacheURL(addr))
    }

    func addSource(title: String, addr: String, done: @escaping (Result<Int, String>) -> Void) {
        loadingCustom = true
        DispatchQueue.global(qos: .userInitiated).async {
            ChannelStore.fetchAndParse(addr) { result in
                DispatchQueue.main.async {
                    self.loadingCustom = false
                    switch result {
                    case .success(let group):
                        var saved = UserDefaults.standard.array(forKey: ChannelStore.customKey) as? [String] ?? []
                        let entry = "\(title)|||\(addr)"
                        // 同一地址覆盖旧条目
                        saved.removeAll { $0.hasSuffix("|||" + addr) }
                        saved.append(entry)
                        UserDefaults.standard.set(saved, forKey: ChannelStore.customKey)
                        if let data = try? JSONEncoder().encode(group) {
                            try? data.write(to: ChannelStore.cacheURL(addr))
                        }
                        self.loadAll()
                        done(.success(group.channels.count))
                    case .failure(let msg):
                        done(.failure(msg))
                    }
                }
            }
        }
    }

    func removeSource(at index: Int) {
        var saved = UserDefaults.standard.array(forKey: ChannelStore.customKey) as? [String] ?? []
        if index < saved.count {
            let entry = saved.remove(at: index)
            let parts = entry.components(separatedBy: "|||")
            let addr = parts.count > 1 ? parts[1] : parts[0]
            try? FileManager.default.removeItem(at: ChannelStore.cacheURL(addr))
            UserDefaults.standard.set(saved, forKey: ChannelStore.customKey)
            loadAll()
        }
    }

    var customEnties: [(title: String, addr: String)] {
        let saved = UserDefaults.standard.array(forKey: ChannelStore.customKey) as? [String] ?? []
        return saved.map {
            let p = $0.components(separatedBy: "|||")
            return (p.count > 1 ? p[0] : "自定义源", p.count > 1 ? p[1] : p[0])
        }
    }

    // 拉取并解析 m3u
    static func fetchAndParse(_ addr: String, done: @escaping (Result<TVGroup, String>) -> Void) {
        // 本地文件路径
        if addr.hasPrefix("/") || addr.hasPrefix("file:") {
            var path = addr
            if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
            if let text = try? String(contentsOfFile: path, encoding: .utf8) {
                done(parse(text: text, title: "自定义源"))
            } else {
                done(.failure("读不到本地文件"))
            }
            return
        }

        guard let url = URL(string: addr) else {
            done(.failure("地址格式不对"))
            return
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15",
                     forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err = err {
                done(.failure(err.localizedDescription))
                return
            }
            guard let data = data else {
                done(.failure("没有返回内容"))
                return
            }
            var text = String(data: data, encoding: .utf8)
            if text == nil || text!.contains("\u{FFFD}") {
                text = String(data: data, encoding: .init(rawValue: 0x80000632)) // GB18030
            }
            guard let body = text, body.contains("#EXT") || body.contains("http") else {
                done(.failure("内容不是 m3u 播放列表"))
                return
            }
            done(parse(text: body, title: "自定义源"))
        }.resume()
    }

    static func parse(text: String, title: String) -> Result<TVGroup, String> {
        var chans: [TVChannel] = []
        var pendingName: String?
        let lines = text.components(separatedBy: .newlines)

        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTINF") {
                // 名字取最后一个逗号后面的部分
                if let commaRange = line.range(of: ",", options: .backwards) {
                    pendingName = String(line[commaRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                }
                if (pendingName ?? "").isEmpty,
                   let r = line.range(of: "tvg-name=\"") {
                    let rest = line[r.upperBound...]
                    if let q = rest.firstIndex(of: "\"") {
                        pendingName = String(rest[..<q])
                    }
                }
            } else if line.hasPrefix("#") {
                continue
            } else if line.hasPrefix("http") || line.hasPrefix("rtmp") || line.hasPrefix("rtsp") {
                let name = (pendingName?.isEmpty == false) ? pendingName! : "频道 \(chans.count + 1)"
                if let idx = chans.firstIndex(where: { $0.n == name }) {
                    chans[idx].u.append(line)
                } else {
                    chans.append(TVChannel(n: name, u: [line], ty: ["h"], logo: nil, num: nil, gi: nil))
                }
                pendingName = nil
            }
        }

        if chans.isEmpty {
            return .failure("没解析出频道，检查一下是不是 m3u 格式")
        }
        return .success(TVGroup(name: title, channels: chans))
    }
}

// MARK: - 播放引擎

final class PlayerEngine: ObservableObject {
    let player = AVPlayer()
    @Published var statusText = ""
    @Published var isPlaying = false

    private var currentURLs: [String] = []
    private var urlIndex = 0
    private var failObserver: NSObjectProtocol?

    init() {
        player.actionAtItemEnd = .none
        // 播放失败时自动换备用线路
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil, queue: .main) { [weak self] _ in
            self?.switchToBackup()
        }
    }

    deinit {
        if let o = failObserver { NotificationCenter.default.removeObserver(o) }
    }

    func play(urls: [String], startAt: Int = 0) {
        currentURLs = urls
        urlIndex = max(0, min(startAt, max(0, urls.count - 1)))
        load()
    }

    private func load() {
        guard currentURLs.indices.contains(urlIndex) else {
            statusText = "没有可用线路"
            return
        }
        let s = currentURLs[urlIndex]
        guard let url = URL(string: s) else {
            switchToBackup()
            return
        }
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        player.play()
        isPlaying = true
        statusText = currentURLs.count > 1 ? "线路 \(urlIndex + 1)/\(currentURLs.count)" : ""

        // 观察 item 状态，失败就切备用
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemNewErrorLogEntry,
            object: item, queue: .main) { [weak self] _ in
            self?.switchToBackup()
        }
    }

    private func switchToBackup() {
        guard urlIndex + 1 < currentURLs.count else {
            statusText = "线路都连不上，换台试试"
            return
        }
        urlIndex += 1
        load()
    }

    func togglePause() {
        if player.timeControlStatus == .playing {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            isPlaying = true
        }
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
    }
}

// MARK: - 视频显示层

final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.backgroundColor = .black
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        return v
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

// MARK: - 主界面

struct PlayerScreen: View {
    @StateObject private var store = ChannelStore()
    @StateObject private var engine = PlayerEngine()

    @State private var currentIndex = 0
    @State private var showPanel = true
    @State private var showList = false
    @State private var showAddSource = false
    @State private var sourceName = ""
    @State private var sourceURL = ""
    @State private var toast = ""
    @State private var landscapeLocked: UIInterfaceOrientationMask? = nil

    private var current: TVChannel? {
        guard store.flat.indices.contains(currentIndex) else { return nil }
        return store.flat[currentIndex]
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                Color.black.ignoresSafeArea()
                VideoSurface(player: engine.player)
                    .ignoresSafeArea()

                // 点屏幕弹菜单
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.18)) {
                            showPanel.toggle()
                        }
                    }

                if showPanel {
                    panel(isLandscape: isLandscape, size: geo.size)
                }

                if showList {
                    channelListPanel(size: geo.size)
                }

                if !toast.isEmpty {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.system(size: 14))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Color.black.opacity(0.78))
                            .cornerRadius(8)
                            .foregroundColor(.white)
                        Spacer().frame(height: 120)
                    }
                }
            }
        }
        .onAppear {
            restoreLast()
        }
        .onDisappear {
            engine.stop()
        }
        .sheet(isPresented: $showAddSource) {
            addSourceSheet
        }
    }

    // ---- 底部控制条 + 顶部台标
    @ViewBuilder
    private func panel(isLandscape: Bool, size: CGSize) -> some View {
        VStack {
            HStack(spacing: 10) {
                Text(current.map { "\($0.num ?? 0)" } ?? "--")
                    .font(.system(size: 13, weight: .bold))
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Color.orange.opacity(0.9))
                    .cornerRadius(4)
                    .foregroundColor(.black)
                Text(current?.n ?? "没有频道")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                if !engine.statusText.isEmpty {
                    Text(engine.statusText)
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, isLandscape ? 12 : 44)

            Spacer()

            HStack(spacing: 8) {
                ctlButton("上一台") { step(-1) }
                ctlButton("下一台") { step(1) }
                ctlButton("频道") { withAnimation { showList = true } }
                ctlButton(engine.isPlaying ? "暂停" : "播放") { engine.togglePause() }
                ctlButton(landscapeLocked == nil ? "方向" : (landscapeLocked == .portrait ? "竖屏" : "横屏")) {
                    toggleOrientation(isLandscape: isLandscape)
                }
                ctlButton("加源") { showAddSource = true }
                ctlButton("退出") { exitApp() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .padding(.bottom, isLandscape ? 8 : 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(gradient: Gradient(colors: [
                Color.black.opacity(0.75), Color.clear, Color.black.opacity(0.85)
            ]), startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
        .transition(.opacity)
    }

    private func ctlButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.8)
                )
                .cornerRadius(8)
        }
        .buttonStyle(.plain)
    }

    // ---- 频道列表
    @ViewBuilder
    private func channelListPanel(size: CGSize) -> some View {
        HStack(spacing: 0) {
            Spacer()
            VStack(spacing: 0) {
                HStack {
                    Text("频道").font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                    Spacer()
                    Button(action: { withAnimation { showList = false } }) {
                        Text("关闭").font(.system(size: 13)).foregroundColor(.orange)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)

                Divider().background(Color.white.opacity(0.12))

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(store.groups) { g in
                            Section(header:
                                HStack {
                                    Text(g.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.orange)
                                    Spacer()
                                    Text("\(g.channels.count)")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                                .padding(.horizontal, 14).padding(.vertical, 6)
                                .background(Color.black.opacity(0.94))
                            ) {
                                ForEach(g.channels) { c in
                                    Button(action: { select(c) }) {
                                        HStack(spacing: 8) {
                                            Text("\(c.num ?? 0)")
                                                .font(.system(size: 11).monospacedDigit())
                                                .foregroundColor(.gray)
                                                .frame(width: 32, alignment: .trailing)
                                            Text(c.n)
                                                .font(.system(size: 14))
                                                .foregroundColor(c.id == current?.id ? .orange : .white)
                                            Spacer()
                                            if c.u.count > 1 {
                                                Text("\(c.u.count)线")
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.gray)
                                            }
                                        }
                                        .padding(.horizontal, 14).padding(.vertical, 7)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .frame(width: min(340, size.width * 0.82))
            .background(Color(red: 0.05, green: 0.05, blue: 0.07).opacity(0.98))
            .ignoresSafeArea()
        }
        .transition(.move(edge: .trailing))
    }

    // ---- 加源
    private var addSourceSheet: some View {
        NavigationView {
            Form {
                Section(header: Text("源名称")) {
                    TextField("例如：我的源", text: $sourceName)
                }
                Section(header: Text("m3u 链接"), footer: Text("支持 http(s) 链接，或 /sdcard 这类本地文件路径。同一链接重复添加会覆盖旧记录。")) {
                    TextField("https://example.com/list.m3u", text: $sourceURL)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                }
                Section {
                    Button(store.loadingCustom ? "正在下载…" : "添加并解析") {
                        addSource()
                    }
                    .disabled(store.loadingCustom || sourceURL.isEmpty)
                }
                if !store.customEnties.isEmpty {
                    Section(header: Text("已添加")) {
                        ForEach(Array(store.customEnties.enumerated()), id: \.offset) { idx, item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.system(size: 14))
                                    Text(item.addr).font(.system(size: 11)).foregroundColor(.gray).lineLimit(1)
                                }
                                Spacer()
                                Button("删除") {
                                    store.removeSource(at: idx)
                                    toastShow("已删除")
                                }
                                .foregroundColor(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("自定义源")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showAddSource = false }
                }
            }
        }
    }

    // ---- 操作
    private func restoreLast() {
        let saved = UserDefaults.standard.integer(forKey: "last_num")
        if saved > 0, let idx = store.flat.firstIndex(where: { $0.num == saved }) {
            currentIndex = idx
        }
        playCurrent()
    }

    private func select(_ c: TVChannel) {
        if let idx = store.flat.firstIndex(where: { $0.id == c.id }) {
            currentIndex = idx
            playCurrent()
            withAnimation { showList = false }
        }
    }

    private func step(_ delta: Int) {
        guard !store.flat.isEmpty else { return }
        var i = currentIndex + delta
        if i < 0 { i = store.flat.count - 1 }
        if i >= store.flat.count { i = 0 }
        currentIndex = i
        playCurrent()
    }

    private func playCurrent() {
        guard let c = current, !c.u.isEmpty else { return }
        UserDefaults.standard.set(c.num ?? 0, forKey: "last_num")
        engine.play(urls: c.u)
    }

    private func addSource() {
        let title = sourceName.isEmpty ? "自定义源" : sourceName
        store.addSource(title: title, addr: sourceURL) { result in
            switch result {
            case .success(let n):
                toastShow("已添加 \(n) 个频道")
                sourceName = ""
                sourceURL = ""
            case .failure(let msg):
                toastShow("添加失败：\(msg)")
            }
        }
    }

    private func toastShow(_ s: String) {
        toast = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if toast == s { toast = "" }
        }
    }

    private func toggleOrientation(isLandscape: Bool) {
        let target: UIInterfaceOrientationMask = isLandscape ? .portrait : .landscapeRight
        OrientationManager.shared.locked = target
        landscapeLocked = target

        if #available(iOS 16.0, *) {
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: target))
            }
        } else {
            let raw = target == .portrait
                ? UIInterfaceOrientation.portrait.rawValue
                : UIInterfaceOrientation.landscapeRight.rawValue
            UIDevice.current.setValue(raw, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }

    private func exitApp() {
        engine.stop()
        exit(0)
    }
}

// MARK: - App 入口

@main
struct QuanMinTVApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            PlayerScreen()
                .statusBar(hidden: true)
                .preferredColorScheme(.dark)
                .ignoresSafeArea()
        }
    }
}
