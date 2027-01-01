import Foundation
import MarkeryModel

/// A track's page of executors, with its sequences on.
extension GrandMA3 {
    public struct Page: Equatable, Sendable {
        /// What's on an executor.
        public struct Seat: Equatable, Sendable {
            public var name: String
            /// Its number, if it's a sequence.
            public var sequence: Int?
            var key: String?
            var fader: String?
        }
        public var number: Int
        public var name: String
        public var isNew: Bool
        /// It's called something else, from when the track was.
        public var isRenamed = false
        public var on: [Int: Seat] = [:]

        /// What's in the way of one of a track's own sequences.
        public func others(than tracks: [Track]) -> [Int: String] {
            on.filter { seat in !tracks.contains { Self.isOf($0, seat.value) } }.mapValues(\.name)
        }
        static func isOf(_ track: Track, _ seat: Seat) -> Bool {
            guard let sequence = seat.sequence else { return false }
            return track.number.map { $0 == sequence } ?? (seat.name == track.sequence)
        }
    }

    /// The track's page: the one it's been given, or the one with its name, or
    /// else a new one after all the others.
    public func page(for sheet: TrackSheet, since synced: Synced? = nil) async throws -> Page {
        let pages: Pages = try await get("pages")
        let name = Self.tidy(Self.title(sheet))
        func there(_ page: Pages.Page, as name: String, isRenamed: Bool = false) async throws -> Page {
            let all: Executors = try await get("pages/\(page.no)")
            var found = Page(number: page.no, name: name, isNew: false, isRenamed: isRenamed)
            for one in all.executors {
                guard let object = one.object else { continue }
                found.on[one.no] = .init(
                    name: object.name ?? "", sequence: object.class == "Sequence" ? object.no : nil, key: one.key,
                    fader: one.faderFunction)
            }
            return found
        }
        if let number = sheet.desk.page {
            guard let page = pages.pages.first(where: { $0.no == number }) else {
                return Page(number: number, name: name, isNew: true)
            }
            return try await there(page, as: page.name ?? "")
        }
        if let page = pages.pages.first(where: { $0.name == name }) { return try await there(page, as: name) }
        if let synced, let page = pages.pages.first(where: { $0.name == synced.name }) {
            return try await there(page, as: name, isRenamed: true)
        }
        return Page(number: (pages.pages.map(\.no).max() ?? 0) + 1, name: name, isNew: true)
    }

    /// Which executor each goes on. One that's on the page already stays there,
    /// unless the project says where it goes.
    public static func seats(_ tracks: [Track], kept: [String: Int], on page: Page?) -> [String: Int] {
        var kept = kept
        for track in tracks where kept[track.source] == nil {
            kept[track.source] = page.flatMap { seat(of: track, $0) }
        }
        return Desk.seats(
            tracks.map { .init(source: $0.source, isMain: $0.isMain, isFader: $0.style == .fader) }, kept: kept,
            around: Set(page?.others(than: tracks).keys.map(\.self) ?? []))
    }

    /// Where it is on a page, or the first if it's there twice.
    private static func seat(of track: Track, _ page: Page, wanted: Int? = nil) -> Int? {
        let all = page.on.filter { Page.isOf(track, $0.value) }.keys
        return wanted.flatMap { all.contains($0) ? $0 : nil } ?? all.min()
    }

    /// Works out where they go, and what isn't the same there. Those that aren't
    /// on the page yet go on it without being asked about.
    static func seat(_ plan: inout Plan, kept: [String: Int], since synced: Synced?) {
        guard let page = plan.page else { return }
        let seats = seats(plan.tracks, kept: kept, on: page)
        let others = page.others(than: plan.tracks)
        // another page has nothing to do with this one
        let base = !page.isNew && synced?.page == page.number ? synced : nil
        for place in plan.tracks.indices {
            let track = plan.tracks[place]
            let wanted = seats[track.source] ?? 0
            let on = seat(of: track, page, wanted: wanted)
            (plan.tracks[place].executor, plan.tracks[place].on) = (wanted, on)
            let was = base?.track(track.source)?.executor
            guard on ?? 0 != wanted, on != nil || (was ?? 0) > 0 else { continue }
            let from: Difference.From =
                was == nil || was == on ?? 0 ? .markery : was == wanted ? .there : .both
            func name(_ executor: Int) -> String { executor == 0 ? "Not on it" : "\(executor)" }
            var one = Difference(
                id: "\(track.source) executor", source: track.source, lane: track.lane, what: .executor,
                kind: .changed, from: from, title: "Executor", markery: name(wanted), there: name(on ?? 0))
            if others[wanted] != nil { one.ways.removeAll { $0 == .send } }
            one.way =
                from == .there ? .bring : from == .markery && one.ways.contains(.send) ? .send : .leave
            plan.differences.append(one)
        }
    }

