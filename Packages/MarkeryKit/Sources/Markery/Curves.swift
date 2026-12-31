import AppKit
import MarkeryModel
import SwiftUI

extension Lane {
    /// Points that a curve goes through, rather than markers.
    var isCurve: Bool { item[.holds] == .curve }
}

/// A point on a curve in the track.
struct CurveDot: Identifiable, Equatable {
    let id: String
    var point: CurvePoint
}

/// Curve lanes: something that goes up and down all through a track, such as a
/// fader.
extension Document {
    var markerLanes: [Lane] { lanes.filter { !$0.isCurve } }
    func isCurve(_ lane: String?) -> Bool { lanes.first { $0.id == lane }?.isCurve == true }

    func addCurveLane() {
        var (id, changes) = newLane(name: "Curve")
        changes[0] = changes[0].setting(.holds, .curve)
        keep(id)
        edit("Add curve", changes)
        if project[id] != nil { (chosenLane, laneToName) = (id, id) }
    }

    /// Whether there's something in it, in any track, that another kind of lane
    /// wouldn't show.
    func hasContents(_ lane: Lane) -> Bool {
        [Kind.marker, .pattern, .point].contains { !project.all($0, of: .lane, lane.id).isEmpty }
    }

    func setCurve(_ lane: Lane) {
        guard !lane.isCurve, !hasContents(lane) else { return }
        edit("Make \(lane.name) a curve", [Change(lane.id).setting(.holds, .curve)])
    }

    /// Adds a point, on the curve as it is if there's no `value`, and chooses
    /// it.
    func addPoint(at time: Ticks, value: Double? = nil, in lane: String) {
        guard let track, canEdit else { return }
        let dots = curves[lane] ?? []
        if let there = dots.first(where: { $0.point.time == time }) {
            chosenPoints = [there.id]
            return
        }
        let new = Change(new: .point).setting(.track, track.id).setting(.lane, lane)
        let after = dots.firstIndex { $0.point.time > time }
        var changes: [Change] = []
        if value == nil, let after, after > 0,
            let split = Curve.split(dots[after - 1].point, dots[after].point, at: time)
        {
            changes = [
                Change(dots[after - 1].id).setting(.handleOut, split.before), split.point.setting(new),
                Change(dots[after].id).setting(.handleIn, split.after),
            ]
        } else {
            let value = value ?? Curve(dots.map(\.point)).value(at: time.seconds) ?? 0.5
            let place = after ?? dots.count
            let (before, next) = (place > 0 ? dots[place - 1] : nil, place < dots.count ? dots[place] : nil)
            let point = Curve.smooth(CurvePoint(time: time, value: value), from: before?.point, to: next?.point)
            changes = [point.setting(new)]
            for (dot, isEnd) in [(before, next == nil), (next, before == nil)] {
                guard let dot else { continue }
                let met = Curve.meeting(point, from: dot.point, isEnd: isEnd)
                if met != dot.point { changes.append(met.setting(Change(dot.id))) }
            }
        }
        edit("Add point", changes)
        if project[new.id] != nil { chosenPoints = [new.id] }
    }

    private func chosenDots() -> [CurveDot] { curves.values.joined().filter { chosenPoints.contains($0.id) } }

    private func count(_ dots: [CurveDot]) -> String { dots.count == 1 ? "point" : "\(dots.count) points" }

    func removePoints() {
        let dots = chosenDots()
        if !dots.isEmpty { edit("Delete \(count(dots))", dots.map { .remove($0.id) }) }
    }

    /// Changes them to how they've been dragged.
    func set(_ dots: [CurveDot]) {
        let was = Dictionary(curves.values.joined().map { ($0.id, $0) }) { first, _ in first }
        let changed = dots.filter { was[$0.id] != nil && was[$0.id] != $0 }
        guard !changed.isEmpty else { return }
        edit("Move \(count(changed))", changed.map { $0.point.setting(Change($0.id)) })
    }

    enum Bend { case smooth, straight }

