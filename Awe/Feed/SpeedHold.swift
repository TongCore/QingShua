// SPDX-License-Identifier: GPL-3.0-only
import AweCore
import SwiftUI

/// 长按倍速：按住是 2 倍，左右滑换挡，每档 0.25，往下滑锁定，松手后保持这个速度。
/// 识别器装在整个画面外层，压在文案或玻璃条上也算
struct SpeedHold: UIGestureRecognizerRepresentable {
    let pool: PlayerPool
    @Binding var locks: Bool
    /// 往上滑：清晰度轮盘开着，左右滑选档（步数），松手由外面切换
    @Binding var wheel: Bool
    @Binding var wheelStep: Int
    var onWheelEnd: (Int) -> Void = { _ in }
    let allows: () -> Bool

    static let range: ClosedRange<Float> = 0.25...3
    private static let gear: CGFloat = 34, pull: CGFloat = 54

    final class Coordinator {
        var origin = CGPoint.zero
        var active = false
        let hit = UIImpactFeedbackGenerator(style: .medium), tick = UISelectionFeedbackGenerator()
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let g = UILongPressGestureRecognizer()
        g.minimumPressDuration = 0.35
        return g
    }

    // Duo 内屏横着时窗口坐标不跟着转，左右和上下会对调；要用 SwiftUI 换算过的坐标
    func handleUIGestureRecognizerAction(_ g: UILongPressGestureRecognizer, context: Context) {
        let c = context.coordinator, at = context.converter.localLocation
        switch g.state {
        case .began:
            guard allows() else { return }
            c.active = true
            c.origin = at
            locks = false
            wheel = false
            wheelStep = 0
            pool.boost = 2
            // 暂停着长按：直接用倍速放起来，松手后接着放
            if pool.clock.isPaused { pool.resume() }
            c.hit.impactOccurred()
            c.tick.prepare()
        case .changed:
            guard c.active else { return }
            // 往上滑出轮盘：不再是倍速，左右选清晰度
            if at.y - c.origin.y < -Self.pull { if !wheel { wheel = true; pool.boost = nil; c.hit.impactOccurred() } }
            if wheel {
                let s = Int(((at.x - c.origin.x) / 44).rounded())
                if s != wheelStep { wheelStep = s; c.tick.selectionChanged(); c.tick.prepare() }
                return
            }
            let down = at.y - c.origin.y > Self.pull
            if down != locks { locks = down; c.hit.impactOccurred(intensity: 0.7) }
            // 往下锁的时候手会歪，挡位不再跟着变
            guard !down else { return }
            let steps = Float(((at.x - c.origin.x) / Self.gear).rounded(.towardZero))
            let speed = min(max(2 + steps * 0.25, Self.range.lowerBound), Self.range.upperBound)
            if speed != pool.boost { pool.boost = speed; c.tick.selectionChanged(); c.tick.prepare() }
        case .ended, .cancelled, .failed:
            guard c.active else { return }
            c.active = false
            if g.state == .ended, locks, let b = pool.boost { pool.rate = b }
            pool.boost = nil
            locks = false
            if wheel { onWheelEnd(wheelStep); wheel = false; wheelStep = 0 }
            c.hit.impactOccurred()
        default: break
        }
    }
}

extension Float {
    /// 2× / 1.25×
    var speed: String { "\(Double(self).formatted(.number.precision(.fractionLength(0...2))))×" }
}

/// 按住时的提示，平时就在玻璃条里；面板开着、玻璃条收起来的时候单独浮在画面上
struct SpeedLabel: View {
    let speed: Float
    let locks: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: locks ? "lock.fill" : "forward.fill").font(.footnote).contentTransition(.symbolEffect(.replace))
                .frame(width: 20)
            Text(speed.speed).font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText(value: Double(speed)))
            Text(locks ? "松手后保持" : "左右换挡，下滑锁定").font(.footnote).foregroundStyle(.white.opacity(0.65)).contentTransition(.opacity)
        }
        .foregroundStyle(.white)
        .animation(.snappy(duration: 0.18), value: speed)
        .animation(.snappy(duration: 0.18), value: locks)
        .accessibilityElement(children: .combine)
    }
}

/// 长按上滑的清晰度轮盘：档位围一圈，左右滑选，松手切换
struct QualityWheel: View {
    let qualities: [Quality]
    let current: Quality
    let step: Int
    private var selected: Int {
        let base = qualities.firstIndex(of: current) ?? 0
        return min(max(base + step, 0), max(qualities.count - 1, 0))
    }
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.45)).frame(width: 210, height: 210)
                .glassEffect(.regular.tint(.black.opacity(0.2)), in: .circle)
            ForEach(Array(qualities.enumerated()), id: \.offset) { i, q in
                let angle = qualities.count > 1 ? Double(i) / Double(qualities.count) * 360 - 90 : -90
                Text(q.title)
                    .font(.subheadline.weight(i == selected ? .bold : .medium))
                    .foregroundStyle(i == selected ? .black : .white)
                    .padding(.horizontal, 10).frame(height: 34)
                    .background(i == selected ? Color.white : Color.white.opacity(0.18), in: .capsule)
                    .offset(x: cos(angle * .pi / 180) * 72, y: sin(angle * .pi / 180) * 72)
            }
            VStack(spacing: 2) {
                Text(qualities.indices.contains(selected) ? qualities[selected].title : "自动").font(.title3.bold())
                Text("松手切换").font(.caption).foregroundStyle(.white.opacity(0.7))
            }
            .foregroundStyle(.white)
        }
        .animation(.snappy(duration: 0.18), value: selected)
        .allowsHitTesting(false)
    }
}
