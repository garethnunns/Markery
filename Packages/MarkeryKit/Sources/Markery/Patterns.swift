import AppKit
import MarkeryModel

/// Not the one AppKit brings in, which is for tiling pictures.
typealias Pattern = MarkeryModel.Pattern

/// What's being dragged, so that repeats follow it before it's let go.
struct Dragged {
    var markers: Set<String> = []
    var by = Ticks(0)
    /// How long the markers are to last, if that's what is changing.
    var length: Ticks?
    /// A pattern as it would be left.
    var pattern: Pattern?
}

extension Lane {
    /// Hits that go on and off, and can repeat, rather than markers.
    var isStack: Bool { item[.holds] == .hits }
}

/// Cue stacks, and the patterns in them.
extension Document {
    /// All that comes up in this track, repeats too, in order of time.
    var played: [Marker] {
        repeats.isEmpty ? markers : (markers + repeats).sorted { ($0.time, $0.id) < ($1.time, $1.id) }
    }

    /// The marker itself, for one of its repeats.
    func original(_ marker: Marker) -> Marker {
        marker.isRepeat ? markers.first { $0.id == marker.id } ?? marker : marker
    }

    func addStack() {
        var (id, changes) = newLane(name: "Cue Stack")
        changes[0] = changes[0].setting(.holds, .hits)
        keep(id)
        edit("Add cue stack", changes)
        if project[id] != nil { (chosenLane, laneToName) = (id, id) }
    }

    /// In any track, as it's the same lane in them all.
    func hasPatterns(_ lane: Lane) -> Bool { project.all(.pattern, of: .lane, lane.id).isEmpty == false }

    func setStack(_ isStack: Bool, _ lane: Lane) {
        guard isStack != lane.isStack else { return }
        edit(
            isStack ? "Make \(lane.name) a cue stack" : "Make \(lane.name) a marker lane",
            [Change(lane.id).setting(.holds, isStack ? .hits : nil)])
    }

    // MARK: Making them

    /// The lane that all the chosen markers are in, if they could be a pattern.
    private var stackChosen: Lane? {
        let used = Set(markers.filter { chosenMarkers.contains($0.id) }.map(\.lane))
        guard canEdit, used.count == 1, let lane = lanes.first(where: { $0.id == used.first }), lane.isStack else {
            return nil
        }
        return lane
    }

    /// Whole bars round the chosen hits, or from the first to where the next
    /// would be if there's no grid. Nil if some are in a pattern already.
    private var newPattern: Pattern? {
        guard let lane = stackChosen else { return nil }
        let chosen = markers.filter { chosenMarkers.contains($0.id) }
        let (first, last) = (chosen.first!, chosen.last!)
        var (start, end) = (first.time, last.time + Ticks(seconds: last.length))
        // one that's a little early is still that bar's
        let early = max(0.001, 7.5 / (tempo.bpm(at: first.time.seconds) ?? 120))
        if let from = tempo.place(at: first.time.seconds + early)?.bar,
            let to = tempo.place(at: last.time.seconds + early)?.bar,
            let left = tempo.seconds(bar: from, beat: 1), let right = tempo.seconds(bar: to + 1, beat: 1)
        {
            (start, end) = (max(Ticks(0), Ticks(seconds: left)), Ticks(seconds: right))
            // and then all of it is that much early, so that the hit's in it
            let ahead = markers.first {
                $0.lane == lane.id && $0.time < start && $0.time.seconds >= start.seconds - early
            }
            if let ahead {
                let by = tempo.quarters(at: start.seconds) - tempo.quarters(at: ahead.time.seconds)
                start = ahead.time
                end = Ticks(seconds: tempo.seconds(atQuarter: tempo.quarters(at: end.seconds) - by))
            }
        } else if chosen.count > 1 {
            end = last.time + Ticks((last.time - first.time).value / Int64(chosen.count - 1))
        } else {
            end = end + Ticks(seconds: last.length)
        }
        guard end - start >= Pattern.shortest else { return nil }
        let isTaken = patterns.all.contains { $0.lane == lane.id && $0.time < end && start < $0.end }
        return isTaken ? nil : Pattern(id: "", lane: lane.id, time: start, length: end - start, end: end)
    }

    var canRepeat: Bool { newPattern != nil }
    /// What the chosen hits would be as a pattern, to be dragged out.
    var offeredPattern: Pattern? { chosenMarkers.isEmpty ? nil : newPattern }

    /// Makes the chosen hits a pattern, that goes round twice unless it's said
    /// where it ends.
    func repeatChosen(to end: Ticks? = nil) {
        guard let track, let new = newPattern else { return }
        var pattern = new
        pattern.end = end ?? Patterns([new], tempo).end(of: new, after: 2)
        // not dragged far enough to repeat anything
        guard pattern.end > new.end else { return }
        edit("Repeat \(name(of: pattern))", [pattern.setting(Change(new: .pattern).setting(.track, track.id))])
    }

    private func name(of pattern: Pattern) -> String { lanes.first { $0.id == pattern.lane }?.name ?? "pattern" }

    // MARK: Changing them