    /// Gives the chosen points handles along the way the curve is going, or
    /// takes them away.
    func bend(_ bend: Bend) {
        var changes: [Change] = []
        for dots in curves.values {
            for (at, dot) in dots.enumerated() where chosenPoints.contains(dot.id) {
                var point = dot.point
                switch bend {
                case .smooth:
                    point = Curve.smooth(
                        point, from: at > 0 ? dots[at - 1].point : nil,
                        to: at + 1 < dots.count ? dots[at + 1].point : nil)
                case .straight: (point.handleIn, point.handleOut) = (nil, nil)
                }
                if point != dot.point { changes.append(point.setting(Change(dot.id))) }
            }
        }
        if !changes.isEmpty { edit(bend == .smooth ? "Smooth curve" : "Straighten curve", changes) }
    }

    /// The most the chosen points can move without passing those either side.
    func limit(_ by: Ticks, of ids: Set<String>, in dots: [CurveDot]) -> Ticks {
        var (least, most) = (Ticks(Int64.min / 2), Ticks(Int64.max / 2))
        let close = Ticks(seconds: 0.001)
        for (at, dot) in dots.enumerated() where ids.contains(dot.id) {
            if at == 0 {
                least = max(least, Ticks(0) - dot.point.time)
            } else if !ids.contains(dots[at - 1].id) {
                least = max(least, dots[at - 1].point.time + close - dot.point.time)
            }
            if at + 1 < dots.count, !ids.contains(dots[at + 1].id) {
                most = min(most, dots[at + 1].point.time - close - dot.point.time)
            }
        }
        return min(max(by, least), max(least, most))
    }
}

/// One curve on the timeline, to draw and drag.
final class CurveView: TimelinePart {
    static let height = 64.0
    static let smallHeight = 22.0

    var lane: Lane?
    var isSmall = false

    private enum Drag {
        /// The chosen points, by how far. `held` is the one under the pointer.
        case moving(from: NSPoint, held: CurveDot, by: Ticks, up: Double)
        /// One end of a handle.
        case bending(CurveDot, isIn: Bool)
        case choosing(from: NSPoint, to: NSPoint, before: Set<String>)
    }
    private var drag: Drag?
    /// Down with no point under it, to see whether it's a click or a drag.
    private var pressed: NSPoint?

    override init(_ document: Document) {
        super.init(document)
        layer?.drawsAsynchronously = true
    }

    private var dots: [CurveDot] { lane.flatMap { document.curves[$0.id] } ?? [] }

    /// As they'd be if what's being dragged were let go.
    private var shown: [CurveDot] {
        switch drag {
        case .moving(_, _, let by, let up):
            return dots.map { dot in
                guard document.chosenPoints.contains(dot.id) else { return dot }
                var dot = dot
                dot.point.time = dot.point.time + by
                dot.point.value = min(1, max(0, dot.point.value + up))
                return dot
            }
        case .bending(let held, _): return dots.map { $0.id == held.id ? held : $0 }
        default: return dots
        }
    }

    // MARK: Where things are

    /// Above the top of a curve. 0 is the lane's bottom edge.
    private static let margin = 5.0
    private var room: Double { max(1, bounds.height - 1 - Self.margin) }
    func y(_ value: Double) -> Double { Self.margin + (1 - value) * room }
    private func value(_ y: Double) -> Double { min(1, max(0, 1 - (y - Self.margin) / room)) }

    private func place(_ point: CurvePoint) -> NSPoint { NSPoint(x: view.x(point.time.seconds), y: y(point.value)) }

    private func place(_ handle: CurveHandle, of point: CurvePoint) -> NSPoint {
        NSPoint(x: view.x((point.time + handle.time).seconds), y: y(point.value + handle.value))
    }

    /// They're only there to take hold of where there's room for them.
    private func showsDots(_ dots: [CurveDot]) -> Bool {
        guard !isSmall else { return false }
        let here = dots.filter { (view.start...view.start + view.span).contains($0.point.time.seconds) }.count
        return Double(here) * 9 < bounds.width
    }

    // MARK: Drawing

