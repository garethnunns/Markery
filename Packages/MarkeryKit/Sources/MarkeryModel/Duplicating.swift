import Foundation

extension Project {
    /// What adds another stem just like this one, after it, in all the versions
    /// it's in. They play the same files, so nothing is copied on the disk.
    public func duplicating(track: String) -> (id: String, changes: [Change])? {
        guard let track = self[track], track.kind == .track, !track.isRemoved, let song = track[.song] else {
            return nil
        }
        let others = all(.track, of: .song, song)
        let order = track[.order] ?? ""
        let next = others.compactMap { $0[.order] }.filter { $0 > order }.min()
        let id = UUID().uuidString.lowercased()
        let copy = Change(id, track.fields.mapValues(\.value))
            .setting(.name, Self.next(after: track[.name] ?? "", in: others.compactMap { $0[.name] }))
            .setting(.order, Order.between(track[.order], next))
        let clips = all(.clip, of: .track, track.id).sorted { $0.id < $1.id }.map {
            Change(UUID().uuidString.lowercased(), $0.fields.mapValues(\.value)).setting(.track, id)
        }
        return (id, [copy] + clips)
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