    /// The markers that are the first time round.
    func hits(of pattern: Pattern) -> [Marker] {
        let first = patterns.first(of: pattern)
        let hair = Ticks(seconds: 0.0005)
        return markers.filter {
            $0.lane == first.lane && $0.time >= first.time - hair && $0.time < first.time + first.length - hair
        }
    }

    /// The least it can be: once round for the one with the markers in.
    func leastEnd(of pattern: Pattern) -> Ticks {
        pattern.time + (pattern.plays == nil ? pattern.length : Ticks(seconds: 0.1))
    }

    func setEnd(_ end: Ticks, of pattern: Pattern) {
        let end = max(end, leastEnd(of: pattern))
        guard end != pattern.end else { return }
        edit("Repeat \(name(of: pattern))", [Change(pattern.id).setting(.end, end)])
    }

    /// Once more, straight after.
    func repeatOnceMore(_ pattern: Pattern) {
        let count = Double(patterns.rounds(of: pattern).count)
        let whole = patterns.end(of: pattern, after: count)
        setEnd(
            whole > pattern.end + Ticks(seconds: 0.001) ? whole : patterns.end(of: pattern, after: count + 1),
            of: pattern)
    }

    /// Where a pattern dragged out to a moment ends: on the end of a time round
    /// if it's near one.
    func snapEnd(_ time: Ticks, of pattern: Pattern, within seconds: Double) -> Ticks {
        guard snaps else { return time }
        let snapped = snap(time, within: seconds)
        let whole = patterns.roundEnd(near: snapped, of: pattern)
        let near = max(seconds, 7.5 / (tempo.bpm(at: time.seconds) ?? 120))
        return abs((whole - snapped).seconds) <= near ? whole : snapped
    }

    /// Adds a hit that's on from one moment to another, and chooses it.
    func addHit(from: Ticks, to: Ticks, in lane: String) {
        guard let track, canEdit, to > from else { return }
        let length = max(Ticks(seconds: 0.02), to - from)
        let time = placeInPattern(from, in: lane)
        if let there = markers.first(where: { $0.lane == lane && $0.time == time }) {
            chosenMarkers = [there.id]
            return setLength(length, of: [there.id])
        }
        let hit = Change(new: .marker).setting(.track, track.id).setting(.lane, lane).setting(.time, time)
            .setting(.length, length)
        edit("Add hit", [hit])
        if markers.contains(where: { $0.id == hit.id }) { chosenMarkers = [hit.id] }
    }

    /// Moves a pattern, with its markers if it's the one that has them.
    func slide(_ pattern: Pattern, by: Ticks) {
        let by = max(by, Ticks(0) - pattern.time)
        guard by != Ticks(0) else { return }
        var changes = [Change(pattern.id).setting(.time, pattern.time + by).setting(.end, pattern.end + by)]
        if pattern.plays == nil {
            changes += hits(of: pattern).map { Change($0.id).setting(.time, max(Ticks(0), $0.time + by)) }
        }
        edit("Move \(name(of: pattern)) pattern", changes)
    }

    /// How long one time round is, in quarter notes. It still goes round as
    /// many times.
    func setRound(_ quarters: Double, of pattern: Pattern) {
        let first = patterns.first(of: pattern)
        let start = tempo.quarters(at: first.time.seconds)
        var new = first
        new.length = Ticks(seconds: tempo.seconds(atQuarter: start + quarters)) - first.time
        guard new.length != first.length, new.length >= Pattern.shortest else { return }
        new.end = max(first.end, new.time + new.length)
        edit(
            "Change length of \(name(of: pattern)) pattern",
            [Change(first.id).setting(.length, new.length).setting(.end, new.end)])
    }

    /// Leaves one time round out. What's after the break plays the same.
    func leaveOut(_ round: Int, of pattern: Pattern) {
        let rounds = patterns.rounds(of: pattern)
        guard let track, rounds.indices.contains(round), round > 0 || pattern.plays != nil else { return }
        let next = round + 1 < rounds.count ? rounds[round + 1] : nil
        var changes: [Change] = []
        if round == 0 {
            changes = [next.map { Change(pattern.id).setting(.time, $0) } ?? .remove(pattern.id)]
        } else {
            changes = [Change(pattern.id).setting(.end, rounds[round])]
            if let next {
                let rest = Pattern(
                    id: "", lane: pattern.lane, time: next, length: pattern.length, end: pattern.end,
                    plays: pattern.plays ?? pattern.id)
                changes.append(rest.setting(Change(new: .pattern).setting(.track, track.id)))
            }
        }
        edit("Leave a break in \(name(of: pattern))", changes)
    }

    /// Once more from the playhead, to be dragged out from there.
    func playAgain(_ pattern: Pattern) {
        guard let track else { return }
        let first = patterns.first(of: pattern)
        var time = Ticks(seconds: transport.position)
        if let line = tempo.nearest(to: time.seconds, .beats(1)), snaps, snapsTo(.beats) {
            time = max(Ticks(0), Ticks(seconds: line.seconds))
        }
        var new = Pattern(id: "", lane: first.lane, time: time, length: first.length, end: time, plays: first.id)
        new.end = patterns.end(of: new, after: 1)
        edit("Repeat \(name(of: pattern))", [new.setting(Change(new: .pattern).setting(.track, track.id))])
    }