    func refresh() {
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let lane else { return }
        let colour = CGColor.hex(lane.colour)
        let isChosen = lane.id == document.chosenLane
        context.setFillColor(colour.copy(alpha: isChosen ? 0.12 : 0.05)!)
        context.fill(CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 1))
        let dots = shown
        guard let first = dots.first, let last = dots.last else {
            if !isSmall { say("Double-click to add a point", at: NSPoint(x: 8, y: bounds.height / 2 + 4), in: context) }
            return
        }
        let line = CGMutablePath()
        let start = place(first.point)
        line.move(to: CGPoint(x: min(-2, start.x), y: start.y))
        line.addLine(to: start)
        for (a, b) in zip(dots, dots.dropFirst()) {
            let (from, to) = (view.x(a.point.time.seconds), view.x(b.point.time.seconds))
            guard to >= -2, from <= bounds.width + 2 else {
                line.move(to: place(b.point))
                continue
            }
            let piece = Curve.Piece(a.point, b.point)
            line.addCurve(
                to: place(b.point), control1: CGPoint(x: view.x(piece.x.1), y: y(piece.y.1)),
                control2: CGPoint(x: view.x(piece.x.2), y: y(piece.y.2)))
        }
        let end = place(last.point)
        line.addLine(to: CGPoint(x: max(bounds.width + 2, end.x), y: end.y))

        // filled in under it, down from each piece
        context.saveGState()
        let under = CGMutablePath()
        under.addPath(line)
        let bottom = bounds.height - 1
        let from = dots.last { view.x($0.point.time.seconds) < 0 }.map { place($0.point) } ?? start
        let to = dots.first { view.x($0.point.time.seconds) > bounds.width }.map { place($0.point) } ?? end
        if let whole = closed(line, from: min(-2, from.x), to: max(bounds.width + 2, to.x), bottom: bottom) {
            context.addPath(whole)
            context.setFillColor(colour.copy(alpha: 0.25)!)
            context.fillPath()
        }
        context.restoreGState()
        context.addPath(line)
        context.setStrokeColor(colour)
        context.setLineWidth(isSmall ? 1 : 1.75)
        context.setLineJoin(.round)
        context.strokePath()

