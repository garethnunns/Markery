import Foundation
import MarkeryModel

/// It lasts until the next one, or the end of the track.
struct TrackSection: Identifiable {
    let item: Item
    /// Its cue number: its own, or the one it has from where it is.
    let number: String
    let time: Ticks
    let end: Ticks
    var id: String { item.id }
    var name: String { item[.name] ?? "" }
    /// Its number, then its name.
    var label: String { name.isEmpty ? number : "\(number)  \(name)" }
    var colour: String { item[.colour] ?? Colours.plain }
    var range: Range<Double> { time.seconds..<max(time, end).seconds }

    /// Names to choose from.
    static let names = [
        "Intro", "Verse", "Pre-chorus", "Chorus", "Bridge", "Breakdown", "Build", "Drop", "Solo",
        "Instrumental", "Outro",
    ]
}

struct Note: Identifiable {
    let item: Item
    var id: String { item.id }
    /// Nil for the whole track.
    var time: Ticks? { item[.time] }
    var text: String { item[.text] ?? "" }
    var isDone: Bool { item[.done] == true }
}

/// Sections, loops and notes, and the changes to them.
extension Document {
    /// Whether going from one place to another gets to the start of a section,
    /// or back over it.
    func isSectionStart(between last: Double, and place: Double) -> Bool {
        let (from, to) = (min(last, place), max(last, place))
        return sections.contains { from < $0.time.seconds && $0.time.seconds <= to }
    }

    // MARK: Sections

    func section(at seconds: Double) -> TrackSection? { sections.last { $0.time.seconds <= seconds + 0.0005 } }

    /// Starts a section, which ends the one it's in.
    func addSection(at seconds: Double) {
        guard let track, !isImporting else { return }
        let time = Ticks(seconds: max(0, seconds))
        if let there = sections.first(where: { abs(($0.time - time).seconds) < 0.01 }) {
            chosenSection = there.id
            return
        }
        let section = Change(new: .section).setting(.track, track.id).setting(.time, time)
            .setting(.name, "Section \(sections.count + 1)")
            .setting(.colour, Colours.lanes[sections.count % Colours.lanes.count].1)
        edit("Add section", TrackSheet.keepNumbers(of: sections.map(\.item)) + [section])
        if sections.contains(where: { $0.id == section.id }) { chosenSection = section.id }
    }

    /// How far a section's start can go: it stays between the ones either side.
    func limit(_ time: Ticks, of section: TrackSection) -> Ticks {
        guard let place = sections.firstIndex(where: { $0.id == section.id }) else { return time }
        let gap = Ticks(seconds: 0.01)
        let first = place > 0 ? sections[place - 1].time + gap : Ticks(0)
        let last = place + 1 < sections.count ? sections[place + 1].time - gap : Ticks(seconds: max(length, 0.01)) - gap
        return max(first, min(time, max(first, last)))
    }

