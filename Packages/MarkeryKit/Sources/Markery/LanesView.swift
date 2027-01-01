import AppKit
import MarkeryModel
import SwiftUI

/// The lanes and their markers.
final class LanesView: TimelinePart, NSMenuItemValidation, Flashing {
    static let fullHeight = 30.0
    /// For a stem that's collapsed.
    static let smallHeight = 14.0

    private enum Drag {
        /// Moving the chosen markers: how far, and to which lane if they're all
        /// from one.
        case moving(from: NSPoint, held: Marker, by: Ticks, lane: String?)
        case choosing(from: NSPoint, to: NSPoint, before: Set<String>)
        /// The end of a marker's fade in or out.
        case fading(Marker, OwnFades, isIn: Bool)
        /// The end of a hit in a cue stack, or of one of its repeats.
        case stretching(Marker)
        /// The end of a pattern, to have it go round more or less.
        case repeating(Pattern, from: NSPoint, isHandle: Bool)
        /// A new hit in a cue stack.
        case drawing(lane: String, from: Ticks, to: Ticks)
        /// A pattern by its top, with its hits.
        case sliding(from: NSPoint, Pattern, by: Ticks)
    }

    private var drag: Drag?
    /// Pressed on nothing: a click moves the playhead, a drag chooses.
    private var pressed: NSPoint?
    /// Where across a press was, and the last of its drag, to scroll by when it
    /// gets to an edge.
    private var dragPlace: Double?
    private var lastDrag: NSEvent?
    private var scrolling: Timer?
    private var tabs: [String: CGImage] = [:]
    /// Laying out text is most of the work of drawing it.
    private var lines: [String: (line: CTLine, width: Double)] = [:]

    /// Where the marker or repeat its menu is for is.
    private var menuTime: Ticks?

    /// Which of the lanes these are, or nil for all of them.
    var place: Document.LanePlace?
    private var isSmall: Bool { place.map(document.isSmall) ?? false }
    private var rowHeight: Double { isSmall ? Self.smallHeight : Self.fullHeight }
    private var lanes: [Lane] { (place.map(document.lanes(at:)) ?? document.lanes).filter { !$0.isCurve } }
    private var others: [LanesView] { document.laneViews.allObjects.filter { $0 !== self && $0.window != nil } }

    // MARK: Drawing

    override init(_ document: Document) {
        super.init(document)
        // Filled in on another thread, so a lot of markers don't hold up a drag.
        layer?.drawsAsynchronously = true
        document.laneViews.add(self)
        document.flashing.add(self)
    }

