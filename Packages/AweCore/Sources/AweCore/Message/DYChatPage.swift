// SPDX-License-Identifier: GPL-3.0-only
// 发私信：抖音只认从官方网页输入框发出去的消息，用接口直接发会被判异常、把登录作废。
// 所以在看不见的 /chat 网页里切到那条会话，把内容写进官方输入框，再点官方的发送。只发一次，绝不自动重发。
import Foundation
import WebKit

@MainActor
enum DYChatPage {
    enum Outcome: Equatable {
        /// 官方输入框已经清空，网页收下了
        case submitted
        /// 确定没发出去，可以重试
        case notSent(String)
        /// 可能发了也可能没发，不许重发
        case unconfirmed
    }

    private static let page = DYHiddenPage(tag: "chat", idleSeconds: 300)
    private static let url = URL(string: "https://www.douyin.com/chat")!
    private static var queue: Task<Void, Never>?

    static var loadedWeb: WKWebView? { page.web.flatMap { $0.url?.host == "www.douyin.com" ? $0 : nil } }

    /// 点进输入框时先开着，按发送时就不用等网页
    static func warm() { _ = page.open(url); page.rest() }
    static func rest() { page.rest() }
    static func close() { page.close() }

    /// peer：还没有会话时，用对方的 uid 新开一条
    /// 分享视频前先切到这条会话的对话框页面，分享必须在聊天页里完成
    static func prepare(conversation id: String, peer: String?) async -> Outcome {
        await exclusive { await run(id: id, peer: peer, needsEditor: false) { _, _ in .submitted } }
    }

    static func send(_ text: String, conversation id: String, peer: String?) async -> Outcome {
        await exclusive {
            await run(id: id, peer: peer) { web, key in
                do {
                    _ = try await edit(web, key: key, text: text)
                } catch let e as Failure { return .notSent(e.code) } catch { return .notSent("bridge") }
                do {
                    let left = try await evaluate(web, key: key, script: DYWebScripts.send,
                                                  ["action": "send", "expected": text, "start": (text as NSString).length, "length": 0])
                    return left.isEmpty ? .submitted : .unconfirmed
                } catch let e as Failure where e.code == "sendUnavailable" { return .notSent(e.code) } catch { return .unconfirmed }
            }
        }
    }

    static func send(image: Data, conversation id: String, peer: String?) async -> Outcome {
        await exclusive {
            await run(id: id, peer: peer) { web, key in
                let r = try? await web.callAsyncJavaScript(DYWebScripts.sendImage, arguments: [
                    "id": key, "b64": image.base64EncodedString(), "name": "IMG_\(Int(Date.now.timeIntervalSince1970)).jpg", "mime": "image/jpeg",
                ], contentWorld: .page)
                switch r as? String {
                case "sent": return .submitted
                case "sendUnconfirmed", nil: return .unconfirmed
                case let why?: return .notSent(why)
                }
            }
        }
    }

    // MARK: 私有

    private struct Failure: Error { let code: String }

    /// 一次只发一条，按先后顺序来
    private static func exclusive(_ work: @escaping @MainActor () async -> Outcome) async -> Outcome {
        let before = queue
        let t = Task { @MainActor () -> Outcome in
            await before?.value
            return await work()
        }
        queue = Task { _ = await t.value }
        return await t.value
    }

