import Foundation
import MarkeryModel

/// The beat grid, and the changes to it.
extension Document {
    /// How far apart the grid's lines are drawn, and what things snap to.
    var step: TempoMap.Step { tempo.step(atLeast: 12 * view.perPoint) }

    /// Sets the tempo at the playhead, to be filled in. The first is bar 1, and
    /// any more go on a beat if there's one near.
    func addTempo(at seconds: Double) {
        guard let track, !isImporting else { return }
        var time = Ticks(seconds: max(0, seconds))
        if let beat = tempo.nearest(to: seconds, .beats(1)), abs(beat.seconds - seconds) < 0.1 {
            time = Ticks(seconds: max(0, beat.seconds))
        }
        if let there = tempo.points.first(where: { abs(($0.time - time).seconds) < 0.01 }) {
            chosenTempo = there.id
            tempoAsked = there.id
            return
        }
        let change = Change(new: .tempo).setting(.track, track.id)
        let isFirst = tempo.points.first.map { time < $0.time } ?? true
        let bpm = ((tempo.bpm(at: seconds) ?? 120) * 1000).rounded() / 1000
        let new = Tempo(id: change.id, time: time, bpm: bpm, signature: isFirst ? .init(4, 4) : nil)
        edit(tempo.isEmpty ? "Add beat grid" : "Add tempo change", [new.setting(change)])
        guard tempo.points.contains(where: { $0.id == new.id }) else { return }
        chosenTempo = new.id
        tempoAsked = new.id
    }

    /// The tempo of a track that has one all the way through. Without a grid it
    /// makes one, with bar 1 at the playhead.
    func setOnlyTempo(_ bpm: Double) {
        guard let track, tempo.points.count < 2 else { return }
        if var point = tempo.points.first {
            point.bpm = bpm
            return change(point)
        }
        let change = Change(new: .tempo).setting(.track, track.id)
        let start = Ticks(seconds: transport.position)
        edit("Add beat grid", [Tempo(id: change.id, time: start, bpm: bpm, signature: .init(4, 4)).setting(change)])
    }

    func removeTempo() {
        guard let chosen = tempo.points.first(where: { $0.id == chosenTempo }) else { return }
        edit(tempo.points.count == 1 ? "Remove beat grid" : "Delete tempo change", [.remove(chosen.id)])
    }

    /// Changes one of the tempos. What's on the grid can go with it: later
    /// tempos, and the markers, sections and notes that are on a beat.
    func change(_ new: Tempo, keepsBeats: Bool = false) {
        guard let old = tempo.points.first(where: { $0.id == new.id }), old != new else { return }
        let changed = tempo.changing(new, keepsBeats: keepsBeats)
        var changes = [new.setting(Change(new.id))]
        if keepsBeats {
            for point in changed.points where point.id != new.id {
                let was = tempo.points.first { $0.id == point.id }
                if was?.time != point.time { changes.append(Change(point.id).setting(.time, point.time)) }
            }
            for (id, time) in timesOnGrid {
                let moved = max(Ticks(0), tempo.carry(time, to: changed))
                if moved != time { changes.append(Change(id).setting(.time, moved)) }
            }
            for pattern in patterns.all {
                let moved = pattern.moved { tempo.carry($0, to: changed) }
                if moved != pattern { changes.append(moved.setting(Change(pattern.id))) }
            }
            // a hit in a stack lasts as many beats as it did
            let stacks = Set(lanes.filter(\.isStack).map(\.id))
            for marker in markers where stacks.contains(marker.lane) {
                guard let length = marker.item[.length] else { continue }
                let new = tempo.carry(marker.time + length, to: changed) - tempo.carry(marker.time, to: changed)
                if new != length, new > Ticks(0) { changes.append(Change(marker.id).setting(.length, new)) }
            }
        }
        let what = old.bpm == new.bpm && old.time != new.time ? "Move" : "Change"
        edit("\(what) tempo", changes)
    }

    private var timesOnGrid: [(String, Ticks)] {
        let all: [(String, Ticks?)] =
            markers.map { ($0.id, $0.time) } + sections.map { ($0.id, $0.time) } + notes.map { ($0.id, $0.time) }
        return all.compactMap { id, time in time.flatMap { tempo.isOnBeat($0) ? (id, $0) : nil } }
    }

    /// Whether there's anything a change to the grid could take with it.
    var hasTimesOnGrid: Bool { !timesOnGrid.isEmpty || tempo.points.count > 1 }

    /// How far one of the tempos can go: it stays between those either side.
    func limit(_ time: Ticks, of point: Tempo) -> Ticks {
        guard let place = tempo.points.firstIndex(where: { $0.id == point.id }) else { return time }
        let gap = Ticks(seconds: 0.01)
        let first = place > 0 ? tempo.points[place - 1].time + gap : Ticks(0)
        let last = place + 1 < tempo.points.count ? tempo.points[place + 1].time - gap : Ticks(seconds: 86_400)
        return max(first, min(time, last))
    }

    /// Puts the chosen markers on the nearest lines.
    func snapMarkersToGrid(_ step: TempoMap.Step? = nil) {
        let step = step ?? self.step
        let changes: [Change] = markers.compactMap { marker in
            guard chosenMarkers.contains(marker.id), let line = tempo.nearest(to: marker.time.seconds, step) else {
                return nil
            }
            let time = max(Ticks(0), Ticks(seconds: line.seconds))
            return time == marker.time ? nil : Change(marker.id).setting(.time, time)
        }
        if !changes.isEmpty {
            edit(changes.count == 1 ? "Snap marker to grid" : "Snap \(changes.count) markers to grid", changes)
        }
    }

    // MARK: Tapping

    /// One tap along to the music, or to nothing. The tempo is set once they stop.
    func tap() {
        guard track != nil, canEdit, !isImporting else { return }
        let isPlaying = transport.isPlaying
        taps.tap(at: isPlaying ? transport.position : ProcessInfo.processInfo.systemUptime)
        tapping?.cancel()
        let shown = track?.id
        tapping = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Taps.patience))
            guard !Task.isCancelled, let self else { return }
            if track?.id == shown { finishTapping(isPlaying: isPlaying) }
            taps = Taps()
        }
    }

    /// While the track was playing, the taps say where the beats are too.
    func finishTapping(isPlaying: Bool) {
        guard let track, let (bpm, first) = taps.tempo else { return }
        let beat = 60 / bpm
        guard var point = tempo.point(at: isPlaying ? first : transport.position) else {
            // The first tap was the start of a bar. Bar 1 is as many before it
            // as there are.
            let start = isPlaying ? max(0, first - (first / (beat * 4)).rounded(.down) * beat * 4) : transport.position
            let change = Change(new: .tempo).setting(.track, track.id)
            let new = Tempo(id: change.id, time: Ticks(seconds: start), bpm: bpm, signature: .init(4, 4))
            edit("Tap tempo", [new.setting(change)])
            return
        }
        point.bpm = bpm
        point.ramps = false
        if isPlaying, tempo.points.count == 1 {
            // The nearest beat to where bar 1 was, so it's still bar 1.
            let length = beat * (point.signature.map { 4 / Double($0.unit) } ?? 1)
            let was = point.time.seconds
            let start = first + ((was - first) / length).rounded() * length
            point.time = Ticks(seconds: start < 0 ? start + length : start)
        }
        change(point)
    }
}