    /// Where they'd all be once what's been chosen is done, to keep.
    public static func seats(_ plan: Plan, _ ways: [String: Difference.Way]) -> [String: Int] {
        let brought = Set(
            plan.differences.filter { $0.what == .executor && $0.way(in: ways) == .bring }.map(\.source))
        return Dictionary(
            plan.tracks.map { ($0.source, brought.contains($0.source) ? $0.on ?? 0 : $0.executor) }
        ) { first, _ in first }
    }

    /// What goes on which executor, and which are left with nothing on.
    /// `moving` are the differences to send.
    static func moves(_ plan: Plan, _ sequences: [String: Int], moving: Set<String>) -> (
        puts: [(executor: Int, track: Track)], clears: [Int]
    ) {
        guard let page = plan.page else { return ([], []) }
        let asked = Set(plan.differences.filter { $0.what == .executor }.map(\.source))
        let going = plan.tracks.filter {
            sequences[$0.source] != nil && $0.on ?? 0 != $0.executor
                && (!asked.contains($0.source) || moving.contains($0.source))
        }
        let others = page.others(than: plan.tracks)
        // what's left where it is isn't put out of its place by another
        let staying = Set(plan.tracks.filter { track in !going.contains { $0.source == track.source } }.map(\.on))
        let able = going.filter {
            $0.executor == 0 || others[$0.executor] == nil && !staying.contains($0.executor)
        }
        let puts = able.filter { $0.executor > 0 }.map { ($0.executor, $0) }
        let taken = Set(puts.map(\.0))
        return (puts, able.compactMap(\.on).filter { !taken.contains($0) }.sorted())
    }

    /// Puts the sequences where they go. What's on an executor that isn't one of
    /// them is never touched.
    func seat(_ plan: Plan, _ sequences: [String: Int], moving: Set<String>) async throws {
        guard let page = plan.page else { return }
        let (puts, clears) = Self.moves(plan, sequences, moving: moving)
        if page.isRenamed { try await run("Label Page \(page.number) \"\(page.name)\"") }
        if page.isNew, !puts.isEmpty { try await run("Store Page \(page.number) \"\(page.name)\" /NoConfirm") }
        try await put(
            Dictionary(puts.map { ($0.executor, "Sequence \(sequences[$0.track.source]!)") }) { $1 }, on: page.number)
        // not by its place in the page, which moves the ones after it along
        for executor in clears { try await run("Delete Page \(page.number).\(executor) /NoConfirm") }
        for (executor, track) in puts {
            let does = Self.does(track, on: executor, of: page)
            guard !does.isEmpty else { continue }
            let _: Ignored = try await send(
                "PATCH", "show/DataPools/1/Pages/\(page.number)/\(executor)", ["properties": does])
        }
    }

    /// What its key and fader do. They stay with the executor and not with
    /// what's on it, so one that moves takes its own along.
    static func does(_ track: Track, on executor: Int, of page: Page) -> [String: String] {
        if let old = track.on.flatMap({ page.on[$0] }) {
            return ["Key": old.key, "Fader": old.fader].compactMapValues { $0.flatMap { $0.isEmpty ? nil : $0 } }
        }
        var does = page.on[executor] == nil ? [:] : ["Key": "Go+", "Fader": "Master"]
        if track.style == .hits { does["Key"] = "Top" }
        if track.style == .fader { does["Fader"] = "Temp" }
        return does
    }

    /// Puts things on a page's executors. grandMA3 can say OK to these and leave
    /// some out, until it's asked again.
    func put(_ objects: [Int: String], on page: Int) async throws {
        var left = objects
        for attempt in 0..<8 where !left.isEmpty {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            for (executor, object) in left.sorted(by: { $0.key < $1.key }) {
                try await run("Assign \(object) At Page \(page).\(executor)")
            }
            let there: Executors = try await get("pages/\(page)")
            for one in there.executors {
                guard let object = one.object, let kind = object.class, let no = object.no else { continue }
                if left[one.no] == "\(kind) \(no)" { left[one.no] = nil }
            }
        }
        guard left.isEmpty else {
            let which = left.keys.sorted().map { "\(page).\($0)" }.formatted(.list(type: .and))
            throw Failure(errorDescription: "grandMA3 wouldn't put anything on \(which). Try again.")
        }
    }
}
