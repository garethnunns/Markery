import Foundation

extension Field where T == Bool {
    /// A track that's a recording of a whole show, whose sections say which
    /// tracks are played in it.
    public static var show: Self { .init("show") }
}

extension Field where T == String {
    /// The track that's played in a section of a show. The section's `version`
    /// is the one of that track's that plays this part of the recording.
    public static var plays: Self { .init("plays") }
}

/// A track in a recording of a whole show.
public struct ShowTrack: Hashable, Identifiable, Sendable {
    public let id = UUID()
    public var name: String
    /// The one in the project that it is, or nil for a new one.
    public var existing: String?
    /// Where in the show it starts, which can be a little before the recording
    /// does, and where the next takes over.
    public var start: Ticks
    public var end: Ticks
    /// At its start.
    public var timecode: Timecode?
    /// The show's section it's from.
    public var section: String?
    public var isOn = true

    public init(
        name: String, existing: String? = nil, start: Ticks, end: Ticks, timecode: Timecode? = nil,
        section: String? = nil, isOn: Bool = true
    ) {
        (self.name, self.existing, self.start, self.end) = (name, existing, start, end)
        (self.timecode, self.section, self.isOn) = (timecode, section, isOn)
    }
}

extension Project {
    /// The show a version of a track plays a part of, and the section that is.
    public func show(of version: String) -> (show: Item, section: Item)? {
        for section in all(.section) where section[.version] == version && section[.plays] != nil {
            if let show = section[.track].flatMap({ self[$0] }), !show.isRemoved, show.kind == .track {
                return (show, section)
            }
        }
        return nil
    }

    /// How much later a moment is in a show than in a version of a track that
    /// plays part of it, going by a file they both play.
    public func shift(from version: String, to show: Item) -> Ticks? {
        let clips = all(.clip, of: .version, version)
        for other in all(.clip, of: .version, show[.version] ?? "") {
            guard let clip = clips.first(where: { $0[.media] != nil && $0[.media] == other[.media] }) else { continue }
            let place = { (clip: Item) in MediaPart(URL(filePath: "/"), clip: clip).offset }
            return place(clip) - place(other)
        }
        return nil
    }

