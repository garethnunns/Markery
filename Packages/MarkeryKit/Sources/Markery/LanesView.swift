import AppKit
import MarkeryModel
import SwiftUI

/// The lanes and their markers.
final class LanesView: TimelinePart, NSMenuItemValidation, NSPopoverDelegate {
    static let rowHeight = 30.0

    private enum Drag {
        /// Moving the chosen markers: how far, and to which lane if they're all
        /// from one.
        case moving(from: NSPoint, held: Marker, by: Ticks, lane: String?)
        case choosing(from: NSPoint, to: NSPoint, before: Set<String>)
    }

    private var drag: Drag?
    /// Pressed on nothing: a click moves the playhead, a drag chooses.
    private var pressed: NSPoint?
    private var popover: NSPopover?
    private var tabs: [String: CGImage] = [:]
    /// Laying out text is most of the work of drawing it.
    private var lines: [String: (line: CTLine, width: Double)] = [:]

    private var lanes: [Lane] { document.lanes }

    // MARK: Drawing

    override init(_ document: Document) {
        super.init(document)
        // Filled in on another thread, so a lot of markers don't hold up a drag.
        layer?.drawsAsynchronously = true
    }

    func refresh() {
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    override func draw(_ dirty: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // The tabs are drawn at the size they are.
        context.interpolationQuality = .none
        var moved = Ticks(0)
        var movedTo: String?
        if case .moving(_, _, let by, let lane) = drag { (moved, movedTo) = (by, lane) }

        for (row, lane) in lanes.enumerated() {
            let top = Double(row) * Self.rowHeight
            let colour = CGColor.hex(lane.colour)
            context.setFillColor(colour.copy(alpha: lane.id == document.chosenLane ? 0.12 : 0.05)!)
            context.fill(CGRect(x: 0, y: top, width: bounds.width, height: Self.rowHeight - 1))
        }
        var rows: [String: [(marker: Marker, x: Double, isChosen: Bool)]] = [:]
        for marker in document.markers {
            let isChosen = document.chosenMarkers.contains(marker.id)
            let x = view.x((isChosen ? marker.time + moved : marker.time).seconds)
            guard x + marker.length / view.perPoint > -400, x < bounds.width + 10 else { continue }
            rows[isChosen ? movedTo ?? marker.lane : marker.lane, default: []].append((marker, x, isChosen))
        }
        for (row, lane) in lanes.enumerated() {
            guard var shown = rows[lane.id] else { continue }
            if moved != Ticks(0) || movedTo != nil { shown.sort { $0.x < $1.x } }
            draw(shown, top: Double(row) * Self.rowHeight, colour: lane.colour, in: context)
        }
        if case .choosing(let from, let to, _) = drag {
            let area = Self.area(from, to)
            context.setFillColor(NSColor.selectedContentBackgroundColor.withAlphaComponent(0.2).cgColor)
            context.fill(area)
            context.setStrokeColor(NSColor.selectedContentBackgroundColor.cgColor)
            context.stroke(area.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    /// Each is a tab with a point that says exactly where, as in Markery's logo.
    private func draw(
        _ shown: [(marker: Marker, x: Double, isChosen: Bool)], top: Double, colour: String, in context: CGContext
    ) {
        for (marker, x, isChosen) in shown {
            let colour = marker.colour ?? colour
            if marker.length > 0 {
                context.setFillColor(CGColor.hex(colour).copy(alpha: 0.25)!)
                context.fill(
                    CGRect(x: x, y: top + 4, width: marker.length / view.perPoint, height: Self.rowHeight - 9))
            }
            if let tab = tab(colour, isChosen: isChosen) {
                // on a whole pixel, so it stays sharp
                let left = (x * scale).rounded() / scale - 8
                context.draw(tab, in: CGRect(x: left, y: top, width: 16, height: Self.rowHeight - 1))
            }
        }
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
                context.clip(to: CGRect(x: x + 8, y: top, width: room - 14, height: Self.rowHeight))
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
        let key = "\(colour) \(scale) \(edge?.components ?? [])"
        if let known = tabs[key] { return known }
        let height = Self.rowHeight - 1
        guard
            let context = CGContext(
                data: nil, width: Int(16 * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(CGColor.hex(colour))
        context.fill(CGRect(x: 7.5, y: 0, width: 1, height: height))
        context.addLines(between: [
            CGPoint(x: 3, y: 7), CGPoint(x: 13, y: 7), CGPoint(x: 13, y: 16), CGPoint(x: 8, y: 23),
            CGPoint(x: 3, y: 16),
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

    private var scale: Double { Double(window?.backingScaleFactor ?? 2) }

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
        let row = Int((point.y / Self.rowHeight).rounded(.down))
        return lanes.indices.contains(row) ? lanes[row] : nil
    }

    /// The nearest whose tab is under a point, or else whose name is.
    func marker(at point: NSPoint) -> Marker? {
        guard let lane = lane(at: point) else { return nil }
        let here = document.markers.filter { $0.lane == lane.id }
        let nearest = here.min { abs(view.x($0.time.seconds) - point.x) < abs(view.x($1.time.seconds) - point.x) }
        if let nearest, abs(view.x(nearest.time.seconds) - point.x) <= 7 { return nearest }
        guard let before = here.last(where: { view.x($0.time.seconds) < point.x }) else { return nil }
        return point.x < view.x(before.time.seconds) + 9 + line(before.label).width ? before : nil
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
            if !event.modifierFlags.contains(.command) { time = snapped(time) }
            let chosen = document.markers.filter { document.chosenMarkers.contains($0.id) }
            let isOneLane = chosen.allSatisfy { $0.lane == held.lane }
            drag = .moving(
                from: from, held: held, by: document.limit(time - held.time),
                lane: isOneLane ? self.lane(at: point)?.id : nil)
        case .choosing(let from, _, let before):
            drag = .choosing(from: from, to: point, before: before)
            let area = Self.area(from, point)
            let rows = Dictionary(uniqueKeysWithValues: lanes.enumerated().map { ($1.id, Double($0)) })
            let inside = document.markers.filter { marker in
                let x = view.x(marker.time.seconds)
                let top = rows[marker.lane]! * Self.rowHeight
                return x >= area.minX && x <= area.maxX && top < area.maxY && top + Self.rowHeight > area.minY
            }
            document.chosenMarkers = before.union(inside.map(\.id))
        case nil: break
        }
        needsDisplay = true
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
        needsDisplay = true
    }

    /// To the playhead, or a marker that isn't being moved, within a few
    /// points. ⌘ stops it.
    private func snapped(_ time: Ticks) -> Ticks {
        let still = document.markers.filter { !document.chosenMarkers.contains($0.id) }.map(\.time)
        let near = (still + [Ticks(seconds: document.transport.position)]).min {
            abs($0.value - time.value) < abs($1.value - time.value)
        }
        guard let near, abs((near - time).seconds) < 6 * view.perPoint else { return time }
        return near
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
        for lane in lanes {
            let item = NSMenuItem(title: lane.name, action: #selector(moveToLane(_:)), keyEquivalent: "")
            item.representedObject = lane.id
            item.target = self
            move.submenu?.addItem(item)
        }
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
        if let marker = document.markers.first(where: { document.chosenMarkers.contains($0.id) }) { edit(marker) }
    }

    private func edit(_ marker: Marker) {
        guard document.canEdit, let row = lanes.firstIndex(where: { $0.id == marker.lane }), window != nil else {
            return
        }
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: MarkerDetails(document: document, marker: marker) { [weak popover] in popover?.close() })
        let x = min(max(5, view.x(marker.time.seconds)), bounds.width - 5)
        popover.show(
            relativeTo: NSRect(x: x - 5, y: Double(row) * Self.rowHeight + 7, width: 10, height: 16), of: self,
            preferredEdge: .maxY)
        self.popover = popover
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        document.markers.prefix(1_000).compactMap { marker in
            guard let row = lanes.firstIndex(where: { $0.id == marker.lane }) else { return nil }
            let x = view.x(marker.time.seconds)
            guard x >= 0, x <= bounds.width else { return nil }
            let name = marker.label.isEmpty ? "Marker" : marker.label
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel("\(name), \(text(marker.time)), \(lanes[row].name)")
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(
                NSRect(x: x - 5, y: Double(row) * Self.rowHeight, width: 10, height: Self.rowHeight))
            return element
        }
    }
}

/// A marker's name, number, note and time. It's kept when it closes.
private struct MarkerDetails: View {
    let document: Document
    let marker: Marker
    let close: () -> Void
    @State private var name = ""
    @State private var number = ""
    @State private var note = ""
    @State private var time = ""
    @State private var isCancelled = false
    @FocusState private var isNaming: Bool

    var body: some View {
        Form {
            TextField("Name", text: $name).focused($isNaming)
            TextField("Number", text: $number)
            TextField("Time", text: $time).foregroundStyle(
                moment(time) == nil ? Color(hex: Colours.warning) : Color.primary)
            TextField("Note", text: $note, axis: .vertical).lineLimit(2...5)
        }
        .onSubmit(close)
        .onExitCommand {
            isCancelled = true
            close()
        }
        .padding().frame(width: 280)
        .onAppear {
            name = marker.name
            number = marker.item[.number] ?? ""
            note = marker.item[.note] ?? ""
            time = text(marker.time)
            isNaming = true
        }
        .onDisappear {
            guard !isCancelled else { return }
            // It's only written to the thousandth, so left alone it's not set.
            let moved = time == text(marker.time) ? nil : moment(time)
            document.change(marker, name: name, number: number, note: note, time: moved ?? marker.time)
        }
    }
}

struct Lanes: View {
    let document: Document

    var body: some View {
        let view = document.view
        // so it's drawn again when any of these change
        let _ = (document.markers.count, document.chosenMarkers, document.chosenLane, document.lanes.count)
        Part(place: [view.start, view.perPoint, view.length]) {
            LanesView(document)
        } update: {
            $0.refresh()
        }
    }
}

/// A lane's name and colour, beside it.
struct LaneHeader: View {
    let document: Document
    let lane: Lane
    let place: Int
    @State private var isRenaming = false

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: lane.colour)).frame(width: 12, height: 12)
                .frame(width: 18)
            Name(text: lane.name, isEditing: $isRenaming) { document.rename(lane.item, to: $0) }
            Spacer(minLength: 4)
            if let type = lane.item[.stemType].flatMap({ type in StemType.all.first { $0.id == type } }) {
                Image(systemName: type.icon).foregroundStyle(.secondary).help("Uses the colour of \(type.name)")
            }
            if place < 9 {
                Text("\(place + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("Press \(place + 1) to add a marker here")
            }
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(lane.id == document.chosenLane ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { document.chosenLane = lane.id })
        .contextMenu {
            Button("Rename") { isRenaming = true }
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
            Menu("Use a Stem's Colour") {
                ForEach(StemType.all, id: \.id) { type in
                    Button(type.name, systemImage: type.icon) { document.follow(type, lane: lane) }
                }
            }
            Divider()
            Button("Move Up") { document.move(lane, by: -1) }.disabled(place == 0)
            Button("Move Down") { document.move(lane, by: 1) }.disabled(place == document.lanes.count - 1)
            Divider()
            Button("Remove Lane from All Songs", role: .destructive) { document.remove(lane.item) }
        }
        .disabled(!document.canEdit)
    }
}