    func change(
        _ section: TrackSection, name: String? = nil, number: String? = nil, colour: String? = nil,
        sends: String? = nil,
        fades: OwnFades? = nil, time: Ticks? = nil
    ) {
        var change = Change(section.id)
        if let name { change = change.setting(.name, name.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if let number = number?.trimmingCharacters(in: .whitespacesAndNewlines), number != section.number {
            change = change.setting(.number, number.isEmpty ? nil : number)
        }
        if let colour { change = change.setting(.colour, colour) }
        if let sends, sends != section.item[.sends] ?? "" {
            change = change.setting(.sends, sends.isEmpty ? nil : sends)
        }
        if let fades { change = change.setting(.fadeIn, fades.fadeIn) }
        if let time { change = change.setting(.time, limit(time, of: section)) }
        let what = section.name.isEmpty ? "section" : section.name
        edit(time != nil && name == nil ? "Move \(what)" : "Edit \(what)", [change])
    }

    /// The one before carries on over where it was.
    func removeSection() {
        guard let section = sections.first(where: { $0.id == chosenSection }) else { return }
        let others = TrackSheet.keepNumbers(of: sections.map(\.item)).filter { $0.id != section.id }
        edit("Delete \(section.name.isEmpty ? "section" : section.name)", others + [.remove(section.id)])
    }

    func goToSection(_ direction: Int) {
        let now = transport.position
        // Soon after a start, it's the one before that's wanted.
        let near = transport.isPlaying ? 1 : 0.0005
        let there =
            direction > 0
            ? sections.first { $0.time.seconds > now + 0.0005 } : sections.last { $0.time.seconds < now - near }
        guard let there else { return }
        transport.seek(to: there.time.seconds)
        chosenSection = there.id
    }

    // MARK: Snapping

    /// The playhead, a line of the beat grid, or a marker or section that isn't
    /// being moved, if one's near and snapping is on.
    func snap(_ time: Ticks, within seconds: Double, toGrid: Bool = true) -> Ticks {
        guard snaps else { return time }
        var still = [Ticks(seconds: transport.position)]
        if toGrid, snapsTo(.beats), let line = tempo.nearest(to: time.seconds, step) {
            still.append(max(Ticks(0), Ticks(seconds: line.seconds)))
        }
        if snapsTo(.markers) { still += markers.filter { !chosenMarkers.contains($0.id) }.map(\.time) }
        if snapsTo(.sections) { still += sections.filter { $0.id != chosenSection }.map(\.time) }
        let near = still.min { abs($0.value - time.value) < abs($1.value - time.value) }
        guard let near, abs((near - time).seconds) < seconds else { return time }
        return near
    }

    // MARK: Loops

    /// What's chosen: a section, or from the first marker to the end of the
    /// last.
    private var chosenRange: Range<Double>? {
        if let section = sections.first(where: { $0.id == chosenSection }) { return section.range }
        let chosen = markers.filter { chosenMarkers.contains($0.id) }
        guard let start = chosen.first?.time.seconds, let end = chosen.map({ $0.time.seconds + $0.length }).max()
        else { return nil }
        return start..<end
    }

    /// Loops what's chosen. With nothing chosen it's the last loop, or the
    /// section the playhead is in, or the whole track. Again turns it off.
    func toggleLoop() {
        let long = { (range: Range<Double>?) in range.flatMap { $0.upperBound - $0.lowerBound >= 0.05 ? $0 : nil } }
        let chosen = long(chosenRange)
        if let now = transport.loop, chosen == nil || chosen == now {
            transport.loop = nil
            return
        }
        let wanted =
            chosen ?? lastLoop ?? long(section(at: transport.position)?.range) ?? long(0..<max(0, length))
        if let wanted { loop(wanted) }
    }

    func clearLoop() { (transport.loop, lastLoop) = (nil, nil) }

    func loop(_ range: Range<Double>, jumps: Bool = true) {
        lastLoop = range
        transport.loop = range
        if jumps { jumpIntoLoop() }
    }

    /// From anywhere else it would play on without ever going round.
    func jumpIntoLoop() {
        if let loop = transport.loop, !loop.contains(transport.position) { transport.seek(to: loop.lowerBound) }
    }

    // MARK: Notes

    /// Opens the notes, ready to type one for where the playhead is now.
    func askForNote() {
        noteTime = transport.position
        layout.show(.notes)
        noteAsked += 1
    }

    func goTo(_ note: Note) {
        chosenNote = note.id
        if let time = note.time { transport.seek(to: time.seconds) }
    }

    func addNote(_ text: String, at seconds: Double?) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let track, !text.isEmpty else { return }
        let note = Change(new: .note).setting(.track, track.id).setting(.text, text)
            .setting(.time, seconds.map { Ticks(seconds: $0) })
        edit("Add note", [note])
        chosenNote = note.id
    }

    func change(_ note: Note, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { edit("Edit note", [Change(note.id).setting(.text, text)]) }
    }

    func setDone(_ isDone: Bool, _ note: Note) {
        edit(isDone ? "Tick note" : "Untick note", [Change(note.id).setting(.done, isDone ? true : nil)])
    }

    func remove(_ note: Note) { edit("Delete note", [.remove(note.id)]) }
}
