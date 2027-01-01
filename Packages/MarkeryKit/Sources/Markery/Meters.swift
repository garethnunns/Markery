import AppKit
import MarkeryModel
import SwiftUI

/// How loud each stem has just been, before its trim, level and mute. It's up
/// at once and falls slowly, so that a kick can be seen.
@MainActor final class Meters {
    /// In dB a second.
    static let fall = 40.0
    private var levels: [String: SIMD2<Double>] = [:]
    private var last = 0.0

    /// All of them are read together, once for each frame, as reading one from
    /// the engine starts it again.
    func levels(of stem: String, at now: Double = CACurrentMediaTime(), reading: () -> [String: SIMD2<Double>])
        -> SIMD2<Double>
    {
        if now - last > 1 / 120.0 {
            let falls = pow(10, -min(now - last, 1) * Self.fall / 20)
            levels = reading().reduce(into: [:]) {
                $0[$1.key] = pointwiseMax($1.value, levels[$1.key, default: .zero] * falls)
            }
            last = now
        }
        return levels[stem, default: .zero]
    }
}

/// How loud some stems are together: as far along as a fader would be, with the
/// left over the right if they aren't the same. Ones that can't be heard still
/// move, in grey.
struct Meter: View {
    let document: Document
    let stems: [Document.Stem]
    let colour: String
    /// Where the fader is, while it's being moved.
    var moving: Double?

    var body: some View {
        let transport = document.transport
        let all = document.stems
        let heard = stems.filter { Transport.isHeard($0, among: all) }
        let isHeard = !heard.isEmpty
        let isStereo = Self.isStereo(stems, in: document)
        let _ = transport.isPlaying
        Capsule().fill(.quaternary)
            .overlay {
                Bar(
                    transport: transport, stems: isHeard ? heard : stems, isStereo: isStereo,
                    colour: isHeard ? colour : nil, moving: moving
                )
                .clipShape(.capsule)
            }
            .accessibilityHidden(true)
    }

    /// Whether any of them has two sides that aren't the same. Plenty of mono
    /// stems are in files with two channels.
    static func isStereo(_ stems: [Document.Stem], in document: Document) -> Bool {
        stems.contains { $0.isStereo && document.peaks[$0.source]?.isMono != true }
    }

    private struct Bar: NSViewRepresentable {
        let transport: Transport
        let stems: [Document.Stem]
        let isStereo: Bool
        let colour: String?
        let moving: Double?

        func makeNSView(context: Context) -> MeterView { MeterView() }
        func updateNSView(_ view: MeterView, context: Context) {
            view.colour = .hex(colour ?? Colours.plain).copy(alpha: colour == nil ? 0.45 : 1)
            view.isMoving = transport.isPlaying
            view.levels = { [transport, stems, isStereo, moving] in
                let both = stems.reduce(SIMD2<Double>.zero) {
                    let gain = $1.trim * (moving.map(Fader.gain) ?? $1.gain)
                    return pointwiseMax($0, transport.levels(of: $1) * gain)
                }
                return isStereo ? [both.x, both.y] : [both.max()]
            }
            view.refresh()
        }
    }
}

/// The part of a meter that moves. It has a layer of its own to size, so that
/// nothing's laid out again as it does.
final class MeterView: NSView {
    /// One for each bar, the first at the top.
    var levels: () -> [Double] = { [] }
    var colour: CGColor? { didSet { for bar in bars { bar.backgroundColor = colour } } }
    var isMoving = false
    private let bars = [CALayer(), CALayer()]
    private var link: CADisplayLink?

    /// How far along they are, from 0 to 1.
    private(set) var travels: [Double] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in bars {
            bar.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
            layer?.addSublayer(bar)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    /// The link keeps hold of this, so it goes when the window does.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(refresh))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        link?.add(to: .main, forMode: .common)
    }

    override func layout() {
        super.layout()
        refresh()
    }

    /// Goes on after it stops until it has fallen.
    @objc func refresh() {
        travels = levels().prefix(bars.count).map(Fader.travel)
        // a fifth of it between two
        let height = travels.count > 1 ? bounds.height * 0.4 : bounds.height
        for (place, bar) in bars.enumerated() {
            bar.isHidden = place >= travels.count
            guard !bar.isHidden else { continue }
            bar.frame = CGRect(
                x: 0, y: place == 0 ? bounds.height - height : 0, width: bounds.width * travels[place], height: height)
        }
        link?.isPaused = !isMoving && travels.allSatisfy { $0 == 0 }
    }
}

/// A stem's level, with how loud it is in the slot.
struct StemFader: View {
    let document: Document
    let stem: Document.Stem
    @Binding var moving: Double?
    /// How far from the middle of the thumb it was taken hold of.
    @State private var hold: Double?
    @Environment(\.isEnabled) private var isEnabled

    private static let thumb = 6.0
    static let unity = Fader.travel(for: 1)

    var body: some View {
        GeometryReader { space in
            let room = max(1, space.size.width - Self.thumb)
            let travel = moving ?? Fader.travel(for: stem.gain)
            ZStack(alignment: .leading) {
                Rectangle().fill(.tertiary).frame(width: 1, height: 11)
                    .offset(x: Self.unity * room + Self.thumb / 2 - 0.5)
                Meter(document: document, stems: [stem], colour: stem.colour, moving: moving)
                    .frame(height: 5).padding(.horizontal, Self.thumb / 2)
                Capsule().fill(Color(nsColor: .labelColor).opacity(isEnabled ? 1 : 0.4))
                    .frame(width: Self.thumb, height: 14)
                    .overlay { Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1) }
                    .offset(x: travel * room)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let middle = travel * room + Self.thumb / 2
                        if hold == nil {
                            let off = drag.startLocation.x - middle
                            hold = abs(off) <= Self.thumb ? off : 0
                        }
                        move(to: (drag.location.x - (hold ?? 0) - Self.thumb / 2) / room)
                    }
                    .onEnded { _ in
                        hold = nil
                        guard let place = moving else { return }
                        if NSApp.currentEvent?.clickCount == 2 {
                            document.set(.gain, nil, of: stem, "Reset level of")
                            document.transport.setGain(1, of: stem)
                            moving = nil
                            return
                        }
                        document.set(.gain, Fader.gain(at: place), of: stem, "Change level of")
                        moving = nil
                    })
        }
        .frame(height: 16)
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { Fader.travel(for: stem.gain) },
                    set: { document.set(.gain, Fader.gain(at: $0), of: stem, "Change level of") }), in: 0...1
            )
            .accessibilityLabel("Level of \(stem.name)")
        }
    }

    private func move(to place: Double) {
        let place = Self.caught(place)
        moving = place
        document.transport.setGain(Fader.gain(at: place), of: stem)
    }

    /// It catches on 0 dB.
    static func caught(_ place: Double) -> Double {
        abs(place - unity) < 0.012 ? unity : min(1, max(0, place))
    }
}
