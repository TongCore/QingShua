// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

struct SettingsScreen: View {
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router
    @State private var wifi = QualityPreference[cellular: false]
    @State private var cellular = QualityPreference[cellular: true]
    @State private var source = FeedSource.current
    @State private var cache: Int?
    @AppStorage(Appearance.key) private var appearance = 0
    @AppStorage("play.autonext") private var autoNext = false

    var body: some View {
        Form {
            Group {
                Section {
                    Picker("外观", selection: $appearance) { ForEach(Appearance.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                    NavigationLink("频道") { StreamSettings().page(.grouped) }
                    Toggle("自动连播", isOn: $autoNext).tint(.green)
                    Toggle("隐藏消息未读角标", isOn: Bindable(router).hidesBadge).tint(.green)
                }
                Section {
                    Picker("推荐来源", selection: $source) {
                        Text("App").tag(FeedSource.app)
                        Text("Web").tag(FeedSource.web)
                    }
                    .onChange(of: source) { _, s in
                        FeedSource.current = s
                        Resume.clear()
                        // 正在看的这条照常放，后面的换掉
                        Task { await router.recommended.renew() }
                    }
                } footer: {
                    Text("App 以竖屏短视频为主，不按账号推荐。\nWeb 登录后按账号推荐，横屏长视频较多。")
                }
                Section("清晰度") {
                    picker("Wi-Fi", $wifi) { QualityPreference[cellular: false] = $0 }
                    picker("蜂窝网络", $cellular) { QualityPreference[cellular: true] = $0 }
                }
                danmaku
                Section("存储") {
                    LabeledContent("缓存", value: cache.map { Int64($0).formatted(.byteCount(style: .file)) } ?? "–")
                    Button("清除缓存") {
                        Task {
                            await Task.detached { AweClient.clearCache() }.value
                            await measure()
                        }
                    }
                    .disabled((cache ?? 0) == 0)
                }
                Section {
                    Link(destination: URL(string: "https://github.com/xiaotong123520/QingShua/issues")!) {
                        HStack { Text("反馈"); Spacer(); Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                    }
                    .foregroundStyle(.primary).accessibilityHint("在 GitHub 上打开")
                    ShareFileButton(title: "导出诊断日志") { try await Diagnostics.export() }
                }
                Section {
                    VersionRow()
                    UpdateRow()
                    NavigationLink("使用说明") { GuideScreen().page() }
                    NavigationLink("开源许可") { LicensesScreen().page() }
                }
                if client.session == .signedIn {
                    Section {
                        SignOutButton()
                    }
                }
            }
            .listRowBackground(Color.card)
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await measure() }
    }

    @ViewBuilder private var danmaku: some View {
        @Bindable var s = DanmakuSettings.shared
        Section {
            Toggle("弹幕", isOn: $s.isOn.animation(.smooth)).tint(.green)
            if s.isOn { DanmakuOptions() }
        }
    }

    private func picker(_ title: String, _ value: Binding<Quality>, _ save: @escaping (Quality) -> Void) -> some View {
        Picker(title, selection: value) { ForEach(QualityPreference.choices, id: \.self) { Text($0.title).tag($0) } }
            .onChange(of: value.wrappedValue) { _, q in save(q) }
    }

    private func measure() async { cache = await Task.detached { AweClient.cacheBytes() }.value }
}

struct LicensesScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("轻刷 · QingShua").font(.title2.bold())
                    Text("轻刷基于 huami1314 的 Awe 修改，遵循 GNU 通用公共许可证第 3 版（GPL-3.0-only）。")
                    Link("查看轻刷源码", destination: URL(string: "https://github.com/xiaotong123520/QingShua")!)
                    Link("查看原项目 Awe", destination: URL(string: "https://github.com/huami1314/Awe")!)
                }
                Divider()
                document("NOTICE", title: "版权与第三方声明")
                Divider()
                document("LICENSE", title: "GNU 通用公共许可证第 3 版（英文原文）")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("开源许可")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func document(_ name: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let url = Bundle.main.url(forResource: name, withExtension: nil),
               let text = try? String(contentsOf: url, encoding: .utf8) {
                Text(verbatim: text).font(.footnote).textSelection(.enabled)
            } else {
                Link("在 GitHub 查看原文", destination: URL(string: "https://github.com/xiaotong123520/QingShua/blob/main/\(name)")!)
            }
        }
    }
}

/// 频道的顺序和开关
private struct StreamSettings: View {
    @Environment(Router.self) private var router
    var body: some View {
        @Bindable var order = StreamOrder.shared
        List {
            Section {
                ForEach($order.all, id: \.self, editActions: .move) { $s in
                    let isOn = order.shown.contains(s)
                    HStack(spacing: 14) {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Toggle(s == .nearby ? "同城" : s.title, isOn: Binding(get: { isOn }, set: { order.show(s, $0) })).tint(.green)
                    }
                        // 至少留一个
                        .disabled(isOn && order.shown.count == 1)
                }
            }
                .listRowBackground(Color.card)
        }
        .navigationTitle("频道")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: order.shown) { _, shown in if !shown.contains(router.stream) { router.stream = order.first } }
    }
}

/// 使用说明：当前功能与私信发送注意事项
struct GuideScreen: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                group("私信", [
                    "可以发送文字、图片，也可以把抖音视频分享给好友。",
                    "发送失败会显示具体原因，点红色感叹号可以重新发送。",
                    "显示「可能已发送」时不要重发，先确认对方有没有收到，避免重复。",
                    "备用通道走自己的服务器，登录后发送更稳；未登录时仍走原通道。",
                ])
                group("刷视频", [
                    "推荐、关注、同城、直播左右滑切换，频道顺序和开关在设置里改。",
                    "长按画面中间出轮盘，切清晰度、听抖音、保存、不感兴趣；长按两边加速。",
                    "自动连播：设置里打开后播完自动下一条，画中画里也会接下一条。",
                    "保存到相册：视频和图片都可以存。",
                    "不感兴趣：长按或工具里点，之后少推这类。",
                ])
                group("找内容", [
                    "搜索支持历史记录，点历史可以直接再搜。",
                    "收藏和分类在个人页，点赞、收藏、火花需登录抖音。",
                    "评论可以回复、发表情和配图。",
                ])
                group("其他", [
                    "听抖音：把视频流当歌单听，锁屏可切上下条。",
                    "有新版本时应用内会提醒，在设置里也能检测更新。",
                ])
            }
            .frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .navigationTitle("使用说明")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func group(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("·").foregroundStyle(.secondary)
                    Text(line)
                }
            }
        }
    }
}
