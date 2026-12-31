import AppKit
import MarkeryModel
import SwiftUI

/// The track's sections, end to end.
final class SectionsView: TimelinePart, NSMenuItemValidation {
    static let height = 24.0
    /// The section whose start is being dragged, and where to.
    private var moving: (section: TrackSection, to: Ticks)?
    /// One that has been pressed. It's gone to unless its start is dragged.
    private var pressed: TrackSection?

    private var chosen: TrackSection? { document.sections.first { $0.id == document.chosenSection } }

    func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Where each starts and ends on screen, with the one that's being dragged
    /// where it has got to.
    private var places: [(section: TrackSection, start: Double, end: Double)] {
        let starts = document.sections.map { view.x((moving?.section.id == $0.id ? moving!.to : $0.time).seconds) }
        return document.sections.enumerated().map { place, section in
            (section, starts[place], place + 1 < starts.count ? starts[place + 1] : view.x(section.end.seconds))
        }
    }

    override func draw(_ dirty: NSRect) {
        if let finding = document.finding, finding.isSections { return draw(finding) }
        for (section, start, end) in places where end > 0 && start < bounds.width {
            let isChosen = section.id == document.chosenSection
            let isHere = section.id == document.sectionHere
            let goes = document.track(playedIn: section) != nil ? " ›" : ""
            draw(section.label + goes, section.colour, isChosen ? 0.65 : isHere ? 0.5 : 0.3, from: start, to: end)
        }
    }

    /// What's been found, until it's used or not.
    private func draw(_ finding: Finding) {
        let starts = finding.sections.map { view.x($0.time) } + [view.x(document.length)]
        for (place, section) in finding.sections.enumerated()
        where starts[place + 1] > 0 && starts[place] < bounds.width {
            draw(section.name, finding.colour(of: section), 0.5, from: starts[place], to: starts[place + 1])
        }
    }

