import Foundation
import MarkeryModel

struct Lane: Identifiable {
    let item: Item
    let colour: String
    var id: String { item.id }
    var name: String { item[.name] ?? "Untitled" }
}

struct Marker: Identifiable {
    let item: Item
    let lane: String
    let time: Ticks
    let name: String
    /// Its number, then its name.
    let label: String
    /// Its own, or nil for the lane's.
    let colour: String?
    /// In seconds.
    var length: Double
    /// Another time round of one in a pattern, whose id it has.
    var isRepeat = false
    var id: String { item.id }

    init(_ item: Item, lane: String, time: Ticks, length: Ticks? = nil) {
        self.item = item
        self.lane = lane
        self.time = time
        name = item[.name] ?? ""
        label = [item[.number], item[.name]].compactMap { $0 }.joined(separator: " ")
        colour = item[.colour]
        self.length = (length ?? item[.length])?.seconds ?? 0
    }
}

/// Lanes and markers, and the changes to them.
extension Document {
    // MARK: Lanes

    @discardableResult func addLane(following type: StemType? = nil, with stem: Stem? = nil) -> String? {
        let (id, changes) = newLane(following: type, with: stem)
        keep(id)
        edit("Add lane", changes)
        guard project[id] != nil else { return nil }
        work(in: id)
        return id
    }

    /// With a type of stem, or with one stem of this track's.
    func newLane(following type: StemType? = nil, with stem: Stem? = nil, name: String? = nil) -> (String, [Change]) {
        let lane = Change(new: .lane)
        let type = type ?? stem.flatMap(self.type)
        let below = stem.flatMap { beside(.stem($0.id)) }.flatMap { $0 == type?.id ? nil : $0 }
        let name =
            name ?? (below == nil ? type?.name : stem?.name) ?? (lanes.isEmpty ? "Cues" : "Lane \(lanes.count + 1)")
        let colour = type == nil ? Colours.lanes[lanes.count % Colours.lanes.count].1 : nil
        return (
            lane.id,
            [
                lane.setting(.name, unused(name))
                    .setting(.colour, colour).setting(.stemType, type?.id)
                    .setting(.below, below).setting(.order, Order.between(lanes.last?.item[.order], nil))
            ]
        )
    }

    /// "Snare 2", if there's a Snare.
    func unused(_ name: String) -> String {
        let taken = Set(lanes.map { $0.name.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0.lowercased()) }!
    }

    func setColour(_ colour: String, of lane: Lane) {
        edit("Change colour of \(lane.name)", [Change(lane.id).setting(.colour, colour)])
    }

    /// The lane goes with stems of a type from now on, in whatever colour they
    /// have.
    func follow(_ type: StemType, lane: Lane) {
        edit(
            "Link \(lane.name) to \(type.name)",
            [Change(lane.id).setting(.colour, nil).setting(.stemType, type.id).setting(.below, nil)])
    }

    func type(of stem: Stem) -> StemType? { stemTypes.first { $0.id == stem.type?.id } }

    /// The lane goes with one of this track's stems: by its type, or by its name
    /// if that wouldn't find it. In other tracks it's with the same.
    func link(_ lane: Lane, to stem: Stem) {
        guard let stem = stems.first(where: { $0.id == stem.id }), let below = beside(.stem(stem.id)) else { return }
        let type = type(of: stem)
        edit(
            "Link \(lane.name) to \(stem.name)",
            [
                Change(lane.id).setting(.colour, type == nil ? lane.colour : nil).setting(.stemType, type?.id)
                    .setting(.below, below == type?.id ? nil : below)
            ])
    }

    /// It stays the colour it was.
    func unlink(_ lane: Lane) {
        edit(
            "Unlink \(lane.name)",
            [Change(lane.id).setting(.colour, lane.colour).setting(.stemType, nil).setting(.below, nil)])
    }

    /// Up or down among those it's shown with.
    func move(_ lane: Lane, by places: Int) {
        let group = lanes(at: place(of: lane))
        guard let from = group.firstIndex(where: { $0.id == lane.id }), group.indices.contains(from + places),
            let to = lanes.firstIndex(where: { $0.id == group[from + places].id })
        else { return }
        let order = { (place: Int) in
            self.lanes.indices.contains(place) ? self.lanes[place].item[.order] : nil
        }
        let new = places < 0 ? Order.between(order(to - 1), order(to)) : Order.between(order(to), order(to + 1))
        edit("Move \(lane.name)", [Change(lane.id).setting(.order, new)])
    }

    // MARK: Markers

    /// Chooses a lane, and the stem it's under with it.
    func work(in lane: String?) {
        chosenLane = lane
        guard let lane = lanes.first(where: { $0.id == lane }) else { return }
        if case .stem(let id) = place(of: lane) { chosenStems = [id] } else { chosenStems = [] }
    }

    /// The first lane under a stem.
    func lane(under stem: Stem) -> Lane? { markerLanes.first { place(of: $0) == .stem(stem.id) } }

