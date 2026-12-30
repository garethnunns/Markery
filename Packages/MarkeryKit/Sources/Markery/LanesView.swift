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
    }

    private var drag: Drag?
    /// Pressed on nothing: a click moves the playhead, a drag chooses.
    private var pressed: NSPoint?
    private var tabs: [String: CGImage] = [:]
    /// Laying out text is most of the work of drawing it.
    private var lines: [String: (line: CTLine, width: Double)] = [:]

    /// Which of the lanes these are, or nil for all of them.
    var place: Document.LanePlace?
    private var isSmall: Bool { place.map(document.isCollapsed) ?? false }
    private var rowHeight: Double { isSmall ? Self.smallHeight : Self.fullHeight }
    private var lanes: [Lane] { place.map(document.lanes(at:)) ?? document.lanes }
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
            guard let shown = rows.shown[lane.id] else { continue }
            draw(shown, top: Double(row) * rowHeight, colour: lane.colour, in: context)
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
        _ shown: [LaneMarkers.Shown], top: Double, colour: String, in context: CGContext
    ) {
        for (marker, x, isChosen) in shown {
            let colour = marker.colour ?? colour
            if marker.length > 0 {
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
        if case .moving(_, _, let by, let lane) = drag { (by, lane) } else { nil }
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
                let next = document.markers.first { $0.lane == marker.lane && $0.time > marker.time }
                let room = next.map { view.x($0.time.seconds) - x } ?? .infinity
                if room > 24 { width = min(line(marker.label).width + 20, room - 2) }
            }
            let place = CGRect(
                x: x - 8, y: Double(row) * rowHeight + 2, width: width, height: rowHeight - (isSmall ? 4 : 5))
            flashes.add(place, marker.colour ?? lanes[row].colour, strength: 0.22, to: layer, at: marker.time)
        }
    }

    /// They stay on their markers as the song scrolls.
    private func placeFlashes() { flashes.move { view.x($0.seconds) - 8 } }

    /// The nearest whose tab is under a point, or else whose name is.
    func marker(at point: NSPoint) -> Marker? {
        guard let lane = lane(at: point) else { return nil }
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
        let adds = !event.modifierFlags.isDisjoint(with: [.shift, .command])
        guard let marker = marker(at: point) else {
            if event.clickCount == 2, let lane = lane(at: point), document.canEdit {
                document.chosenLane = lane.id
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
        document.chosenLane = marker.lane
        if adds {
            document.chosenMarkers.formSymmetricDifference([marker.id])
        } else if !document.chosenMarkers.contains(marker.id) {
            document.chosenMarkers = [marker.id]
        }
        if event.clickCount == 2 { return edit(marker) }
        if document.canEdit, document.chosenMarkers.contains(marker.id) {
            drag = .moving(from: point, held: marker, by: Ticks(0), lane: nil)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let pressed, abs(point.x - pressed.x) + abs(point.y - pressed.y) > 3 {
            drag = .choosing(from: pressed, to: point, before: document.chosenMarkers)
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
        case nil: break
        }
        drawAll()
    }

    override func mouseUp(with event: NSEvent) {
        if let pressed {
            if let lane = lane(at: pressed) { document.chosenLane = lane.id }
            document.transport.seek(to: min(max(0, view.seconds(pressed.x)), document.length))
        }
        if case .moving(_, _, let by, let lane) = drag, by != Ticks(0) || lane != nil {
            document.moveMarkers(by: by, to: lane)
        }
        pressed = nil
        drag = nil
        drawAll()
    }

    // MARK: Its menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard let marker = marker(at: point) else { return nil }
        if !document.chosenMarkers.contains(marker.id) { document.chosenMarkers = [marker.id] }
        let menu = NSMenu()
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
        menu.items = [
            edit, move, .separator(), NSMenuItem(title: "Delete", action: #selector(delete(_:)), keyEquivalent: ""),
        ]
        for item in menu.items { item.target = self }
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

    @objc func editMarker(_ sender: Any?) {
        if let marker = document.markers.first(where: { document.chosenMarkers.contains($0.id) }) {
            ([self] + others).first { $0.lanes.contains { $0.id == marker.lane } }?.edit(marker)
        }
    }

    private func edit(_ marker: Marker) {
        guard document.canEdit, let row = lanes.firstIndex(where: { $0.id == marker.lane }), window != nil else {
            return
        }
        let x = view.x(marker.time.seconds)
        showDetails(at: NSRect(x: x - 5, y: Double(row) * rowHeight + 7, width: 10, height: 16)) { close in
            Details(
                name: marker.name, time: marker.time, tempo: document.tempo, number: marker.item[.number] ?? "",
                note: marker.item[.note] ?? "", sends: marker.item[.sends] ?? "", close: close
            ) { [document] in
                document.change(
                    marker, name: $0.name, number: $0.number ?? "", note: $0.note ?? "", sends: $0.sends, time: $0.time)
            }
        }
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        document.markers.prefix(1_000).compactMap { marker in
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
        let _ = (document.markers.count, document.chosenMarkers, document.chosenLane, document.lanes(at: place).count)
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
        let lanes = document.lanes(at: place)
        let isSmall = document.isCollapsed(place)
        let height = isSmall ? LanesView.smallHeight : LanesView.fullHeight
        if !lanes.isEmpty {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ForEach(lanes) { lane in
                        LaneHeader(document: document, lane: lane, group: lanes, indent: indent, isSmall: isSmall)
                            .frame(height: height)
                    }
                }
                .frame(width: SongView.headerWidth)
                Lanes(document: document, place: place)
            }
            .frame(height: Double(lanes.count) * height)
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
                        .help("Goes with \(name), which this song doesn't have")
                }
            }
            let count = document.markers.count { $0.lane == lane.id }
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
        .help(number <= 9 ? "Press \(number) to add a marker here" : "")
        .simultaneousGesture(TapGesture().onEnded { document.chosenLane = lane.id })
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
                // this song's own, and then types it has none of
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
            Button("MIDI and OSC Cues…") { document.exchange = .cues }
            Divider()
            Button("Move Up") { document.move(lane, by: -1) }.disabled(lane.id == group.first?.id)
            Button("Move Down") { document.move(lane, by: 1) }.disabled(lane.id == group.last?.id)
            Divider()
            Button("Remove Lane from All Songs", role: .destructive) { document.remove(lane.item) }
        }
        .disabled(!document.canEdit)
        .onChange(of: document.laneToName, initial: true) {
            guard document.laneToName == lane.id else { return }
            document.laneToName = nil
            isRenaming = true
        }
    }
}