    /// Whether there's room for it once more at the playhead.
    func canPlayAgain(_ pattern: Pattern) -> Bool {
        let now = transport.position
        return !patterns.all.contains {
            $0.lane == pattern.lane && $0.time.seconds <= now + 0.001 && now < $0.end.seconds - 0.001
        }
    }

    private func removing(_ pattern: Pattern) -> [Pattern] {
        pattern.plays == nil ? patterns.family(of: pattern) : [pattern]
    }

    /// The markers stay, played once.
    func removeRepeats(_ pattern: Pattern) {
        edit("Remove repeats of \(name(of: pattern))", removing(pattern).map { .remove($0.id) })
    }

    /// Makes markers of the repeats, to be changed one at a time.
    func separate(_ pattern: Pattern) {
        guard let track else { return }
        let gone = removing(pattern)
        let ids = Set(gone.map(\.id))
        let hits = patterns.repeats(
            of: markers.map { ($0.id, $0.lane, $0.time, $0.length > 0 ? Ticks(seconds: $0.length) : nil) })
        let new = hits.filter { ids.contains($0.pattern) }.compactMap { hit -> Change? in
            guard let item = project[hit.marker] else { return nil }
            return OwnFades(item).setting(Change(new: .marker)).setting(.track, track.id).setting(.lane, item[.lane])
                .setting(.time, hit.time).setting(.length, hit.length).setting(.name, item[.name])
                .setting(.number, item[.number]).setting(.note, item[.note]).setting(.colour, item[.colour])
                .setting(.sends, item[.sends])
        }
        edit("Separate \(name(of: pattern)) pattern", gone.map { .remove($0.id) } + new)
    }

    /// Patterns that would have no hits left without some markers.
    func emptied(without gone: Set<String>) -> [Change] {
        patterns.all.filter { $0.plays == nil }.flatMap { pattern in
            let hits = hits(of: pattern)
            let isEmpty = !hits.isEmpty && hits.allSatisfy { gone.contains($0.id) }
            return isEmpty ? patterns.family(of: pattern).map { Change.remove($0.id) } : []
        }
    }

    /// Where in the first time round a moment in a repeat is, as that's where
    /// what's put there belongs.
    func placeInPattern(_ time: Ticks, in lane: String) -> Ticks {
        let hair = Ticks(seconds: 0.0005)
        guard
            let pattern = patterns.all.last(where: { $0.lane == lane && $0.time <= time + hair && time < $0.end - hair }
            )
        else { return time }
        return patterns.original(of: time, in: pattern)
    }

    /// How long the chosen hits are up for.
    func setLength(_ length: Ticks, of ids: Set<String>) {
        let changed = markers.filter { ids.contains($0.id) && abs($0.length - length.seconds) > 0.0005 }
        guard !changed.isEmpty else { return }
        edit(
            changed.count == 1 ? "Change length" : "Change length of \(changed.count) hits",
            changed.map { Change($0.id).setting(.length, length) })
    }

    // MARK: Its menu

    func menuItems(for pattern: Pattern, at time: Ticks) -> [NSMenuItem] {
        let hair = Ticks(seconds: 0.0005)
        let round = patterns.rounds(of: pattern).lastIndex { $0 <= time + hair } ?? 0
        func item(_ title: String, isOn: Bool = true, _ run: @escaping () -> Void) -> NSMenuItem {
            let item = ActionItem(title, run)
            // or the menu asks the view about it
            if !isOn { item.action = nil }
            return item
        }
        var items = [
            item("Leave a Break Here", isOn: round > 0 || pattern.plays != nil) { [weak self] in
                self?.leaveOut(round, of: pattern)
            },
            item("Repeat Again at Playhead", isOn: canPlayAgain(pattern)) { [weak self] in self?.playAgain(pattern) },
        ]
        if let signature = tempo.signature(at: pattern.time.seconds) {
            let beat = 4 / Double(signature.unit)
            let bar = beat * Double(signature.beats)
            let first = patterns.first(of: pattern)
            let now =
                tempo.quarters(at: (first.time + first.length).seconds) - tempo.quarters(at: first.time.seconds)
            let lengths = NSMenuItem(title: "Pattern Length", action: nil, keyEquivalent: "")
            lengths.submenu = NSMenu()
            for (title, quarters) in [
                ("1 Beat", beat), ("2 Beats", beat * 2), ("1 Bar", bar), ("2 Bars", bar * 2), ("4 Bars", bar * 4),
                ("8 Bars", bar * 8), ("16 Bars", bar * 16),
            ] {
                lengths.submenu?.addItem(
                    ActionItem(title, isOn: abs(quarters - now) < 0.01) { [weak self] in
                        self?.setRound(quarters, of: pattern)
                    })
            }
            items.append(lengths)
        }
        return items + [
            .separator(),
            item("Turn Repeats into Separate Hits") { [weak self] in self?.separate(pattern) },
            item("Remove Repeats") { [weak self] in self?.removeRepeats(pattern) },
        ]
    }
}