    /// Adds a marker and chooses it. Without a lane it goes in the one that's
    /// chosen, or with the stem that is, or a new one if there are none.
    func addMarker(at seconds: Double, in lane: String? = nil) {
        guard let track, !isImporting else { return }
        var time = Ticks(seconds: max(0, seconds))
        var changes: [Change] = []
        let place: String
        let stem = chosenStems.count == 1 ? stems.first { chosenStems.contains($0.id) && !$0.isTimecode } : nil
        let isUnder = { (stem: Stem) in
            self.lanes.contains { $0.id == self.chosenLane && self.place(of: $0) == .stem(stem.id) }
        }
        if lane == nil, let stem, !isUnder(stem) {
            if let own = self.lane(under: stem) { place = own.id } else { (place, changes) = newLane(with: stem) }
            chosenLane = place
        } else if let known = lane ?? chosenLane {
            place = known
        } else {
            (place, changes) = newLane()
        }
        if isCurve(place) { return addPoint(at: time, in: place) }
        time = placeInPattern(time, in: place)
        if let there = markers.first(where: { $0.lane == place && $0.time == time }) {
            chosenMarkers = [there.id]
            return
        }
        let marker = Change(new: .marker).setting(.track, track.id).setting(.lane, place).setting(.time, time)
        edit("Add marker", changes + [marker])
        if markers.contains(where: { $0.id == marker.id }) { chosenMarkers = [marker.id] }
    }

    func addMarker(inLane place: Int, at seconds: Double? = nil) {
        guard lanes.indices.contains(place) else { return }
        work(in: lanes[place].id)
        addMarker(at: seconds ?? transport.position, in: lanes[place].id)
    }

    private var chosen: [Marker] { markers.filter { chosenMarkers.contains($0.id) } }

    private func count(_ markers: [Marker]) -> String { markers.count == 1 ? "marker" : "\(markers.count) markers" }

    /// The most the chosen markers can move: none goes before the track starts.
    func limit(_ by: Ticks) -> Ticks { max(by, Ticks(0) - (chosen.map(\.time).min() ?? Ticks(0))) }

    /// Moves the chosen markers together, and to another lane if there's one.
    func moveMarkers(by: Ticks, to lane: String? = nil) {
        let chosen = chosen
        let by = limit(by)
        edit(
            "Move \(count(chosen))",
            chosen.map { Change($0.id).setting(.time, $0.time + by).setting(.lane, lane ?? $0.lane) })
    }

    /// Moves the chosen markers to a lane of their own, to be named. If they
    /// were all with one stem it goes there too.
    func moveMarkersToNewLane() {
        let chosen = chosen
        guard !chosen.isEmpty else { return }
        let from = lanes.filter { lane in chosen.contains { $0.lane == lane.id } }
        let types = Set(from.map { $0.item[.stemType] })
        let type = types.count == 1 ? types.first!.flatMap { id in stemTypes.first { $0.id == id } } : nil
        var (id, changes) = newLane(following: type, name: from.count == 1 ? from[0].name : nil)
        let places = Set(from.map { $0.item[.below] })
        if places.count == 1 { changes[0] = changes[0].setting(.below, places.first!) }
        edit("Move \(count(chosen)) to a new lane", changes + chosen.map { Change($0.id).setting(.lane, id) })
        guard project[id] != nil else { return }
        (chosenLane, laneToName) = (id, id)
    }

    func nudgeMarkers(frames: Int64) {
        moveMarkers(by: Ticks(frames * frameRate.ticksPerFrame))
    }

    func removeMarkers() {
        let chosen = chosen
        edit("Delete \(count(chosen))", chosen.map { .remove($0.id) } + emptied(without: chosenMarkers))
    }

    func change(
        _ marker: Marker, name: String, number: String, note: String, sends: String? = nil, fades: OwnFades? = nil,
        time: Ticks
    ) {
        let tidy = { (text: String) in
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        var change = Change(marker.id).setting(.name, tidy(name)).setting(.number, tidy(number))
            .setting(.note, tidy(note)).setting(.time, time)
        if let sends { change = change.setting(.sends, tidy(sends)) }
        if let fades { change = fades.setting(change) }
        edit("Edit marker", [change])
    }

    func chooseAllMarkers() { chosenMarkers = Set(markers.map(\.id)) }

    /// Goes to the next marker in any lane, or the one before, and chooses it.
    func goToMarker(_ direction: Int) {
        let now = transport.position
        // While it plays, the one just passed isn't the one before.
        let near = transport.isPlaying ? 0.5 : 0.0005
        let there =
            direction > 0
            ? played.first { $0.time.seconds > now + 0.0005 } : played.last { $0.time.seconds < now - near }
        guard let there else { return }
        transport.seek(to: there.time.seconds)
        chosenMarkers = [there.id]
    }
}

/// "1:02.345", as it's typed: minutes and hours can be left out.
func moment(_ text: String) -> Ticks? {
    let parts = text.split(separator: ":", omittingEmptySubsequences: false).map {
        Double($0.trimmingCharacters(in: .whitespaces))
    }
    guard (1...3).contains(parts.count), !parts.contains(where: { $0 == nil || !$0!.isFinite || $0! < 0 }) else {
        return nil
    }
    let seconds = parts.reduce(0) { $0 * 60 + $1! }
    return seconds < 86_400 ? Ticks(seconds: seconds) : nil
}

func text(_ time: Ticks) -> String {
    let thousandths = Int((time.seconds * 1000).rounded())
    return String(format: "%d:%02d.%03d", thousandths / 60_000, thousandths / 1000 % 60, thousandths % 1000)
}
