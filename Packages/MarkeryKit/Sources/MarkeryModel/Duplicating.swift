import Foundation

extension Project {
    /// What adds another stem just like this one, after it, in all the versions
    /// it's in. They play the same files, so nothing is copied on the disk.
    public func duplicating(stem: String) -> (id: String, changes: [Change])? {
        guard let stem = self[stem], stem.kind == .stem, !stem.isRemoved, let track = stem[.track] else {
            return nil
        }
        let others = all(.stem, of: .track, track)
        let order = stem[.order] ?? ""
        let next = others.compactMap { $0[.order] }.filter { $0 > order }.min()
        let id = UUID().uuidString.lowercased()
        let copy = Change(id, stem.fields.mapValues(\.value))
            .setting(.name, Self.next(after: stem[.name] ?? "", in: others.compactMap { $0[.name] }))
            .setting(.order, Order.between(stem[.order], next))
        let clips = all(.clip, of: .stem, stem.id).sorted { $0.id < $1.id }.map {
            Change(UUID().uuidString.lowercased(), $0.fields.mapValues(\.value)).setting(.stem, id)
        }
        return (id, [copy] + clips)
    }

    /// What gives a file's channels a stem each, so each can be turned down,
    /// sent somewhere or taken out. If some of them are `timecode`, the rest
    /// stay together. Nothing's copied: they all play the same file.
    public func splitting(stem: String, media: String, channels: Int, timecode: [Int]) -> [Change] {
        guard let item = self[stem], item.kind == .stem, !item.isRemoved, let track = item[.track], channels > 1 else {
            return []
        }
        let sound = (1...channels).filter { !timecode.contains($0) }
        guard !sound.isEmpty else { return [Change(stem).setting(.stemType, StemType.timecode.id)] }
        let clips = all(.clip, of: .stem, stem).filter { $0[.media] == media }.sorted { $0.id < $1.id }
        let own = timecode.isEmpty ? [sound[0]] : Array(sound.prefix(2))
        var changes = clips.map { Change($0.id).setting(.fileChannels, own).setting(.mono, nil) }

        let others = all(.stem, of: .track, track)
        var names = others.compactMap { $0[.name] }
        var order = item[.order]
        let next = others.compactMap { $0[.order] }.filter { $0 > order ?? "" }.min()
        for channel in timecode.isEmpty ? Array(sound.dropFirst()) : [timecode[0]] {
            let id = UUID().uuidString.lowercased()
            order = Order.between(order, next)
            var new = Change(id, item.fields.mapValues(\.value)).setting(.order, order).setting(.solo, nil)
            if timecode.isEmpty {
                let name = Self.next(after: item[.name] ?? "", in: names)
                names.append(name)
                new = new.setting(.name, name)
            } else {
                // as an import has it: it isn't sent anywhere until it's asked for
                new = new.setting(.name, "Timecode").setting(.stemType, StemType.timecode.id).setting(.output, nil)
                    .setting(.gain, nil).setting(.muted, nil).setting(.side, nil)
            }
            changes.append(new)
            changes += clips.map {
                Change(UUID().uuidString.lowercased(), $0.fields.mapValues(\.value)).setting(.stem, id)
                    .setting(.fileChannels, [channel]).setting(.mono, nil)
            }
        }
        if !timecode.isEmpty, self[StemType.timecode.id] == nil { changes.append(StemType.timecode.change) }
        return changes
    }

    /// "Kick 2" after "Kick", or the next number that isn't taken.
    static func next(after name: String, in taken: [String]) -> String {
        let parts = name.split(separator: " ", omittingEmptySubsequences: false)
        var (start, number) = (name, 2)
        if parts.count > 1, let last = Int(parts[parts.count - 1]), (1..<1_000).contains(last) {
            (start, number) = (parts.dropLast().joined(separator: " "), last + 1)
        }
        let taken = Set(taken.map { $0.lowercased() })
        while taken.contains("\(start) \(number)".lowercased()) { number += 1 }
        return "\(start) \(number)"
    }
}