    /// What gives tracks their parts of a show: a new version of the ones that
    /// are there, and the rest as new tracks after it in the list. Each part
    /// plays on past where the next track takes over by `runsOn`, so that how
    /// one goes into the other can be seen. The show's sections say which is
    /// which. One that was given its part before has it put right.
    public func split(
        _ show: Item, into tracks: [ShowTrack], named name: String, runsOn: Ticks, takesMarkers: Bool, list: String?
    ) -> [Change] {
        var changes: [Change] = show[.show] == true ? [] : [Change(show.id).setting(.show, true)]
        // as they are in the show, for the tracks it adds
        let stems = all(.stem, of: .track, show.id).sorted(by: .order).map(\.id)
        let place = { (clip: Item) in clip[.stem].flatMap(stems.firstIndex) ?? stems.count }
        let clips = all(.clip, of: .version, show[.version] ?? "").filter {
            $0[.stem].flatMap { self[$0] }?.isRemoved == false && $0[.media].flatMap { self[$0] } != nil
        }.sorted { place($0) < place($1) }
        let isVideo = { (clip: Item) in clip[.media].flatMap { self[$0] }?.isVideo == true }
        // a pattern can go on past the end of a track, so its repeats are markers
        // of their own
        let markers =
            played(in: show.id).map { ($0.marker, $0.time) }
            + all(.note, of: .track, show.id).compactMap { note in note[.time].map { (note, $0) } }
        let there = all(.section, of: .track, show.id)

        // after the show, if it's in the list
        let items = list.map { all(.item, of: .list, $0).sorted(by: .order) } ?? []
        let itself = items.firstIndex { $0[.track] == show.id }
        var last = itself.map { items[$0][.order] } ?? items.last?[.order]
        let next = itself.flatMap { $0 + 1 < items.count ? items[$0 + 1][.order] : nil }

        for part in tracks where part.isOn {
            // the one it's from, or one that's there from the last time
            let at = max(Ticks(0), part.start)
            let section =
                part.section.flatMap { self[$0] }
                ?? there.first { abs((($0[.time] ?? Ticks(-1)) - at).seconds) < 0.5 }
            var version = section?[.version].flatMap { self[$0] }.flatMap { $0.isRemoved ? nil : $0.id }
            let track: String
            if let existing = part.existing.flatMap({ self[$0] }), !existing.isRemoved {
                track = existing.id
                if let known = version, self[known]?[.track] != track { version = nil }
                if version == nil {
                    let order = versions(of: track).compactMap { $0[.order] }.max()
                    let new = Change(new: .version).setting(.track, track).setting(.name, name)
                        .setting(.order, Order.between(order, nil))
                    changes.append(new)
                    version = new.id
                }
            } else {
                let new = Change(new: .track)
                let first = Change(new: .version).setting(.track, new.id).setting(.name, name)
                    .setting(.order, Order.start(0))
                changes += [
                    new.setting(.name, part.name).setting(.version, first.id)
                        .setting(.startTimecode, part.timecode?.description), first,
                ]
                (track, version) = (new.id, first.id)
                if let list {
                    last = Order.between(last, next)
                    changes.append(Change(new: .item).setting(.list, list).setting(.track, track).setting(.order, last))
                }
            }

            // its clips, on the stems of the same names if it has them
            let old = all(.clip, of: .version, version!)
            changes += old.map { .remove($0.id) }
            var stems = all(.stem, of: .track, track).sorted(by: .order)
            let own = versions(of: track).flatMap { all(.clip, of: .version, $0.id) }
            let videos = Set(own.filter(isVideo).compactMap { $0[.stem] })
            var order = stems.compactMap { $0[.order] }.max()
            for clip in clips {
                guard let stem = clip[.stem].flatMap({ self[$0] }), let ends = end(of: clip) else { continue }
                let begins = clip[.time] ?? Ticks(0)
                let (from, to) = (max(begins, part.start), min(ends, part.end + runsOn))
                guard to > from else { continue }
                let isIt = { (other: Item) in
                    guard videos.contains(other.id) == isVideo(clip) else { return false }
                    if stem[.stemType] == StemType.timecode.id { return other[.stemType] == stem[.stemType] }
                    return (other[.name] ?? "").localizedCaseInsensitiveCompare(stem[.name] ?? "") == .orderedSame
                }
                let id: String
                if let known = stems.firstIndex(where: isIt) {
                    id = stems.remove(at: known).id
                } else {
                    order = Order.between(order, nil)
                    let new = Change(new: .stem).setting(.track, track).setting(.name, stem[.name])
                        .setting(.stemType, stem[.stemType]).setting(.order, order).setting(.gain, stem[.gain])
                        .setting(.muted, stem[.muted]).setting(.output, stem[.output])
                        .setting(.colour, stem[.colour]).setting(.side, stem[.side])
                    changes.append(new)
                    id = new.id
                }
                changes.append(
                    Change(new: .clip).setting(.stem, id).setting(.version, version).setting(.media, clip[.media])
                        .setting(.time, from - part.start)
                        .setting(.mediaStart, (clip[.mediaStart] ?? Ticks(0)) + from - begins)
                        .setting(.length, to - from).setting(.fileChannels, clip[.fileChannels])
                        .setting(.mono, clip[.mono]).setting(.trim, clip[.trim]))
            }

            if takesMarkers, section?[.version] == nil {
                for (marker, time) in markers where time >= part.start && time < part.end {
                    var copy: [String: Value] = [:]
                    for (name, field) in marker.fields where name != "removed" { copy[name] = field.value }
                    changes.append(
                        Change(UUID().uuidString.lowercased(), copy).setting(.track, track)
                            .setting(.time, time - part.start))
                }
            }

            // and the show says that's what it is
            let title = part.existing.flatMap { self[$0]?[.name] } ?? part.name
            if let section {
                changes.append(Change(section.id).setting(.plays, track).setting(.version, version))
            } else {
                changes.append(
                    Change(new: .section).setting(.track, show.id).setting(.time, at).setting(.name, title)
                        .setting(.colour, Colours.lanes[changes.count % Colours.lanes.count].1)
                        .setting(.plays, track).setting(.version, version))
            }
        }
        return changes
    }
}
