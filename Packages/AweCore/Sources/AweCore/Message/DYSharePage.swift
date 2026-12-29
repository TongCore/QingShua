// SPDX-License-Identifier: GPL-3.0-only
// 把作品分享给好友：在看不见的作品页里用官方分享框发送，以官方回执为准。
import Foundation
import WebKit

@MainActor
enum DYSharePage {
    private static let page: DYHiddenPage = {
        let page = DYHiddenPage(tag: "share", scripts: [DYWebScripts.shareBridge], idleSeconds: 600)
        page.configure = { config in
            guard tunnelMode, !useFullPage else { return }
            let controller = config.userContentController
            let rules = #"[{"trigger":{"url-filter":".*","resource-type":["media","font"]},"action":{"type":"block"}},{"trigger":{"url-filter":".*","if-domain":["*douyinpic.com"],"resource-type":["image"]},"action":{"type":"block"}},{"trigger":{"url-filter":".*","if-domain":["*douyinvod.com","v5-dy-ov-experiment.zjcdn.com"],"resource-type":["raw"]},"action":{"type":"block"}}]"#
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "awe-share-lean-2", encodedContentRuleList: rules) { [weak controller] list, _ in
                guard let controller else { return }
                if let list { controller.add(list) }
                DYLiveModel.log("DDFORWARD lean_rules=\(list != nil)")
            }
        }
        return page
    }()

    // 预热交给发送任务时保持正常调度，回执结束后恢复 WebKit 默认策略。
    private static var tunnelMode = false
    private static var useFullPage = false
    private static var idlePolicy: WKPreferences.InactiveSchedulingPolicy?
    private static func open(_ url: URL) -> WKWebView? {
        let tunnel = DYNetPath.shared.usesTunnel
        DYLiveModel.log("DDFORWARD tunnel=\(tunnel) stage=\(busy ? "send" : "warm")")
        // 资源规则随分享页创建，仅在提交前切换，避免影响已发出的请求。
        if tunnel != tunnelMode {
            page.close()
            idlePolicy = nil
            tunnelMode = tunnel
        }
        guard let web = page.open(url) else { return nil }
        guard tunnel else { return web }
        let preferences = web.configuration.preferences
        if idlePolicy == nil { idlePolicy = preferences.inactiveSchedulingPolicy }
        preferences.inactiveSchedulingPolicy = .none
        return web
    }

    private static func rest() {
        if let idlePolicy { page.web?.configuration.preferences.inactiveSchedulingPolicy = idlePolicy }
        idlePolicy = nil
        page.rest()
    }

    /// 结果没确认的不许再发，免得对方收到两遍
    private static var unconfirmed = Set<String>()
    private(set) static var busy = false

    // 打开工具栏并不一定会发送，预热只短暂让路。正式发送持续到回执或超时。
    private static var warmUntil = Date.distantPast
    static var prioritizingTunnelShare: Bool {
        tunnelMode && (busy || (warmingURL != nil && Date() < warmUntil))
    }
    static var deferPreload: Bool { busy || prioritizingTunnelShare }

    private static var warming: Task<Void, Never>?
    private static var warmingURL: URL?

    static func blocksRetry(_ url: URL, recipient: String) -> Bool {
        unconfirmed.contains(url.lastPathComponent + "|" + recipient)
    }

    static func reset() { warming?.cancel(); warming = nil; warmingURL = nil; page.close(); useFullPage = false; unconfirmed = [] }

    /// 预加载：工具条一开就先把作品页和分享框备好，点发送不用现等
    static func prewarm(_ url: URL) {
        guard !busy, warmingURL != url || tunnelMode != DYNetPath.shared.usesTunnel, let web = open(url) else { return }
        warming?.cancel()
        warmingURL = url
        warmUntil = Date().addingTimeInterval(8)
        warming = Task {
            try? await ready(web, url: url, work: url.lastPathComponent)
            guard !Task.isCancelled else { return }
            warmingURL = nil
            rest()
        }
    }

    static func send(_ url: URL, to conversation: Conversation, note: String) async throws {
        let recipient = conversation.recipient
        let work = url.lastPathComponent, once = work + "|" + recipient
        guard !unconfirmed.contains(once) else { throw AweError.failed("可能已发送，请先去对方会话确认") }
        guard !busy else { throw AweError.failed("正在发送，请稍候") }
        busy = true
        warming?.cancel()
        warmingURL = nil
        defer { busy = false; rest() }
        let started = Date()
        guard var web = open(url) else { throw AweError.failed("无法打开官方作品页") }
        do {
            try await ready(web, url: url, work: work, recipient: recipient, refreshStale: true)
        } catch let stale as StalePanel {
            // 列表已加载却缺少目标时才启动聊天页。切换期间作品页仍可能补齐联系人。
            if !stale.skipChat {
                let prepared = await DYChatPage.prepare(conversation: conversation.id,
                                                        peer: conversation.isGroup ? nil : conversation.peerUID)
                guard page.web === web else { throw AweError.failed("分享页已关闭") }
                if prepared == .notSent("login-expired") { throw AweError.needsLogin }
                DYLiveModel.log("DDFORWARD prepare=\(prepared) elapsed_ms=\(Int(Date().timeIntervalSince(started) * 1000))")
            }
            let status = try? await web.callAsyncJavaScript(
                "return window.__ddNativeForward?.status(expected, recipient);",
                arguments: ["expected": work, "recipient": recipient], contentWorld: .page
            ) as? String
            guard page.web === web else { throw AweError.failed("分享页已关闭") }
            if status != "ready" {
                page.close()
                // 提交前恢复旧版完整页面，避免精简规则影响分享框初始化。
                useFullPage = true
                defer { useFullPage = false }
                guard let fresh = open(url) else { throw AweError.failed("无法重新打开官方作品页") }
                web = fresh
                do {
                    try await ready(web, url: url, work: work, recipient: recipient,
                                    retryMissingEntry: tunnelMode && stale.missingEntry)
                } catch is MissingEntry {
                    // 完整页也没有入口时，把剩余等待时间留给精简页。尚未调用 send。
                    try Task.checkCancellation()
                    guard page.web === web else { throw AweError.failed("分享页已关闭") }
                    DYLiveModel.log("DDFORWARD recover=no-entry-full retry=lean")
                    page.close()
                    useFullPage = false
                    guard let retry = open(url) else { throw AweError.failed("无法重新打开官方作品页") }
                    web = retry
                    try await ready(web, url: url, work: work, recipient: recipient, finalAttempt: true)
                }
            }
        }
        guard page.web === web else { throw AweError.failed("分享页已关闭") }
        try Task.checkCancellation()
        let t0 = Date()
        DYLiveModel.log("DDFORWARD panel_ms=\(Int(t0.timeIntervalSince(started) * 1000))")
        let token = UUID().uuidString
        let generation = AweClient.shared.generation
        let since = UInt64(t0.timeIntervalSince1970 * 1000)
        // 不阻塞快速回执。附言仍需官方回调，视频存在不能证明附言成功。
        var historyMatched = false
        let verification = Task { @MainActor [web] in
            guard note.isEmpty else { return }
            let im = DYNativeIM.shared
            for (attempt, delay) in [6, 8, 9].enumerated() {
                let prefix = "DDFORWARD verify=\(attempt + 1)"
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard !Task.isCancelled, page.web === web, generation == AweClient.shared.generation else { return }
                guard let c = try? await im.conversation(conversation.id), c.id == conversation.id,
                      !Task.isCancelled, generation == AweClient.shared.generation,
                      (c.type == 2) == conversation.isGroup else { DYLiveModel.log(prefix + " conversation-unavailable"); continue }
                let peer: UInt64? = conversation.isGroup ? nil : (UInt64(conversation.peerUID) ?? 0)
                if let peer, peer == 0 || (c.peerUID > 0 && c.peerUID != peer) { DYLiveModel.log(prefix + " peer-mismatch"); return }
                guard let rows = try? await im.recentMessages(c, limit: 15) else { DYLiveModel.log(prefix + " query-failed"); continue }
                guard !Task.isCancelled, page.web === web, generation == AweClient.shared.generation else { return }
                let me = im.selfUID
                guard rows.contains(where: { $0.confirmsForward(work: work, since: since, me: me,
                                                               peer: peer, previous: conversation.lastID) }) else {
                    let mine = rows.filter { me > 0 && $0.sender == me }
                    let fresh = mine.filter { $0.createdMS >= since && $0.id != conversation.lastID }
                    let cards = fresh.compactMap(\.forwardedVideoID)
                    DYLiveModel.log(prefix + " rows=\(rows.count) knownSelf=\(me > 0) mine=\(mine.count) fresh=\(fresh.count) cards=\(cards.count) sameWork=\(cards.contains(work))")
                    continue
                }
                historyMatched = true
                let accepted = try? await web.callAsyncJavaScript("return window.__ddNativeForward?.confirmHistory(token);",
                                                                  arguments: ["token": token], contentWorld: .page) as? Bool
                DYLiveModel.log(prefix + " matched bridge=\(accepted == true)")
                return
            }
        }
        var source = "bridge"
        var state = "unconfirmed"
        if let raw = try? await web.callAsyncJavaScript("return JSON.stringify(await window.__ddNativeForward.send(expected, recipient, note, token));",
                                                        arguments: ["expected": work, "recipient": recipient, "note": note, "token": token], contentWorld: .page) as? String,
           let o = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String] {
            DYLiveModel.log("DDFORWARD lookup_ms=\(o["lookup_ms"] ?? "-") video_ms=\(o["elapsed_ms"] ?? "-") note_ms=\(o["note_ms"] ?? "-")")
            source = o["source"] ?? "unknown"
            state = o["state"] == "sent" && source != "callback" && !(source == "history" && historyMatched && note.isEmpty && generation == AweClient.shared.generation) ? "unconfirmed" : o["state"] ?? "unconfirmed"
        }
        verification.cancel()
        // 网页未接收核验结果时保留原生证据。明确拒绝、附言和切换账号均不覆盖。
        if state == "unconfirmed", historyMatched, note.isEmpty, generation == AweClient.shared.generation,
           !Task.isCancelled {
            state = "sent"
            source = "native-history"
        }
        // 分享框发完和网页发私信一样会换 sessionid，作废原生 cookie，免得接着轮询用旧的被判 session 异常
        DYNativeCookies.invalidate()
        DYLiveModel.log("DDFORWARD send=\(state) source=\(source) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        if ["unconfirmed", "note-rejected", "note-unconfirmed"].contains(state) { unconfirmed.insert(once) }
        if (source == "timeout" || source == "native-history"), page.web === web { page.close() }
        switch state {
        case "sent": return
        case "note-unavailable": throw AweError.failed("暂时无法附带留言")
        case "note-rejected": throw AweError.failed("视频已发送，留言发送失败")
        case "note-unconfirmed": throw AweError.failed("视频已发送，留言可能未送达")
        case "rejected": throw AweError.failed("官方分享框返回发送失败")
        case "missing-recipient": throw AweError.failed("分享失败：分享框里找不到对方，可能不在最近联系人里")
        case "login": throw AweError.needsLogin
        case "no-store", "no-list", "no-confirm", "not-ready": throw AweError.failed("分享失败：分享框没加载出来，请稍后重试")
        case "wrong-work": throw AweError.failed("分享失败：分享页打开的不是当前视频，请重试")
        case "empty": throw AweError.failed("分享失败：分享框里没有联系人")
        default: throw AweError.failed("可能已发送，请先去对方会话确认")
        }
    }

    private struct StalePanel: Error { let skipChat: Bool; let missingEntry: Bool }
    private struct MissingEntry: Error {}

    private static let reasons = [
        "no-entry": "作品页未找到分享入口",
        "loading": "官方分享框未打开",
        "no-store": "分享框未加载作品信息",
        "no-list": "分享框未加载联系人列表",
        "no-confirm": "官方分享框发送按钮未就绪",
        "empty": "分享框联系人列表为空",
        "wrong-work": "分享框作品与当前视频不符",
        "missing-recipient": "官方分享框联系人中找不到对方",
        "bridge": "无法读取官方分享框"
    ]

    /// 等分享框里的联系人出来
    private static func ready(_ web: WKWebView, url: URL, work: String, recipient: String = "", refreshStale: Bool = false,
                              retryMissingEntry: Bool = false, finalAttempt: Bool = false) async throws {
        var asked = false
        var lastState = "作品页未就绪"
        var staleSince: Date?
        var previous = ""
        let started = Date()
        var round = 0
        while Date().timeIntervalSince(started) < (finalAttempt ? 15 : 40) {
            round += 1
            try Task.checkCancellation()
            if page.failed || page.web !== web { throw AweError.failed("分享失败：网络连接失败") }
            if web.url?.lastPathComponent == work {
                var state = "bridge"
                // 同一次跨进程调用检查面板、作品和收件人。脚本异常时沿用原检查。
                if tunnelMode, let result = try? await web.callAsyncJavaScript(
                    "const panel = JSON.parse(" + DYWebScripts.openSharePanel + ").state; return panel === 'ready' ? window.__ddNativeForward.status(expected, recipient) : panel;",
                    arguments: ["expected": work, "recipient": recipient], contentWorld: .page
                ) as? String {
                    state = result
                } else if let raw = try? await web.evaluateJavaScript(DYWebScripts.openSharePanel) as? String,
                   let panel = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String])?["state"] {
                    state = panel
                    if panel == "ready" {
                        state = (try? await web.callAsyncJavaScript(
                            "return window.__ddNativeForward.status(expected, recipient);",
                            arguments: ["expected": work, "recipient": recipient], contentWorld: .page
                        ) as? String) ?? "bridge"
                    }
                }
                try Task.checkCancellation()
                if state == "login" { throw AweError.needsLogin }
                if state == "ready" { return }
                lastState = reasons[state] ?? "官方分享框未就绪"
                if previous != state {
                    staleSince = nil
                    previous = state
                    if !recipient.isEmpty { DYLiveModel.log("DDFORWARD panel_state=\(state) round=\(round)") }
                }
                // 弱网下作品页可能一直没有入口。仅在提交前允许重建。
                let noEntry = state == "no-entry" && !recipient.isEmpty
                let stuck = !recipient.isEmpty && ["loading", "no-entry", "no-confirm", "no-store", "no-list", "bridge"].contains(state)
                let stale = stuck || ["missing-recipient", "empty", "wrong-work"].contains(state)
                staleSince = stale ? (staleSince ?? Date()) : nil
                if let staleSince {
                    let duration = Date().timeIntervalSince(staleSince)
                    if refreshStale && duration >= (stuck ? 10 : 1.5) {
                        DYLiveModel.log("DDFORWARD recover=\(state)")
                        throw StalePanel(skipChat: stuck || state == "wrong-work", missingEntry: noEntry)
                    }
                    if retryMissingEntry && noEntry && duration >= 9 { throw MissingEntry() }
                    if duration >= (noEntry ? (finalAttempt ? 11 : 20) : 12) { break }
                }
                if !recipient.isEmpty, round % 10 == 9, !asked, await page.isCaptcha() {
                    asked = true
                    let ok = await DYCaptchaPage.run(url: url, reason: "分享给好友") {
                        web.reload()
                        try? await Task.sleep(for: .seconds(3))
                        return await !page.isCaptcha()
                    }
                    if !ok { throw AweError.failed("请先完成安全验证") }
                }
            }
            // 隧道下仅在前 3 秒加快检查，持续等待仍按原频率。
            let fast = tunnelMode && Date().timeIntervalSince(started) < 3
            try await Task.sleep(for: .milliseconds(round < 5 ? 100 : (fast ? 150 : 250)))
        }
        if !recipient.isEmpty && page.web === web { page.close() }
        throw AweError.failed(lastState + "，等待超时")
    }
}