        if showsDots(dots) { draw(dots, colour, in: context) }
        if case .choosing(let from, let to, _) = drag {
            let area = NSRect(
                x: min(from.x, to.x), y: min(from.y, to.y), width: abs(from.x - to.x), height: abs(from.y - to.y))
            context.setFillColor(NSColor.selectedContentBackgroundColor.withAlphaComponent(0.2).cgColor)
            context.fill(area)
        }
    }

    /// The same line as one shape, with a bottom. Only what's on screen is in
    /// it, as a long way off either side makes it slow to fill.
    private func closed(_ line: CGPath, from: Double, to: Double, bottom: Double) -> CGPath? {
        let shape = CGMutablePath()
        var isOpen = false
        var lastX = 0.0
        func finish() {
            guard isOpen else { return }
            shape.addLine(to: CGPoint(x: lastX, y: bottom))
            shape.closeSubpath()
            isOpen = false
        }
        line.applyWithBlock { element in
            let points = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                finish()
                shape.move(to: CGPoint(x: points[0].x, y: bottom))
                shape.addLine(to: points[0])
                (isOpen, lastX) = (true, points[0].x)
            case .addLineToPoint:
                shape.addLine(to: points[0])
                lastX = points[0].x
            case .addCurveToPoint:
                shape.addCurve(to: points[2], control1: points[0], control2: points[1])
                lastX = points[2].x
            default: break
            }
        }
        finish()
        return shape
    }

    private func draw(_ dots: [CurveDot], _ colour: CGColor, in context: CGContext) {
        let label = NSColor.labelColor.cgColor
        for dot in dots {
            let at = place(dot.point)
            let isChosen = document.chosenPoints.contains(dot.id)
            guard at.x > -200, at.x < bounds.width + 200 else { continue }
            if isChosen, document.canEdit {
                context.setStrokeColor(label.copy(alpha: 0.6)!)
                context.setFillColor(label)
                context.setLineWidth(1)
                for handle in [dot.point.handleIn, dot.point.handleOut].compactMap(\.self) {
                    let end = place(handle, of: dot.point)
                    context.strokeLineSegments(between: [at, end])
                    context.fillEllipse(in: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5))
                }
            }
            let size = isChosen ? 8.0 : 6.0
            // whole, even where the line is on the lane's edge
            let middle = min(at.y, bounds.height - 1 - size / 2)
            let box = CGRect(x: at.x - size / 2, y: middle - size / 2, width: size, height: size)
            context.setFillColor(isChosen ? label : colour)
            context.fillEllipse(in: box)
            context.setStrokeColor(NSColor.windowBackgroundColor.cgColor)
            context.setLineWidth(1)
            context.strokeEllipse(in: box)
        }
        let held: String? =
            switch drag {
            case .moving(_, let dot, _, _): dot.id
            case .bending(let dot, _): dot.id
            default: nil
            }
        if let dot = dots.first(where: { $0.id == held }) {
            let at = place(dot.point)
            say(
                Self.percent(dot.point.value),
                at: NSPoint(x: min(at.x + 9, bounds.width - 36), y: max(13, min(bounds.height - 5, at.y - 6))),
                in: context)
        }
    }

    static func percent(_ value: Double) -> String {
        "\((value * 100).formatted(.number.precision(.fractionLength(0))))%"
    }

    private func say(_ text: String, at place: NSPoint, in context: CGContext) {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]))
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = place
        CTLineDraw(line, context)
    }

    // MARK: The mouse

    private func dot(at point: NSPoint) -> CurveDot? {
        let dots = dots
        guard showsDots(dots) else { return nil }
        func far(_ dot: CurveDot) -> Double {
            let at = place(dot.point)
            return hypot(at.x - point.x, at.y - point.y)
        }
        return dots.min { far($0) < far($1) }.flatMap { far($0) <= 8 ? $0 : nil }
    }

    private func handle(at point: NSPoint) -> (dot: CurveDot, isIn: Bool)? {
        let dots = dots
        guard showsDots(dots), document.canEdit else { return nil }
        for dot in dots where document.chosenPoints.contains(dot.id) {
            for (handle, isIn) in [(dot.point.handleIn, true), (dot.point.handleOut, false)] {
                guard let end = handle.map({ place($0, of: dot.point) }) else { continue }
                if hypot(end.x - point.x, end.y - point.y) <= 6 { return (dot, isIn) }
            }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let lane else { return }
        let point = convert(event.locationInWindow, from: nil)
        let adds = !event.modifierFlags.isDisjoint(with: [.shift, .command])
        document.work(in: lane.id)
        if let dot = dot(at: point) {
            if adds {
                document.chosenPoints.formSymmetricDifference([dot.id])
            } else if !document.chosenPoints.contains(dot.id) {
                document.chosenPoints = [dot.id]
            }
            if document.canEdit, document.chosenPoints.contains(dot.id) {
                drag = .moving(from: point, held: dot, by: Ticks(0), up: 0)
            }
        } else if let (dot, isIn) = handle(at: point) {
            drag = .bending(dot, isIn: isIn)
        } else if event.clickCount == 2, !isSmall {
            var time = Ticks(seconds: max(0, view.seconds(point.x)))
            if !event.modifierFlags.contains(.command) { time = document.snap(time, within: 6 * view.perPoint) }
            // on the line it doesn't change how it goes
            let there = Curve(dots.map(\.point)).value(at: time.seconds)
            let isOnLine = there.map { abs(y($0) - point.y) < 6 } ?? false
            document.addPoint(at: time, value: isOnLine ? nil : value(point.y), in: lane.id)
        } else {
            if !adds { document.chosenPoints = [] }
            pressed = point
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let from = pressed, abs(point.x - from.x) + abs(point.y - from.y) > 3 {
            drag = .choosing(from: from, to: point, before: document.chosenPoints)
            pressed = nil
        }
        let isFree = event.modifierFlags.contains(.command)
        switch drag {
        case .moving(let from, let held, let by, let up):
            if by == Ticks(0), up == 0, abs(point.x - from.x) + abs(point.y - from.y) < 4 { return }
            var time = held.point.time + Ticks(seconds: (point.x - from.x) * view.perPoint)
            // up and down only, unless it goes far enough across to mean it
            if abs(point.x - from.x) < 5, by == Ticks(0) { time = held.point.time }
            if !isFree, time != held.point.time { time = document.snap(time, within: 6 * view.perPoint) }
            var up = value(y(held.point.value) + point.y - from.y) - held.point.value
            if event.modifierFlags.contains(.shift) { up = 0 }
            drag = .moving(
                from: from, held: held,
                by: document.limit(time - held.point.time, of: document.chosenPoints, in: dots), up: up)
        case .bending(var held, let isIn):
            let time = Ticks(seconds: view.seconds(point.x)) - held.point.time
            let handle = CurveHandle(
                time: isIn ? min(Ticks(-1), time) : max(Ticks(1), time), value: value(point.y) - held.point.value)
            held.point.bend(handle, isIn: isIn, alone: event.modifierFlags.contains(.option))
            drag = .bending(held, isIn: isIn)
        case .choosing(let from, _, let before):
            drag = .choosing(from: from, to: point, before: before)
            let (left, right) = (min(from.x, point.x), max(from.x, point.x))
            let (top, bottom) = (min(from.y, point.y), max(from.y, point.y))
            let inside = dots.filter {
                let at = place($0.point)
                return (left...right).contains(at.x) && (top...bottom).contains(at.y)
            }
            document.chosenPoints = before.union(inside.map(\.id))
        case nil: break
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let pressed { document.transport.seek(to: min(max(0, view.seconds(pressed.x)), document.length)) }
        let (new, held) = (shown, drag)
        (pressed, drag) = (nil, nil)
        switch held {
        case .moving, .bending: document.set(new)
        default: break
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let isOver = document.canEdit && (dot(at: point) != nil || handle(at: point) != nil)
        (isOver ? NSCursor.openHand : .arrow).set()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard document.canEdit, let lane else { return nil }
        document.work(in: lane.id)
        let point = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        if let dot = dot(at: point) {
            if !document.chosenPoints.contains(dot.id) { document.chosenPoints = [dot.id] }
            menu.addItem(ActionItem("Smooth") { [document] in document.bend(.smooth) })
            menu.addItem(ActionItem("Straight") { [document] in document.bend(.straight) })
            menu.addItem(.separator())
            menu.addItem(ActionItem("Delete") { [document] in document.removePoints() })
        } else {
            let time = Ticks(seconds: max(0, view.seconds(point.x)))
            menu.addItem(ActionItem("Add Point") { [document] in document.addPoint(at: time, in: lane.id) })
            menu.addItem(
                ActionItem("Select All") { [document] in
                    document.chosenPoints = Set(document.curves[lane.id, default: []].map(\.id))
                })
        }
        return menu
    }

    override func selectAll(_ sender: Any?) { document.chosenPoints = Set(dots.map(\.id)) }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        dots.prefix(1_000).compactMap { dot in
            let at = place(dot.point)
            guard at.x >= 0, at.x <= bounds.width else { return nil }
            return element(
                "\(Self.percent(dot.point.value)), \(text(dot.point.time)), \(lane?.name ?? "")",
                NSRect(x: at.x - 4, y: at.y - 4, width: 8, height: 8))
        }
    }
}

struct CurveLane: View {
    let document: Document
    let lane: Lane
    let isSmall: Bool

    var body: some View {
        let view = document.view
        let _ = (document.curves[lane.id], document.chosenPoints, document.chosenLane)
        Part(place: [view.start, view.perPoint, view.length]) {
            CurveView(document)
        } update: {
            ($0.lane, $0.isSmall) = (lane, isSmall)
            $0.refresh()
        }
    }
}

/// How far up a curve is where the playhead is.
struct CurveMeter: View {
    let document: Document
    let lane: Lane

    var body: some View {
        let curve = Curve(document.curves[lane.id, default: []].map(\.point))
        if !curve.isEmpty {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !document.transport.isPlaying)) { _ in
                let value = curve.value(at: document.transport.position) ?? 0
                HStack(spacing: 5) {
                    Text(CurveView.percent(value)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Capsule().fill(.quaternary).frame(width: 4, height: 30)
                        .overlay(alignment: .bottom) {
                            Capsule().fill(Color(hex: lane.colour)).frame(height: 30 * value)
                        }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