    private static func run(id: String, peer: String?, needsEditor: Bool = true, _ body: (WKWebView, String) async -> Outcome) async -> Outcome {
        let t0 = Date()
        guard let web = page.open(url) else { return .notSent("no-window") }
        defer { page.rest() }
        guard await ready(web, needsEditor: needsEditor) else {
            if await page.isCaptcha() { return .notSent("captcha") }
            return .notSent(await isLoginPage(web) ? "login-expired" : "not-ready")
        }
        let key = "conversation:" + (id.isEmpty ? "peer-" + (peer ?? "") : id)
        let opened = (try? await web.callAsyncJavaScript(DYWebScripts.officialRuntime + openJS, arguments: ["id": key, "cid": id, "uid": peer ?? "", "needEditor": needsEditor],
                                                         contentWorld: .page)) as? String ?? "js-error"
        guard opened == "ok" else { return .notSent("open-" + opened) }
        let r = await body(web, key)
        DYLiveModel.log("DDCHATWEB \(r) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        return r
    }

    private static func ready(_ web: WKWebView, needsEditor: Bool) async -> Bool {
        // 分享框可独立发送。只等聊天模块，不等图片等资源加载完。
        if !needsEditor {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while ContinuousClock.now < deadline {
                guard page.web === web, !page.failed else { return false }
                if web.url?.host == url.host, web.url?.path == url.path,
                   let ready = try? await web.evaluateJavaScript("Boolean(window.conversationStore)") as? Bool,
                   ready { return true }
                try? await Task.sleep(for: .milliseconds(80))
            }
            return false
        }
        let probe = "(document.querySelectorAll('[data-e2e=\"conversation-item\"]').length || window.conversationStore?.conversationMap?.size || (window.conversationStore ? -1 : 0))"
        for i in 0..<480 {
            if page.failed || page.web !== web { return false }
            if !web.isLoading, let n = (try? await web.evaluateJavaScript(probe)) as? NSNumber {
                // -1：私信模块起来了但一条会话都没有，多等几秒确认不是还在加载
                if n.intValue > 0 || (n.intValue < 0 && i > 80) { return true }
            }
            // 登录失效/验证码不会自己好，中途就快速失败，别干等满超时
            if i > 0, i % 20 == 0 {
                if await isLoginPage(web) { return false }
                if await page.isCaptcha() { return false }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    /// 网页停在登录页：会话列表永远不出来，别干等到超时
    private static func isLoginPage(_ web: WKWebView) async -> Bool {
        let probe = "(/扫码登录|登录后查看|验证码登录/.test(document.body?.innerText || '') && !document.querySelector('[data-e2e=\"conversation-item\"]'))"
        return ((try? await web.evaluateJavaScript(probe)) as? NSNumber)?.boolValue ?? false
    }

    private static func edit(_ web: WKWebView, key: String, text: String) async throws -> String {
        // 还没点发送，写不进去可以安全地再写一次；点了发送之后绝不重来
        var last: Error = Failure(code: "writeNotConfirmed")
        for _ in 0..<2 {
            do {
                let current = try await evaluate(web, key: key, script: "return snapshot();", ["height": 56, "bottom": 0])
                let now = try await evaluate(web, key: key, script: DYWebScripts.edit, ["previous": current, "text": text, "isDraftWrite": true])
                guard now == text else { throw Failure(code: "writeNotConfirmed") }
                return now
            } catch { last = error }
        }
        throw last
    }

    /// 返回输入框里现在的文字
    private static func evaluate(_ web: WKWebView, key: String, script: String, _ values: [String: Any]) async throws -> String {
        let raw = try await web.callAsyncJavaScript(DYWebScripts.editorHelpers + script, arguments: values.merging(["id": key]) { a, _ in a }, contentWorld: .page)
        guard let raw = raw as? String else { throw Failure(code: "bridge") }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { throw Failure(code: raw) }
        guard o["id"] as? String == key, let text = o["text"] as? String else { throw Failure(code: "bridge") }
        return text
    }

    /// 走网页自己的会话仓库切过去（跟点会话行是同一个入口）；没有这条会话就请官方模块按 uid 开一条
    private static let openJS = #"""
    const wait = ms => new Promise(r => setTimeout(r, ms));
    const deadline = needEditor ? Infinity : performance.now() + 1800;
    const inTime = () => performance.now() < deadline;
    const editor = '[class*="messageMsgInputinputRow"] [contenteditable]';
    // 会话行可能先于网页的会话仓库挂载。
    for (let i = 0; i < 100 && inTime() && !window.conversationStore; i++) await wait(50);
    const store = window.conversationStore;
    if (!store) return 'store-unavailable';
    const curID0 = () => String(store?.curConversation?.id || store?.curConversation?.conversationId || '');
    // 连着给同一个人发：已经在这个会话里就不用再切一遍
    if (cid && curID0() === cid && (!needEditor || document.querySelector(editor))) { window.__ddNativeChatID = id; return 'ok'; }
    let conv = null;
    const findConv = () => {
      for (const map of [store?.conversationMap, store?.strangerConversationMap]) {
        if (!map) continue;
        // 会话仓库的键有的是字符串、有的是数字，两种都试；再不行遍历按 id/对方 uid 对
        conv = map.get?.(cid) || (Number.isSafeInteger(Number(cid)) ? map.get?.(Number(cid)) : null) || null;
        if (!conv && typeof map.values === 'function') {
          for (const c of map.values()) {
            if (c && (String(c.id || c.conversationId || '') === cid || (uid && String(c.toParticipantUserId || '') === uid))) { conv = c; break; }
          }
        }
        if (conv) return conv;
      }
      return null;
    };
    for (let i = 0; cid && i < 50 && inTime() && !conv; i++) {
      conv = findConv();
      if (!conv) await wait(80);
    }
    let switched = false;
    if (conv && typeof store.setCurConversation === 'function') {
      store.setCurConversation(conv, 'click_conversation');
      const curID = () => String(store.curConversation?.id || store.curConversation?.conversationId || '');
      for (let i = 0; i < 60 && inTime() && curID() !== cid; i++) await wait(80);
      switched = curID() === cid;
    }
    if (!inTime() && !switched) return 'prepare-timeout';
    if (!switched && uid) {
      let official = window.__ddOfficialIM?.();
      // 私信模块可能还没加载完，等一会儿再判没有
      for (let i = 0; i < 60 && inTime() && !official?.adapter; i++) { await wait(80); official = window.__ddOfficialIM?.(); }
      if (!official?.adapter) return 'no-adapter';
      try {
        await Promise.race([
          official.adapter.openConversation({uid, conversationType: 1, enterMethod: 'share_board'}),
          wait(needEditor ? 6000 : Math.max(0, deadline - performance.now()))
        ]);
      } catch (_) { return 'open-failed'; }
      const same = c => c && String(c.toParticipantUserId || '') === uid;
      for (let i = 0; i < 60 && inTime() && !same(store?.curConversation); i++) await wait(80);
      if (!same(store?.curConversation)) return 'wrong-conversation';
    } else if (!switched) return 'not-in-list';
    // 分享只需要会话切过去，不需要输入框；发文字/图片才等输入框
    if (needEditor) {
      for (let i = 0; i < 80 && !document.querySelector(editor); i++) await wait(50);
      if (!document.querySelector(editor)) return 'no-editor';
    }
    window.__ddNativeChatID = id;
    return 'ok';
    """#
}