    func refresh() {
        needsDisplay = true
        placeFlashes()
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // The tabs are drawn at the size they are.
        context.interpolationQuality = .none
        // It may have started in another of these.
        let source = drag == nil ? others.first { $0.drag != nil } : self
        let lanes = lanes

        for (row, lane) in lanes.enumerated() {
            let top = Double(row) * rowHeight
            let colour = CGColor.hex(lane.colour)
            context.setFillColor(colour.copy(alpha: lane.id == document.chosenLane ? 0.12 : 0.05)!)
            context.fill(CGRect(x: 0, y: top, width: bounds.width, height: rowHeight - 1))
        }
        let rows = LaneMarkers(of: lanes, in: document, width: bounds.width)
        // Those at the top have no waveform above them to follow up to.
        if let place, place != .top {
            for (row, lane) in lanes.enumerated().dropFirst() {
                rows.drawLines(of: lane, to: Double(row) * rowHeight, scale: scale, in: context)
            }
        }
        for (row, lane) in lanes.enumerated() {
            if lane.isStack { drawPatterns(of: lane, top: Double(row) * rowHeight, in: context) }
            guard let shown = rows.shown[lane.id] else { continue }
            if lane.isStack {
                drawHits(shown, top: Double(row) * rowHeight, of: lane, in: context)
                continue
            }
            draw(shown, top: Double(row) * rowHeight, of: lane, in: context)
        }
        for (row, lane) in lanes.enumerated() where lane.isStack && !isSmall && document.canEdit {
            drawHandles(of: lane, top: Double(row) * rowHeight, in: context)
        }
        if case .choosing(let from, let to, _) = source?.drag {
            let area = convert(Self.area(from, to), from: source)
            context.setFillColor(NSColor.selectedContentBackgroundColor.withAlphaComponent(0.2).cgColor)
            context.fill(area)
            context.setStrokeColor(NSColor.selectedContentBackgroundColor.cgColor)
            context.stroke(area.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    /// Each is a tab with a point that says exactly where, as in Markery's logo.
    private func draw(
        _ shown: [LaneMarkers.Shown], top: Double, of lane: Lane, in context: CGContext
    ) {
        let tried = document.triedFades
        let usual = tried?.own(lane) ?? OwnFades(lane.item)
        for (place, (marker, x, isChosen)) in shown.enumerated() {
            let colour = marker.colour ?? lane.colour
            var own = tried?.own(marker) ?? OwnFades(marker.item)
            if case .fading(let held, let moved, _) = drag, held.id == marker.id { own = moved }
            let fades = own.over(usual).at(document.tempo.bpm(at: marker.time.seconds))
            if !fades.isNone {
                // the next one takes over
                let end = place + 1 < shown.count ? shown[place + 1].x : .infinity
                draw(fades, length: marker.length, from: x, to: end, top: top, colour: colour, in: context)
                if let handles = handles(of: marker, fades) {
                    context.setFillColor(NSColor.labelColor.cgColor)
                    for handle in [handles.in, handles.out].compactMap({ $0 }) {
                        context.fillEllipse(
                            in: CGRect(x: handle - 3, y: top + (handle == handles.in ? 3 : 20), width: 6, height: 6))
                    }
                }
            } else if marker.length > 0 {
                context.setFillColor(CGColor.hex(colour).copy(alpha: 0.25)!)
                context.fill(
                    CGRect(
                        x: x, y: top + (isSmall ? 1 : 4), width: marker.length / view.perPoint,
                        height: rowHeight - (isSmall ? 3 : 9)))
            }
            if let tab = tab(colour, isChosen: isChosen) {
                // on a whole pixel, so it stays sharp
                let left = (x * scale).rounded() / scale - 8
                context.draw(tab, in: CGRect(x: left, y: top, width: 16, height: rowHeight - 1))
            }
        }
        // there's no room for their names
        if isSmall { return }
        context.setFillColor(NSColor.labelColor.cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (place, (marker, x, _)) in shown.enumerated() where !marker.label.isEmpty {
            // No name where there's no room for a letter or two of it.
            let room = place + 1 < shown.count ? shown[place + 1].x - x : .infinity
            guard room > 24 else { continue }
            let (line, width) = line(marker.label)
            let isCut = width > room - 16
            if isCut {
                context.saveGState()
                context.clip(to: CGRect(x: x + 8, y: top, width: room - 14, height: rowHeight))
            }
            context.textPosition = CGPoint(x: x + 9, y: top + 18)
            CTLineDraw(line, context)
            if isCut { context.restoreGState() }
        }
    }

    /// Up, along and down, under the marker.
    private func draw(
        _ fades: Fades, length: Double, from x: Double, to end: Double, top: Double, colour: String,
        headroom: Double = 0, strength: Double = 0.3, isOutlined: Bool = false, in context: CGContext
    ) {
        let (low, high) = (top + rowHeight - (isSmall ? 2 : 5), top + (isSmall ? 1 : 4) + headroom)
        let rise = (fades.fadeIn?.seconds ?? 0) / view.perPoint
        let fall = (fades.fadeOut?.seconds ?? 0) / view.perPoint
        let down = x + max(rise, length / view.perPoint)
        guard min(end, down + fall) - x > 1 else { return }
        let isLinear = fades.isLinear == true
        var points = [CGPoint(x: x, y: low)]
        func curve(from start: Double, _ width: Double, isUp: Bool) {
            let steps = isLinear ? 1 : min(16, max(1, Int(width / 3)))
            for step in 0...steps {
                let along = Double(step) / Double(steps)
                let level = Fades.eased(isUp ? along : 1 - along, isLinear: isLinear)
                points.append(CGPoint(x: start + width * along, y: low + (high - low) * level))
            }
        }
        curve(from: x, rise, isUp: true)
        curve(from: down, fall, isUp: false)
        context.saveGState()
        if end < down + fall { context.clip(to: CGRect(x: x, y: top, width: end - x, height: rowHeight)) }
        context.setFillColor(CGColor.hex(colour).copy(alpha: strength)!)
        context.addLines(between: points)
        context.closePath()
        context.fillPath()
        // an eased fade starts so slowly that its fill can't be seen to
        if isOutlined {
            context.setStrokeColor(CGColor.hex(colour))
            context.setLineWidth(1.5)
            context.addLines(between: points)
            context.strokePath()
        }
        context.restoreGState()
    }

    // MARK: Cue stacks

    /// The top of a cue stack is where its patterns are held by.
    private var stripHeight: Double { isSmall ? 3 : 8 }

    /// A bar along the top for each pattern, brighter for the hits that make
    /// it, with a line where it starts again.
    private func drawPatterns(of lane: Lane, top: Double, in context: CGContext) {
        let colour = CGColor.hex(lane.colour)
        for pattern in document.patterns.all where pattern.lane == lane.id {
            let (from, to) = (view.x(pattern.time.seconds), view.x(pattern.end.seconds))
            guard to > 0, from < bounds.width else { continue }
            context.saveGState()
            let whole = CGRect(x: from, y: top + 1, width: max(2, to - from - 1), height: rowHeight - 3)
            context.addPath(
                CGPath(
                    roundedRect: whole, cornerWidth: min(3, whole.width / 2), cornerHeight: 3, transform: nil))
            context.clip()
            context.setFillColor(colour.copy(alpha: 0.1)!)
            context.fill(whole)
            context.setFillColor(colour.copy(alpha: 0.45)!)
            context.fill(CGRect(x: from, y: top + 1, width: whole.width, height: stripHeight - 1))
            let rounds = document.patterns.rounds(of: pattern).map { view.x($0.seconds) }
            if pattern.plays == nil {
                context.setFillColor(colour.copy(alpha: 0.9)!)
                let end = rounds.count > 1 ? rounds[1] : to
                context.fill(CGRect(x: from, y: top + 1, width: end - from, height: stripHeight - 1))
            }
            context.setFillColor(colour.copy(alpha: 0.6)!)
            // too close together they'd be a block
            if rounds.count > 1, rounds[1] - rounds[0] > 4 {
                for x in rounds.dropFirst() where x > -1 && x < bounds.width {
                    context.fill(
                        CGRect(x: (x * scale).rounded() / scale - 0.5, y: top + 1, width: 1, height: rowHeight))
                }
            }
            context.restoreGState()
        }
    }

    /// How far across a hit is, with its fades inside it.
    private func width(of hit: Marker) -> Double { max(2, hit.length / view.perPoint) }

    /// Each is a block for as long as it's on, and paler if it's a repeat.
    private func drawHits(_ shown: [LaneMarkers.Shown], top: Double, of lane: Lane, in context: CGContext) {
        let tried = document.triedFades
        let usual = tried?.own(lane) ?? OwnFades(lane.item)
        let headroom = isSmall ? 3 : stripHeight - 2
        for (place, (marker, x, isChosen)) in shown.enumerated() {
            let colour = marker.colour ?? lane.colour
            var own = tried?.own(marker) ?? OwnFades(marker.item)
            if case .fading(let held, let moved, let isIn) = drag,
                held.id == marker.id || document.chosenMarkers.contains(marker.id)
            {
                own = own.setting(isIn ? moved.fadeIn : moved.fadeOut, isIn: isIn)
            }
            let fades = own.over(usual).at(document.tempo.bpm(at: marker.time.seconds))
            // the next one takes over
            let end = place + 1 < shown.count ? shown[place + 1].x : .infinity
            let area = CGRect(
                x: x, y: top + (isSmall ? 1 : 4) + headroom, width: min(width(of: marker), max(2, end - x)),
                height: rowHeight - (isSmall ? 3 : 9) - headroom)
            let strength = marker.isRepeat ? 0.35 : 0.7
            if fades.isNone {
                context.setFillColor(CGColor.hex(colour).copy(alpha: strength)!)
                context.fill(area)
            } else {
                context.setFillColor(CGColor.hex(colour).copy(alpha: strength * 0.25)!)
                context.fill(area)
                let (hold, fits) = fades.inside(Ticks(seconds: marker.length))
                draw(
                    fits, length: hold.seconds, from: x, to: end, top: top, colour: colour, headroom: headroom,
                    strength: strength, isOutlined: !marker.isRepeat, in: context)
            }
            context.setFillColor(CGColor.hex(colour).copy(alpha: marker.isRepeat ? 0.6 : 1)!)
            context.fill(CGRect(x: x, y: area.minY, width: min(2, area.width), height: area.height))
            if isChosen {
                context.setStrokeColor(NSColor.labelColor.cgColor)
                context.setLineWidth(1.5)
                context.stroke(area.insetBy(dx: 0.75, dy: 0.75))
                if let dots = dots(of: marker, fades) {
                    for dot in [dots.in, dots.out].compactMap({ $0 }) {
                        let dot = CGRect(x: dot.x - 3.5, y: top + dot.y - 3.5, width: 7, height: 7)
                        context.setFillColor(NSColor.labelColor.cgColor)
                        context.fillEllipse(in: dot)
                        context.setStrokeColor(NSColor.windowBackgroundColor.cgColor)
                        context.setLineWidth(1)
                        context.strokeEllipse(in: dot)
                    }
                    if case .fading(let held, let moved, let isIn) = drag, held.id == marker.id,
                        let length = isIn ? moved.fadeIn : moved.fadeOut, let dot = isIn ? dots.in : dots.out
                    {
                        context.setFillColor(NSColor.labelColor.cgColor)
                        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                        context.textPosition = CGPoint(x: dot.x + 8, y: top + 21)
                        CTLineDraw(line(Self.says(length)).line, context)
                    }
                }
            }
        }
        if isSmall { return }
        context.setFillColor(NSColor.labelColor.cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (place, (marker, x, _)) in shown.enumerated() {
            let cue = document.stackCues[marker.id]
            // one of its own is in the label already
            let number = marker.item[.number] == nil ? cue.map { CueNumber.text($0.on) } : nil
            let label = [number, marker.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            let next = place + 1 < shown.count ? shown[place + 1].x : .infinity
            var end = next
            context.setAlpha(marker.isRepeat ? 0.5 : 1)
            // where it starts to go, or after it if there's no room there
            if let off = cue?.off.map({ line(CueNumber.text($0)) }) {
                let hold = document.fades(of: marker).inside(Ticks(seconds: marker.length)).hold
                let after = x + width(of: marker)
                let goes = x + hold.seconds / view.perPoint
                let left = after - goes > off.width + 4 && goes - x > 14 ? goes + 1 : after + 3
                if left + off.width < next - 1 {
                    context.textPosition = CGPoint(x: left, y: top + 21)
                    CTLineDraw(off.line, context)
                    end = left
                }
            }
            let words = line(label)
            guard end - x > min(words.width, 16) + 5 else { continue }
            context.saveGState()
            context.clip(to: CGRect(x: x + 3, y: top, width: end - x - 5, height: rowHeight))
            context.textPosition = CGPoint(x: x + 5, y: top + 21)
            CTLineDraw(words.line, context)
            context.restoreGState()
        }
        context.setAlpha(1)
    }

    /// Something to repeat by: at the end of a pattern, or of what the chosen
    /// hits would be as one.
    private struct Handle {
        var pattern: Pattern
        /// Across, in a lane.
        var place: ClosedRange<Double>
        var isNew: Bool { pattern.id.isEmpty }
        var hasName: Bool { place.upperBound - place.lowerBound > 30 }
    }
    private static let repeatIcon = NSImage(systemSymbolName: "repeat", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))

    private func handles(of lane: Lane) -> [Handle] {
        var found: [Handle] = []
        let patterns = document.patterns.all.filter { $0.lane == lane.id }
        for (place, pattern) in patterns.enumerated() {
            let x = view.x(pattern.end.seconds) + 3
            guard x > 0, x < bounds.width else { continue }
            // out of the way of what comes next
            let next = place + 1 < patterns.count ? view.x(patterns[place + 1].time.seconds) : .infinity
            let hit = document.markers.first { $0.lane == lane.id && $0.time >= pattern.end }
            guard min(next, hit.map { view.x($0.time.seconds) } ?? .infinity) - x > 26 else { continue }
            found.append(Handle(pattern: pattern, place: x...(x + 22)))
        }
        if let new = document.offeredPattern, new.lane == lane.id {
            let (from, to) = (view.x(new.time.seconds), view.x(new.end.seconds))
            if to > 0, from < bounds.width {
                // always in sight, even if the end of the bar isn't
                let width = 20 + line("Repeat").width + 10
                let x = max(3, min(to + 3, bounds.width - width - 4))
                found.append(Handle(pattern: new, place: x...(x + width)))
            }
        }
        return found
    }

    private func drawHandles(of lane: Lane, top: Double, in context: CGContext) {
        if case .drawing(lane.id, let from, let to) = drag {
            let (left, right) = (view.x(min(from, to).seconds), view.x(max(from, to).seconds))
            context.setFillColor(CGColor.hex(lane.colour).copy(alpha: 0.7)!)
            context.fill(
                CGRect(
                    x: left, y: top + 2 + stripHeight, width: max(2, right - left), height: rowHeight - 7 - stripHeight)
            )
            return
        }
        if !document.markers.contains(where: { $0.lane == lane.id }) {
            context.setFillColor(NSColor.secondaryLabelColor.cgColor)
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: 8, y: top + 19)
            CTLineDraw(line("Drag here to draw a hit").line, context)
            return
        }
        guard drag == nil else { return }
        for handle in handles(of: lane) {
            if handle.isNew {
                let (from, to) = (view.x(handle.pattern.time.seconds), view.x(handle.pattern.end.seconds))
                context.saveGState()
                context.setStrokeColor(CGColor.hex(lane.colour))
                context.setLineDash(phase: 0, lengths: [4, 3])
                context.stroke(CGRect(x: from + 0.5, y: top + 1.5, width: max(1, to - from - 1), height: rowHeight - 4))
                context.restoreGState()
            }
            // clear of the dots that fades are dragged by
            let area = CGRect(
                x: handle.place.lowerBound, y: top + stripHeight + 8,
                width: handle.place.upperBound - handle.place.lowerBound, height: 13)
            context.addPath(CGPath(roundedRect: area, cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.setFillColor(CGColor.hex(lane.colour))
            context.fillPath()
            let ink = NSColor(cgColor: CGColor.hex(Colours.onLit)) ?? .black
            if let icon = Self.repeatIcon?.withSymbolConfiguration(.init(paletteColors: [ink])) {
                icon.draw(
                    in: CGRect(
                        x: area.minX + 11 - icon.size.width / 2, y: area.midY - icon.size.height / 2,
                        width: icon.size.width, height: icon.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            if handle.hasName {
                context.setFillColor(ink.cgColor)
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                context.textPosition = CGPoint(x: area.minX + 21, y: area.minY + 10)
                CTLineDraw(line("Repeat").line, context)
            }
        }
    }

    private static func says(_ length: FadeLength) -> String {
        switch length {
        case .beats(let count):
            "\(count.formatted(.number.precision(.fractionLength(0...2)))) \(count == 1 ? "beat" : "beats")"
        case .time(let time): "\(time.seconds.formatted(.number.precision(.fractionLength(0...2)))) s"
        }
    }

    /// What a chosen hit's fades are dragged by, even before it has any: the
    /// corners at its top, as on a clip in an audio editor, pulled inwards. Down
    /// is from the top of its lane.
    func dots(of marker: Marker, _ fades: Fades) -> (in: NSPoint?, out: NSPoint)? {
        guard !isSmall, !marker.isRepeat, document.canEdit, document.chosenMarkers.contains(marker.id) else {
            return nil
        }
        let x = view.x(marker.time.seconds)
        let high = stripHeight + 4
        let (hold, fits) = fades.inside(Ticks(seconds: marker.length))
        var up = x + max(3, (fits.fadeIn?.seconds ?? 0) / view.perPoint)
        var down = min(x + width(of: marker) - 3, x + hold.seconds / view.perPoint)
        // no room for both on a short one
        guard width(of: marker) > 16 else { return (nil, NSPoint(x: down, y: high)) }
        // side by side where the fades meet
        if down - up < 8 { (up, down) = ((up + down) / 2 - 4, (up + down) / 2 + 4) }
        return (NSPoint(x: up, y: high), NSPoint(x: down, y: high))
    }

    /// Which of those is under a point. Lower down, the end of a hit is for how
    /// long it's on.
    private func dot(at point: NSPoint, in lane: Lane) -> (marker: Marker, isIn: Bool)? {
        let y = point.y.truncatingRemainder(dividingBy: rowHeight)
        let near = { (dot: NSPoint) in abs(dot.x - point.x) <= 6 && abs(dot.y - y) <= 6 }
        for marker in document.markers where marker.lane == lane.id && document.chosenMarkers.contains(marker.id) {
            guard let dots = dots(of: marker, document.fades(of: marker)) else { continue }
            if near(dots.out) { return (marker, false) }
            if let dot = dots.in, near(dot) { return (marker, true) }
        }
        return nil
    }

    /// The pattern a point's in, in a cue stack.
    private func pattern(at point: NSPoint) -> Pattern? {
        guard let lane = lane(at: point), lane.isStack else { return nil }
        return document.patterns.all.last {
            $0.lane == lane.id && view.x($0.time.seconds) <= point.x && point.x <= view.x($0.end.seconds) + 3
        }
    }

    /// What a press on a cue stack takes hold of besides its hits.
    private func stackDrag(at point: NSPoint) -> Drag? {
        guard document.canEdit, !isSmall, let lane = lane(at: point), lane.isStack else { return nil }
        if let handle = handles(of: lane).last(where: { $0.place.contains(point.x) }) {
            return .repeating(handle.pattern, from: point, isHandle: true)
        }
        let isStrip = point.y.truncatingRemainder(dividingBy: rowHeight) <= stripHeight + 1
        let hit = isStrip ? nil : marker(at: point)
        if let pattern = pattern(at: point), hit == nil {
            if abs(view.x(pattern.end.seconds) - point.x) <= 6 {
                return .repeating(pattern, from: point, isHandle: false)
            }
            if isStrip { return .sliding(from: point, pattern, by: Ticks(0)) }
        }
        if let hit, width(of: hit) > 12, abs(view.x(hit.time.seconds) + width(of: hit) - point.x) <= 4 {
            return .stretching(hit)
        }
        return nil
    }

    /// Where the ends of a marker's fades can be dragged from, if it's the one
    /// that's chosen and they're clear of its tab.
    func handles(of marker: Marker, _ fades: Fades) -> (in: Double?, out: Double?)? {
        guard !isSmall, !marker.isRepeat, document.canEdit, document.chosenMarkers == [marker.id] else { return nil }
        let x = view.x(marker.time.seconds)
        let up = view.x((marker.time + (fades.fadeIn ?? Ticks(0))).seconds)
        let down = view.x(end(of: marker, fades).seconds)
        return (up - x > 10 ? up : nil, down - x > 10 && fades.fadeOut ?? Ticks(0) > Ticks(0) ? down : nil)
    }

    private func end(of marker: Marker, _ fades: Fades) -> Ticks {
        marker.time + max(fades.fadeIn ?? Ticks(0), Ticks(seconds: marker.length)) + (fades.fadeOut ?? Ticks(0))
    }

    /// Which handle is under a point.
    private func handle(at point: NSPoint) -> (marker: Marker, isIn: Bool)? {
        if let lane = lane(at: point), lane.isStack { return dot(at: point, in: lane) }
        guard document.chosenMarkers.count == 1, let lane = lane(at: point),
            let marker = document.markers.first(where: { document.chosenMarkers.contains($0.id) && $0.lane == lane.id }
            ),
            let handles = handles(of: marker, document.fades(of: marker))
        else { return nil }
        let isHigh = point.y.truncatingRemainder(dividingBy: rowHeight) < rowHeight / 2
        let near = { (x: Double?) in x.map { abs($0 - point.x) <= 6 } ?? false }
        switch (near(handles.in), near(handles.out)) {
        case (true, true): return (marker, isHigh)
        case (true, false): return (marker, true)
        case (false, true): return (marker, false)
        default: return nil
        }
    }

    /// Drawn once for each colour, then stamped: outlining 2,000 of them at once
    /// took a fifth of a second.
    private func tab(_ colour: String, isChosen: Bool) -> CGImage? {
        let edge = isChosen ? NSColor.labelColor.usingColorSpace(.sRGB)?.cgColor : nil
        let key = "\(colour) \(scale) \(isSmall) \(edge?.components ?? [])"
        if let known = tabs[key] { return known }
        let height = rowHeight - 1
        guard
            let context = CGContext(
                data: nil, width: Int(16 * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(CGColor.hex(colour))
        context.fill(CGRect(x: 7.5, y: 0, width: 1, height: height))
        let (left, right, top, side, point) = isSmall ? (4.5, 11.5, 2.0, 6.5, 11.0) : (3, 13, 7, 16, 23)
        context.addLines(between: [
            CGPoint(x: left, y: top), CGPoint(x: right, y: top), CGPoint(x: right, y: side),
            CGPoint(x: 8, y: point), CGPoint(x: left, y: side),
        ])
        context.closePath()
        // a thin dark edge tells ones that are close together apart
        context.setStrokeColor(edge ?? CGColor.hex(Colours.onLit).copy(alpha: 0.4)!)
        context.setLineWidth(edge == nil ? 1 : 2)
        context.setLineJoin(.round)
        context.drawPath(using: .fillStroke)
        tabs[key] = context.makeImage()
        return tabs[key]
    }

    private func line(_ text: String) -> (line: CTLine, width: Double) {
        if let known = lines[text] { return known }
        if lines.count > 5_000 { lines = [:] }
        let made = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11),
                    .init(kCTForegroundColorFromContextAttributeName as String): true,
                ]))
        let known = (made, CTLineGetTypographicBounds(made, nil, nil, nil))
        lines[text] = known
        return known
    }

    private static func area(_ a: NSPoint, _ b: NSPoint) -> NSRect {
        NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    // MARK: Finding

    func lane(at point: NSPoint) -> Lane? {
        let row = Int((point.y / rowHeight).rounded(.down))
        return lanes.indices.contains(row) ? lanes[row] : nil
    }

    /// The same, in any of these.
    private func laneAnywhere(at point: NSPoint) -> Lane? {
        if let lane = lane(at: point) { return lane }
        return others.lazy.compactMap { $0.lane(at: $0.convert(point, from: self)) }.first
    }

    private func drawAll() {
        for part in [self] + others { part.needsDisplay = true }
        for part in document.lineViews.allObjects { part.needsDisplay = true }
    }

    /// How far the chosen markers are being dragged, and to which lane.
    var moving: (by: Ticks, lane: String?)? {
        switch drag {
        case .moving(_, _, let by, let lane): (by, lane)
        case .sliding(_, let pattern, let by) where pattern.plays == nil: (by, nil)
        default: nil
        }
    }

    // MARK: Flashing

    private var flashes = Flashes()

    func flash(_ markers: [Marker]) {
        guard let layer else { return }
        let lanes = lanes
        for marker in markers {
            guard let row = lanes.firstIndex(where: { $0.id == marker.lane }) else { continue }
            let x = view.x(marker.time.seconds)
            guard x > -8, x < bounds.width else { continue }
            var width = 16.0
            if !isSmall, !marker.label.isEmpty {
                // as far as its name is shown
                let next = document.played.first { $0.lane == marker.lane && $0.time > marker.time }
                let room = next.map { view.x($0.time.seconds) - x } ?? .infinity
                if room > 24 { width = min(line(marker.label).width + 20, room - 2) }
            }
            let place = CGRect(
                x: x - 8, y: Double(row) * rowHeight + 2, width: width, height: rowHeight - (isSmall ? 4 : 5))
            flashes.add(place, marker.colour ?? lanes[row].colour, strength: 0.22, to: layer, at: marker.time)
        }
    }

    /// They stay on their markers as the track scrolls.
    private func placeFlashes() { flashes.move { view.x($0.seconds) - 8 } }

    /// The nearest whose tab is under a point, or else whose name is.
    func marker(at point: NSPoint) -> Marker? {
        guard let lane = lane(at: point) else { return nil }
        if lane.isStack {
            // the last to start, of any that are up
            return document.played.last {
                let x = view.x($0.time.seconds)
                return $0.lane == lane.id && x - 3 <= point.x && point.x <= x + max(6, width(of: $0) + 2)
            }
        }
        let here = document.markers.filter { $0.lane == lane.id }
        let nearest = here.min { abs(view.x($0.time.seconds) - point.x) < abs(view.x($1.time.seconds) - point.x) }
        if let nearest, abs(view.x(nearest.time.seconds) - point.x) <= 7 { return nearest }
        guard let before = here.last(where: { view.x($0.time.seconds) < point.x }) else { return nil }
        return !isSmall && point.x < view.x(before.time.seconds) + 9 + line(before.label).width ? before : nil
    }

    // MARK: The mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        dragPlace = point.x
        let adds = !event.modifierFlags.isDisjoint(with: [.shift, .command])
        if !adds, let (marker, isIn) = handle(at: point) {
            drag = .fading(marker, OwnFades(marker.item), isIn: isIn)
            return
        }
        if !adds, let held = stackDrag(at: point) {
            document.work(in: lane(at: point)?.id)
            switch held {
            case .stretching(let hit): if !document.chosenMarkers.contains(hit.id) { document.chosenMarkers = [hit.id] }
            case .repeating(let pattern, _, _), .sliding(_, let pattern, _):
                document.chosenMarkers = Set(document.hits(of: pattern).map(\.id))
            default: break
            }
            drag = held
            return
        }
        guard let marker = marker(at: point) else {
            if event.clickCount == 2, let lane = lane(at: point), document.canEdit {
                document.work(in: lane.id)
                document.addMarker(at: view.seconds(point.x), in: lane.id)
                if let added = document.markers.first(where: { document.chosenMarkers.contains($0.id) }) {
                    edit(added)
                }
                return
            }
            if !adds { document.chosenMarkers = [] }
            pressed = point
            return
        }
        document.work(in: marker.lane)
        if adds {
            document.chosenMarkers.formSymmetricDifference([marker.id])
        } else if !document.chosenMarkers.contains(marker.id) {
            document.chosenMarkers = [marker.id]
        }
        if event.clickCount == 2 { return edit(document.original(marker), at: marker.time) }
        if document.canEdit, document.chosenMarkers.contains(marker.id) {
            drag = .moving(from: point, held: marker, by: Ticks(0), lane: nil)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        dragged(event)
        guard drag != nil, dragPlace != nil else { return stopScrolling() }
        lastDrag = event
        if edgeSpeed(event) == 0 { return stopScrolling() }
        guard scrolling == nil else { return }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scrollAtEdge() }
        }
        RunLoop.main.add(timer, forMode: .common)
        scrolling = timer
    }

    /// How many points to scroll in each frame, faster the further past the edge
    /// it is. It has to have been dragged that way, so pressing something near
    /// the edge doesn't.
    func edgeSpeed(_ event: NSEvent) -> Double {
        guard let from = dragPlace else { return 0 }
        let x = x(of: event)
        let edge = 28.0
        if x > bounds.width - edge, x > from { return min(24, (x - bounds.width + edge) / 4) }
        if x < edge, x < from { return max(-24, (x - edge) / 4) }
        return 0
    }

    /// One frame of it, with what's held staying under the pointer.
    func scrollAtEdge() {
        guard let event = lastDrag, drag != nil else { return stopScrolling() }
        let was = view.start
        view.scroll(edgeSpeed(event))
        let by = (view.start - was) / view.perPoint
        guard by != 0 else { return }
        switch drag {
        case .moving(var from, let held, let moved, let lane):
            from.x -= by
            drag = .moving(from: from, held: held, by: moved, lane: lane)
        case .choosing(var from, let to, let before):
            from.x -= by
            drag = .choosing(from: from, to: to, before: before)
        case .repeating(let pattern, var from, let isHandle):
            from.x -= by
            drag = .repeating(pattern, from: from, isHandle: isHandle)
        case .sliding(var from, let pattern, let moved):
            from.x -= by
            drag = .sliding(from: from, pattern, by: moved)
        default: break
        }
        dragged(event)
    }

    private func stopScrolling() {
        scrolling?.invalidate()
        scrolling = nil
    }

    private func dragged(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let pressed, abs(point.x - pressed.x) + abs(point.y - pressed.y) > 3 {
            if let lane = lane(at: pressed), lane.isStack, !isSmall, document.canEdit,
                event.modifierFlags.isDisjoint(with: [.shift, .command])
            {
                let start = document.snap(Ticks(seconds: max(0, view.seconds(pressed.x))), within: 6 * view.perPoint)
                document.work(in: lane.id)
                drag = .drawing(lane: lane.id, from: start, to: start)
            } else {
                drag = .choosing(from: pressed, to: point, before: document.chosenMarkers)
            }
            self.pressed = nil
        }
        switch drag {
        case .moving(let from, let held, let by, let lane):
            // A click that slips a little isn't a move.
            if by == Ticks(0), lane == nil, abs(point.x - from.x) + abs(point.y - from.y) < 4 { return }
            var time = held.time + Ticks(seconds: (point.x - from.x) * view.perPoint)
            if !event.modifierFlags.contains(.command) { time = document.snap(time, within: 6 * view.perPoint) }
            let chosen = document.markers.filter { document.chosenMarkers.contains($0.id) }
            let isOneLane = chosen.allSatisfy { $0.lane == held.lane }
            drag = .moving(
                from: from, held: held, by: document.limit(time - held.time),
                lane: isOneLane ? laneAnywhere(at: point)?.id : nil)
            if !document.patterns.all.isEmpty, case .moving(_, _, let by, _) = drag {
                document.dragged = Dragged(markers: document.chosenMarkers, by: by)
            }
        case .stretching(let hit):
            var end = Ticks(seconds: view.seconds(point.x))
            if !event.modifierFlags.contains(.command) { end = document.snap(end, within: 6 * view.perPoint) }
            document.dragged = Dragged(
                markers: document.chosenMarkers, length: max(Ticks(seconds: 0.02), end - hit.time))
        case .drawing(let lane, let from, _):
            var to = Ticks(seconds: max(0, view.seconds(point.x)))
            if !event.modifierFlags.contains(.command) { to = document.snap(to, within: 6 * view.perPoint) }
            drag = .drawing(lane: lane, from: from, to: to)
        case .repeating(var pattern, let from, _):
            if document.dragged == nil, abs(point.x - from.x) < 4 { return }
            var end = pattern.end + Ticks(seconds: (point.x - from.x) * view.perPoint)
            if !event.modifierFlags.contains(.command) {
                end = document.snapEnd(end, of: pattern, within: 6 * view.perPoint)
            }
            pattern.end = max(end, document.leastEnd(of: pattern))
            document.dragged = Dragged(pattern: pattern)
        case .sliding(let from, let pattern, let by):
            if by == Ticks(0), abs(point.x - from.x) < 4 { return }
            var time = max(Ticks(0), pattern.time + Ticks(seconds: (point.x - from.x) * view.perPoint))
            if !event.modifierFlags.contains(.command) { time = document.snap(time, within: 6 * view.perPoint) }
            var moved = pattern
            (moved.time, moved.end) = (time, pattern.end + (time - pattern.time))
            drag = .sliding(from: from, pattern, by: time - pattern.time)
            document.dragged = Dragged(
                markers: pattern.plays == nil ? document.chosenMarkers : [], by: time - pattern.time, pattern: moved)
        case .choosing(let from, _, let before):
            drag = .choosing(from: from, to: point, before: before)
            let area = Self.area(from, point)
            // How far down each lane is, those in the others too.
            var tops: [String: Double] = [:]
            var bottoms: [String: Double] = [:]
            for part in [self] + others {
                let top = convert(NSPoint.zero, from: part).y
                for (row, lane) in part.lanes.enumerated() {
                    tops[lane.id] = top + Double(row) * part.rowHeight
                    bottoms[lane.id] = tops[lane.id]! + part.rowHeight
                }
            }
            let inside = document.markers.filter { marker in
                guard let top = tops[marker.lane], let bottom = bottoms[marker.lane] else { return false }
                let x = view.x(marker.time.seconds)
                return x >= area.minX && x <= area.maxX && top < area.maxY && bottom > area.minY
            }
            document.chosenMarkers = before.union(inside.map(\.id))
        case .fading(let marker, var fades, let isIn):
            var time = max(marker.time, Ticks(seconds: view.seconds(point.x)))
            // Command is anywhere
            let least = event.modifierFlags.contains(.command) ? nil : 8 * view.perPoint
            let whole = fades.over(document.ownFades(ofLane: marker.lane))
                .at(document.tempo.bpm(at: marker.time.seconds))
            var long: Ticks
            if lanes.first(where: { $0.id == marker.lane })?.isStack == true {
                // inside it, up to where the other one is
                let length = Ticks(seconds: marker.length)
                time = min(time, marker.time + length)
                long = isIn ? time - marker.time : marker.time + length - time
                long = min(long, length - min(length, (isIn ? whole.fadeOut : whole.fadeIn) ?? Ticks(0)))
            } else if isIn {
                long = time - marker.time
            } else {
                var none = whole
                none.fadeOut = nil
                long = time - end(of: marker, none)
            }
            fades = fades.setting(document.fadeLength(max(Ticks(0), long), at: marker.time, least: least), isIn: isIn)
            drag = .fading(marker, fades, isIn: isIn)
        case nil: break
        }
        drawAll()
    }

    override func mouseUp(with event: NSEvent) {
        stopScrolling()
        (lastDrag, dragPlace) = (nil, nil)
        if let pressed {
            if let lane = lane(at: pressed) { document.work(in: lane.id) }
            document.transport.seek(to: min(max(0, view.seconds(pressed.x)), document.length))
        }
        if case .moving(_, _, let by, let lane) = drag, by != Ticks(0) || lane != nil {
            document.moveMarkers(by: by, to: lane)
        }
        if case .fading(let marker, let fades, let isIn) = drag, fades != OwnFades(marker.item) {
            document.setFade(isIn ? fades.fadeIn : fades.fadeOut, isIn: isIn)
        }
        let dragged = document.dragged
        let held = drag
        pressed = nil
        drag = nil
        document.dragged = nil
        switch held {
        case .stretching: if let length = dragged?.length { document.setLength(length, of: document.chosenMarkers) }
        case .repeating(let pattern, _, let isHandle):
            let end = dragged?.pattern?.end
            if pattern.id.isEmpty {
                document.repeatChosen(to: end)
            } else if let end {
                document.setEnd(end, of: pattern)
            } else if isHandle {
                document.repeatOnceMore(pattern)
            }
        case .drawing(let lane, let from, let to): document.addHit(from: min(from, to), to: max(from, to), in: lane)
        case .sliding(_, let pattern, let by): document.slide(pattern, by: by)
        default: break
        }
        drawAll()
    }

    // MARK: The pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self))
    }

    override func mouseMoved(with event: NSEvent) { pointer(at: convert(event.locationInWindow, from: nil)).set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    /// Says what a press on a cue stack would do.
    func pointer(at point: NSPoint) -> NSCursor {
        guard document.canEdit, !isSmall, let lane = lane(at: point), lane.isStack else { return .arrow }
        if handle(at: point) != nil { return .resizeLeftRight }
        switch stackDrag(at: point) {
        case .repeating, .stretching: return .resizeLeftRight
        case .sliding: return .openHand
        default: return marker(at: point) == nil ? .crosshair : .arrow
        }
    }

    // MARK: Its menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let patterned = document.canEdit ? pattern(at: point) : nil
        let patternItems =
            patterned.map { document.menuItems(for: $0, at: Ticks(seconds: view.seconds(point.x))) } ?? []
        let menu = NSMenu()
        guard let marker = marker(at: point) else {
            menu.items = patternItems
            return patternItems.isEmpty ? nil : menu
        }
        if !document.chosenMarkers.contains(marker.id) { document.chosenMarkers = [marker.id] }
        menuTime = marker.time
        let edit = NSMenuItem(title: "Edit…", action: #selector(editMarker(_:)), keyEquivalent: "")
        let move = NSMenuItem(title: "Move to Lane", action: nil, keyEquivalent: "")
        move.submenu = NSMenu()
        for lane in document.lanes {
            let item = NSMenuItem(title: lane.name, action: #selector(moveToLane(_:)), keyEquivalent: "")
            item.representedObject = lane.id
            item.target = self
            move.submenu?.addItem(item)
        }
        move.submenu?.addItem(.separator())
        move.submenu?.addItem(ActionItem("New Lane") { [document] in document.moveMarkersToNewLane() })
        let fades = NSMenuItem(title: "Fades…", action: #selector(editFades(_:)), keyEquivalent: "")
        let snap = NSMenuItem(title: "Snap to", action: nil, keyEquivalent: "")
        snap.submenu = NSMenu()
        for (title, step) in [("Grid", nil), ("Beats", .beats(1)), ("Half Beats", .beats(2))]
            as [(String, TempoMap.Step?)]
        {
            snap.submenu?.addItem(ActionItem(title) { [document] in document.snapMarkersToGrid(step) })
        }
        snap.isHidden = document.tempo.isEmpty
        fades.representedObject = marker.id
        menu.items = [
            edit, fades, snap, move, .separator(),
            NSMenuItem(title: "Delete", action: #selector(delete(_:)), keyEquivalent: ""),
        ]
        for item in menu.items { item.target = self }
        if document.canEdit, OwnFades(document.original(marker).item) != OwnFades() {
            menu.insertItem(
                ActionItem("Use Its Fades for the Lane") { [document] in
                    document.useFadesForLane(document.original(marker))
                }, at: 2)
        }
        if !patternItems.isEmpty {
            menu.items += [.separator()] + patternItems
        } else if document.canRepeat {
            menu.insertItem(ActionItem("Repeat as a Pattern") { [document] in document.repeatChosen() }, at: 4)
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectAll(_:)): !document.markers.isEmpty
        case #selector(editMarker(_:)): document.canEdit && document.chosenMarkers.count == 1
        default: document.canEdit && !document.chosenMarkers.isEmpty
        }
    }

    @objc private func moveToLane(_ item: NSMenuItem) {
        if let lane = item.representedObject as? String { document.moveMarkers(by: Ticks(0), to: lane) }
    }

    /// Those of all the chosen markers, starting from the one that was clicked.
    @objc private func editFades(_ item: NSMenuItem) {
        guard let marker = document.markers.first(where: { $0.id == item.representedObject as? String }),
            let row = lanes.firstIndex(where: { $0.id == marker.lane })
        else { return }
        showDetails(
            at: NSRect(
                x: view.x((menuTime ?? marker.time).seconds) - 5, y: Double(row) * rowHeight + 7, width: 10, height: 16)
        ) { [document] close in
            FadesPopover(
                fades: OwnFades(marker.item), lane: OwnFades(lanes[row].item),
                bpm: document.tempo.bpm(at: marker.time.seconds), close: close,
                attempt: { [chosen = document.chosenMarkers] fades in
                    document.triedFades = fades.map { TriedFades(whose: .markers(chosen), fades: $0) }
                }
            ) { document.setFades($0) }
        }
    }

    @objc func editMarker(_ sender: Any?) {
        if let marker = document.markers.first(where: { document.chosenMarkers.contains($0.id) }) {
            ([self] + others).first { $0.lanes.contains { $0.id == marker.lane } }?.edit(marker)
        }
    }

    /// By its place, or by one of its repeats.
    private func edit(_ marker: Marker, at place: Ticks? = nil) {
        guard document.canEdit, let row = lanes.firstIndex(where: { $0.id == marker.lane }), window != nil else {
            return
        }
        let x = view.x((place ?? marker.time).seconds)
        showDetails(at: NSRect(x: x - 5, y: Double(row) * rowHeight + 7, width: 10, height: 16)) { close in
            Details(
                name: marker.name, time: marker.time, tempo: document.tempo, number: marker.item[.number] ?? "",
                note: marker.item[.note] ?? "", sends: marker.item[.sends] ?? "", fades: OwnFades(marker.item),
                lane: OwnFades(lanes[row].item),
                attempt: { [document] fades in
                    document.triedFades = fades.map { TriedFades(whose: .markers([marker.id]), fades: $0) }
                }, close: close
            ) { [document] in
                document.change(
                    marker, name: $0.name, number: $0.number ?? "", note: $0.note ?? "", sends: $0.sends,
                    fades: $0.fades, time: $0.time)
            }
        }
    }

    // MARK: VoiceOver

    private var patternElements: [Any] {
        document.patterns.all.compactMap { pattern in
            guard let row = lanes.firstIndex(where: { $0.id == pattern.lane }) else { return nil }
            let (from, to) = (max(0, view.x(pattern.time.seconds)), min(bounds.width, view.x(pattern.end.seconds)))
            guard to > from else { return nil }
            let count = document.patterns.rounds(of: pattern).count
            return element(
                "Pattern, \(count) times from \(text(pattern.time)), \(lanes[row].name)",
                NSRect(x: from, y: Double(row) * rowHeight, width: to - from, height: stripHeight))
        }
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        patternElements
            + document.markers.prefix(1_000).compactMap { marker in
                guard let row = lanes.firstIndex(where: { $0.id == marker.lane }) else { return nil }
                let x = view.x(marker.time.seconds)
                guard x >= 0, x <= bounds.width else { return nil }
                let name = marker.label.isEmpty ? "Marker" : marker.label
                return element(
                    "\(name), \(text(marker.time)), \(lanes[row].name)",
                    NSRect(x: x - 5, y: Double(row) * rowHeight, width: 10, height: rowHeight))
            }
    }
}

struct Lanes: View {
    let document: Document
    let place: Document.LanePlace

    var body: some View {
        let view = document.view
        // so it's drawn again when any of these change
        let _ = (
            document.markers.count, document.chosenMarkers, document.chosenLane, document.isSmall(place),
            document.triedFades?.fades,
            document.lanes(at: place).map { OwnFades($0.item) }, document.tempo,
            document.patterns.all, document.repeats.count, document.lanes(at: place).map(\.isStack)
        )
        Part(place: [view.start, view.perPoint, view.length]) {
            LanesView(document)
        } update: {
            $0.place = place
            $0.refresh()
        }
    }
}

/// The lanes in one place, with their names beside them.
struct LaneRows: View {
    let document: Document
    let place: Document.LanePlace
    var indent = 10.0

    var body: some View {
        let all = document.lanes(at: place)
        let lanes = all.filter { !$0.isCurve }
        let curves = all.filter(\.isCurve)
        let isSmall = document.isSmall(place)
        let height = isSmall ? LanesView.smallHeight : LanesView.fullHeight
        if !lanes.isEmpty {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(lanes) { lane in
                        LaneHeader(document: document, lane: lane, group: lanes, indent: indent, isSmall: isSmall)
                            .frame(height: height)
                    }
                }
                .frame(width: TrackView.headerWidth)
                Lanes(document: document, place: place)
            }
            .frame(height: Double(lanes.count) * height)
        }
        ForEach(curves) { lane in
            HStack(spacing: 0) {
                LaneHeader(document: document, lane: lane, group: curves, indent: indent, isSmall: isSmall)
                    .frame(width: TrackView.headerWidth)
                CurveLane(document: document, lane: lane, isSmall: isSmall)
            }
            .frame(height: isSmall ? CurveView.smallHeight : CurveView.height)
        }
    }
}

/// A lane's name and colour, beside it.
struct LaneHeader: View {
    let document: Document
    let lane: Lane
    /// Those it's shown with.
    let group: [Lane]
    let indent: Double
    var isSmall = false
    @State private var isRenaming = false
    @State private var isFading = false

    private var number: Int { (document.lanes.firstIndex { $0.id == lane.id } ?? 0) + 1 }

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: lane.colour)).frame(
                width: isSmall ? 8 : 12, height: isSmall ? 8 : 12
            )
            .frame(width: 18)
            Name(text: lane.name, isEditing: $isRenaming) { document.rename(lane.item, to: $0) }
                .font(isSmall ? .caption2 : .body)
            Spacer(minLength: 4)
            // Beside its stem it doesn't need saying.
            if document.place(of: lane) == .top {
                let type = document.stemTypes.first { $0.id == lane.item[.stemType] }
                if let name = lane.item[.below].flatMap(Document.stemName) ?? type?.name {
                    StemIcon.image(type?.icon ?? "waveform").foregroundStyle(.secondary)
                        .help("Goes with \(name), which this track doesn't have")
                }
            }
            if lane.isStack {
                Image(systemName: "square.stack").font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("Cue stack").help("Hits that go on and off")
            }
            if lane.isCurve, !isSmall { CurveMeter(document: document, lane: lane) }
            let count = document.played.count { $0.lane == lane.id }
            if count > 0 {
                Text("\(count)").font((isSmall ? Font.caption2 : .caption).monospacedDigit()).foregroundStyle(
                    .secondary
                )
                .accessibilityLabel(count == 1 ? "1 marker" : "\(count) markers")
            }
        }
        .padding(.leading, indent).padding(.trailing, 10)
        .frame(maxHeight: .infinity)
        .background(LaneFlash(document: document, lane: lane.id, colour: lane.colour))
        .background(lane.id == document.chosenLane ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        .contentShape(Rectangle())
        .help(number <= 9 ? "Press \(number) to add a \(lane.isCurve ? "point" : "marker") here" : "")
        .simultaneousGesture(TapGesture().onEnded { document.work(in: lane.id) })
        .arranges(.lane(lane.id), in: document)
        .arranged(.lane(lane.id), in: document)
        .contextMenu {
            Button("Rename") { isRenaming = true }
            if lane.item[.stemType] == nil {
                Menu("Colour") {
                    ForEach(Colours.lanes, id: \.1) { name, colour in
                        Button {
                            document.setColour(colour, of: lane)
                        } label: {
                            Label {
                                Text(name)
                            } icon: {
                                Image(systemName: "circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(Color(hex: colour))
                            }
                        }
                    }
                }
            }
            Menu("Link to Stem") {
                Button("None") { document.unlink(lane) }
                    .disabled(lane.item[.stemType] == nil && [nil, "top"].contains(lane.item[.below]))
                Divider()
                // this track's own, and then types it has none of
                let place = document.place(of: lane)
                ForEach(document.stemRows.flatMap(\.stems)) { stem in
                    Toggle(
                        isOn: Binding(get: { place == .stem(stem.id) }, set: { _ in document.link(lane, to: stem) })
                    ) {
                        Label {
                            Text(stem.name)
                        } icon: {
                            StemIcon.image(stem.icon)
                        }
                    }
                    .disabled(document.beside(.stem(stem.id)) == nil)
                }
                let here = Set(document.stems.compactMap { $0.type?.id })
                Menu("Another Type") {
                    ForEach(document.stemTypes.filter { !here.contains($0.id) }, id: \.id) { type in
                        Button(type.name, stem: type.icon) { document.follow(type, lane: lane) }
                    }
                }
            }
            if lane.isCurve {
                Button("Select All Points") {
                    document.chosenPoints = Set(document.curves[lane.id, default: []].map(\.id))
                }
                .disabled(document.curves[lane.id] == nil)
            } else {
                Toggle("Cue Stack", isOn: Binding(get: { lane.isStack }, set: { document.setStack($0, lane) }))
                    .disabled(lane.isStack && document.hasPatterns(lane))
                if !document.hasContents(lane) { Button("Make It a Curve") { document.setCurve(lane) } }
                Button("Fades…") { isFading = true }
            }
            Button("MIDI and OSC Cues…") { document.exchange = .cues }
            Divider()
            Button("Move Up") { document.move(lane, by: -1) }.disabled(lane.id == group.first?.id)
            Button("Move Down") { document.move(lane, by: 1) }.disabled(lane.id == group.last?.id)
            Divider()
            Button("Remove Lane from All Tracks", role: .destructive) { document.remove(lane.item) }
        }
        .popover(isPresented: $isFading, arrowEdge: .trailing) {
            FadesPopover(
                fades: OwnFades(lane.item), bpm: document.tempo.bpm(at: document.transport.position),
                close: { isFading = false },
                attempt: { document.triedFades = $0.map { TriedFades(whose: .lane(lane.id), fades: $0) } }
            ) { document.setFades($0, of: lane) }
        }
        .disabled(!document.canEdit)
        .onChange(of: document.laneToName, initial: true) {
            guard document.laneToName == lane.id else { return }
            document.laneToName = nil
            isRenaming = true
        }
    }
}