    private func draw(_ name: String, _ hex: String, _ strength: Double, from start: Double, to end: Double) {
        let colour = NSColor(cgColor: .hex(hex))!
        colour.withAlphaComponent(strength).setFill()
        NSRect(x: start, y: 1, width: max(1, end - start - 1), height: bounds.height - 2).fill()
        colour.setFill()
        NSRect(x: start, y: 1, width: 2, height: bounds.height - 2).fill()
        // Its name stays in sight while any of it is.
        let left = max(start, 0) + 7
        guard end - left > 12 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (name as NSString).draw(
            in: NSRect(x: left, y: 5, width: end - left - 4, height: 15),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            ])
    }

    /// What's found is only to look at.
    override func hitTest(_ point: NSPoint) -> NSView? {
        document.finding?.isSections == true ? nil : super.hitTest(point)
    }

    override func resetCursorRects() {
        guard document.canEdit else { return }
        for (_, start, _) in places {
            addCursorRect(NSRect(x: start - 4, y: 0, width: 8, height: bounds.height), cursor: .resizeLeftRight)
        }
    }

    // MARK: The mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let x = x(of: event)
        let edge = places.last { abs($0.start - x) <= 4 }?.section
        let section = edge ?? places.last { $0.start <= x && x < $0.end }?.section
        document.chosenSection = section?.id
        pressed = section
        if section == nil { document.chosenMarkers = [] }
        if event.clickCount == 2, document.canEdit {
            if section == nil { document.addSection(at: min(max(0, view.seconds(x)), document.length)) }
            pressed = nil
            if let chosen { return edit(chosen) }
        } else if let edge, document.canEdit {
            moving = (edge, edge.time)
        } else if section == nil {
            document.transport.seek(to: view.seconds(x))
        }
        refresh()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let section = moving?.section else { return }
        var time = Ticks(seconds: view.seconds(x(of: event)))
        if !event.modifierFlags.contains(.command) { time = document.snap(time, within: 6 * view.perPoint) }
        moving = (section, document.limit(time, of: section))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let moving, moving.to != moving.section.time {
            document.change(moving.section, time: moving.to)
        } else if let pressed {
            document.transport.seek(to: pressed.time.seconds)
        }
        (moving, pressed) = (nil, nil)
        refresh()
    }

    private func edit(_ section: TrackSection) {
        let start = max(0, view.x(section.time.seconds))
        showDetails(at: NSRect(x: start, y: 2, width: 20, height: bounds.height - 4)) { close in
            Details(
                name: section.name, time: section.time, tempo: document.tempo, number: section.number,
                sends: section.item[.sends] ?? "", fades: OwnFades(section.item), close: close
            ) { [document] in
                document.change(
                    section, name: $0.name, number: $0.number, sends: $0.sends, fades: $0.fades,
                    time: $0.time == section.time ? nil : $0.time)
            }
        }
    }

    // MARK: Its menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let x = x(of: event)
        guard let section = places.last(where: { $0.start <= x && x < $0.end })?.section else { return nil }
        document.chosenSection = section.id
        refresh()
        let menu = NSMenu()
        let name = NSMenuItem(title: "Name", action: nil, keyEquivalent: "")
        name.submenu = NSMenu()
        for text in TrackSection.names { name.submenu?.addItem(item(text, #selector(setName(_:)), text)) }
        let colour = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        colour.submenu = NSMenu()
        for (text, value) in Colours.lanes {
            let item = item(text, #selector(setColour(_:)), value)
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(paletteColors: [NSColor(cgColor: .hex(value))!]))
            colour.submenu?.addItem(item)
        }
        if let track = document.track(playedIn: section) {
            menu.items = [item("Go to \(track[.name] ?? "Track")", #selector(goInto(_:))), .separator()]
        }
        menu.items += [
            item("Edit…", #selector(editSection(_:))), name, colour, .separator(),
            item("Loop", #selector(loopSection(_:))), .separator(), item("Delete", #selector(delete(_:))),
        ]
        return menu
    }

    private func item(_ title: String, _ action: Selector, _ value: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        return item
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectAll(_:)): !document.markers.isEmpty
        case #selector(loopSection(_:)), #selector(goInto(_:)): chosen != nil
        default: document.canEdit && (chosen != nil || !document.chosenMarkers.isEmpty)
        }
    }

    @objc private func editSection(_ sender: Any?) { if let chosen { edit(chosen) } }
    @objc private func loopSection(_ sender: Any?) { if let chosen { document.loop(chosen.range) } }
    @objc private func goInto(_ sender: Any?) { if let chosen { document.goInto(chosen) } }
    @objc private func setName(_ item: NSMenuItem) {
        if let chosen, let name = item.representedObject as? String { document.change(chosen, name: name) }
    }
    @objc private func setColour(_ item: NSMenuItem) {
        if let chosen, let colour = item.representedObject as? String { document.change(chosen, colour: colour) }
    }

    // MARK: VoiceOver

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        places.filter { $0.end > 0 && $0.start < bounds.width }.map { section, start, end in
            element(
                "\(section.name.isEmpty ? "Section" : section.name), cue \(section.number), \(text(section.time))",
                NSRect(x: max(0, start), y: 0, width: min(end, bounds.width) - max(0, start), height: bounds.height))
        }
    }
}

struct Sections: View {
    let document: Document

    var body: some View {
        let view = document.view
        let _ = (
            document.sections.count, document.chosenSection, document.sectionHere, document.finding?.sections
        )
        Part(place: [view.start, view.perPoint, view.length]) {
            SectionsView(document)
        } update: {
            $0.refresh()
        }
    }
}

/// The name, cue number and time of a marker or a section, and a marker's note.
/// The time is in bars and beats too, if there's a grid, and either can be typed.
/// It's kept when it closes.
struct Details: View {
    struct Answer {
        var name: String
        var time: Ticks
        var number: String?
        var note: String?
        var fades: OwnFades
        /// What it sends instead of what its lane does. Nil if that can't be used.
        var sends: String?
    }

    @State private var answer: Answer
    @State private var time: String
    @State private var bar: String
    @State private var sends: String
    @State private var isCancelled = false
    @FocusState private var isNaming: Bool
    private let before: Ticks
    private let lane: OwnFades?
    private let attempt: (OwnFades?) -> Void
    private let tempo: TempoMap
    private let close: () -> Void
    private let save: (Answer) -> Void

    init(
        name: String, time: Ticks, tempo: TempoMap, number: String? = nil, note: String? = nil,
        sends: String, fades: OwnFades, lane: OwnFades? = nil,
        attempt: @escaping (OwnFades?) -> Void = { _ in },
        close: @escaping () -> Void,
        save: @escaping (Answer) -> Void
    ) {
        _answer = State(initialValue: Answer(name: name, time: time, number: number, note: note, fades: fades))
        _sends = State(initialValue: sends)
        _time = State(initialValue: text(time))
        _bar = State(initialValue: tempo.text(at: time.seconds) ?? "")
        self.tempo = tempo
        self.lane = lane
        self.attempt = attempt
        before = time
        self.close = close
        self.save = save
    }

    var body: some View {
        Form {
            TextField("Name", text: $answer.name).focused($isNaming)
            if let number = Binding($answer.number) { TextField("Cue", text: number) }
            TextField("Time", text: $time).foregroundStyle(
                moment(time) == nil ? Color(hex: Colours.warning) : Color.primary)
            if !tempo.isEmpty {
                TextField(
                    "Bar",
                    text: Binding(
                        get: { bar },
                        set: { typed in
                            guard typed != bar else { return }
                            bar = typed
                            if let seconds = tempo.seconds(typed) { time = text(Ticks(seconds: max(0, seconds))) }
                        })
                )
                .foregroundStyle(tempo.seconds(bar) == nil ? Color(hex: Colours.warning) : Color.primary)
                .help("Bar, beat, and hundredths of a beat")
            }
            if let note = Binding($answer.note) { TextField("Note", text: note, axis: .vertical).lineLimit(2...5) }
            FadeFields(
                fades: $answer.fades, lane: lane, bpm: tempo.bpm(at: before.seconds), isSection: answer.note == nil)
            CueEditor(title: "Sends", none: answer.note == nil ? "Same as Sections" : "Same as Lane", text: $sends)
        }
        .onChange(of: time) {
            // Typed as a time, the bar follows. The other way round it's there already.
            guard let moved = moment(time), tempo.seconds(bar).map({ abs($0 - moved.seconds) > 0.002 }) ?? true else {
                return
            }
            bar = tempo.text(at: moved.seconds) ?? ""
        }
        .onChange(of: answer.fades) { attempt(answer.fades) }
        .onSubmit(close)
        .onExitCommand {
            isCancelled = true
            close()
        }
        .padding().frame(width: 350)
        .onAppear { isNaming = true }
        .onDisappear {
            defer { attempt(nil) }
            guard !isCancelled else { return }
            answer.sends = sends.isEmpty || CueMessage(sends) != nil ? sends : nil
            // It's only written to the thousandth, so left alone it isn't set.
            if time != text(before), let moved = moment(time) {
                // from the bar if that's what it is, so that it's right on the beat
                let exact = tempo.seconds(bar).map { max(0, $0) }
                answer.time = exact.flatMap { abs($0 - moved.seconds) <= 0.001 ? Ticks(seconds: $0) : nil } ?? moved
            }
            save(answer)
        }
    }
}
