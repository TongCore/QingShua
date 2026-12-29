// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import AweCore

/// 真连抖音的只读检查（不登录、不发任何写请求）
@MainActor
struct LiveReadTests {
    @Test func guestFeed() async throws {
        let b = DouyinBridge()
        let t = Date()
        let page = try await b.fetchFeed()
        print("FEED n=\(page.items.count) more=\(page.hasMore) ms=\(Int(Date().timeIntervalSince(t) * 1000)) web=\(b.webIfLoaded != nil)")
        for a in page.items.prefix(6) {
            print("· \(a.id) \(Int(a.width))x\(Int(a.height)) dur=\(a.duration) gears=\(a.gears?.map(\.res) ?? []) img=\(a.images.count) play=\(a.play?.prefix(60) ?? "-") live=\(a.live != nil) ad=\(a.isAd ?? false)")
        }
        #expect(!page.items.isEmpty)
        if let a = page.items.first(where: { $0.stats.comment > 0 }) {
            let c = try await b.fetchComments(a.id, cursor: 0)
            print("COMMENTS n=\(c.items.count) total=\(c.total) web=\(b.webIfLoaded != nil)")
        }
    }
}

struct StreamRecoveryTests {
    @Test func retriesOnlyTransientTransportErrors() {
        for code: URLError.Code in [.networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost] {
            #expect(DYStreamPlan.retryTransport(URLError(code)))
        }
        #expect(!DYStreamPlan.retryTransport(URLError(.cancelled)))
        #expect(!DYStreamPlan.retryTransport(URLError(.badServerResponse)))
        #expect(!DYStreamPlan.retryTransport(URLError(.resourceUnavailable)))
        #expect(!DYStreamPlan.retryTransport(NSError(domain: "Other", code: -1005)))
    }

    @Test func resumeAfterPartialChunk() {
        let received: Int64 = 131072
        let end: Int64 = 1048576
        let ranges = DYStreamPlan.insert(0..<received, into: [])
        let next = DYStreamPlan.nextFetch(need: received, ranges: ranges, total: end, allowed: end)
        #expect(next == received..<end)
    }
}

@Test func forwardRequiresFreshVisibleVideoFromSelf() {
    var message = DYIMMessage(serverID: 42, type: 7, sender: 1, createdMS: 100,
                              content: #"{"aweType":800,"itemId":"123"}"#)
    func matches(_ work: String = "123", previous: String = "", since: UInt64 = 99,
                 me: UInt64 = 1, peer: UInt64? = 2) -> Bool {
        message.confirmsForward(work: work, since: since, me: me, peer: peer, previous: previous)
    }
    #expect(matches())
    #expect(!matches("124"))
    #expect(!matches(previous: "42"))
    #expect(!matches(since: 101))
    #expect(!matches(me: 3))
    #expect(!matches(peer: 0))
    message.ext["s:invisible"] = "2"
    #expect(!matches())
    message.ext = [:]
    message.status = 1
    #expect(!matches())
    message.status = 0
    #expect(matches(peer: nil))
}

@Test func forwardCardFormats() {
    func matches(_ content: String) -> Bool {
        let message = DYIMMessage(serverID: 42, type: 7, sender: 1, createdMS: 100, content: content)
        return message.confirmsForward(work: "123", since: 99, me: 1, peer: 2, previous: "")
    }
    #expect(matches(#"{"aweType":"800","item_id":123,"text":""}"#))
    #expect(matches(#"{"aweType":801,"itemId":"123","text":"视频"}"#))
    #expect(matches(#"{"itemId":"123","content_title":"视频","cover_url":{}}"#))
    #expect(!matches(#"{"aweType":10500,"itemId":"123","content_title":"评论","cover_url":{}}"#))
    #expect(!matches(#"{"aweType":800,"itemId":"123","item_id":"321"}"#))
    #expect(!matches(#"{"text":"123","itemId":"123"}"#))
}
