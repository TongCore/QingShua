// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 看视频时角上那颗按钮里的工具：搜索，和这条作品的播放设置
struct WatchTools: View {
    let model: FeedModel
    /// 四条主要的流：没有返回键，回首页和「我」放在这里
    let isMain: Bool
    let press: ToolPress
    let namesOnRight: Bool
    let room: CGFloat
    let opensUp: Bool
    @Binding var isOpen: Bool
    let onShow: (Bool) -> Void
    @State private var shares = false
    @Environment(AweClient.self) private var client
    @Environment(Router.self) private var router

    var body: some View {
        ToolStrip(items: items, press: press, namesOnRight: namesOnRight, room: room, opensUp: opensUp, isOpen: $isOpen, onShow: onShow)
            .background { if let post = model.current { Color.clear.sheet(isPresented: $shares) { ShareSheet(post: post) } } }
    }

    private var items: [ToolItem] {
        let search = ToolItem(title: "搜索", symbol: "magnifyingglass", action: .run { router.open(.search) })
        let home = ToolItem(title: "首页", symbol: "square.grid.2x2", action: .run(router.back))
        let settings = ToolItem(title: "设置", symbol: "gearshape", action: .run { router.open(.settings) })
        let me = ToolItem(title: "我", symbol: "person", action: .run { router.open(.me) })
        // 数据流没有下拉刷新，换一批放这里
        let refresh = ToolItem(title: "刷新", symbol: "arrow.clockwise", action: .run { Task { await model.reload() } })
        let head = isMain ? [refresh, home, me, search] : [search]
        guard let post = model.current, post.live == nil else { return head + [settings] }

        let tools = PostTools(post: post, model: model, client: client, router: router)
        if post.isGallery {
            return head + [
                    ToolItem(title: "保存", symbol: "square.and.arrow.down", action: .run(tools.save)),
                    ToolItem(title: "不感兴趣", symbol: "hand.thumbsdown", action: .run(tools.dislike)), settings]
        }
        // 按原版：听抖音、倍速、清晰度、不感兴趣在长按轮盘里，保存也可从工具条直接使用；
        // 轻刷的分享留在右侧竖条，图标样式和竖条里其他图标一致
        let share = ToolItem(title: "分享", symbol: "arrowshape.turn.up.right", action: .run {
            Inbox.shared.prewarmShare(post)
            shares = true
        })
        let save = ToolItem(title: "保存", symbol: "square.and.arrow.down", action: .run(tools.save))
        return head + [share, save, settings]
    }
}

/// 对一条作品能做的事，工具条和面板里的「更多」共用
@MainActor
struct PostTools {
    let post: Post
    let model: FeedModel
    let client: AweClient
    let router: Router

    /// 长按锁定的速度不一定在这几档里，也要列出来
    var rates: [Float] { Set([0.5, 0.75, 1, 1.25, 1.5, 2, 3, model.pool.rate]).sorted() }

    private static var saving = Set<String>()

    func save() {
        guard Self.saving.insert(post.id).inserted else { router.say("正在保存，请稍候"); return }
        router.say("正在保存")
        Task {
            defer { Self.saving.remove(post.id) }
            do {
                try await PhotoSaver.save(post) { percent in
                    router.say(percent == 100 ? "正在写入相册" : "正在下载 \(percent)%")
                }
                router.say("已保存到相册")
            } catch { router.handle(error) }
        }
    }

    func dislike() {
        guard client.session == .signedIn else { router.showsLogin = true; return }
        model.remove(post)
        Task { do { try await client.notInterested(post); router.say("将减少推荐此类内容") } catch { router.handle(error) } }
    }
}
