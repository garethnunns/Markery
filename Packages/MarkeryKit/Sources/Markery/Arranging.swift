import AppKit
import MarkeryModel
import SwiftUI

/// Dragging the stems and lanes into order. It knows where each is on screen,
/// and works out where one that's being dragged would land.
@MainActor @Observable final class Arranger {
    enum Row: Hashable {
        case lane(String)
        case stem(String)
        /// All the drums together.
        case drums
        /// The row with Add Lane in, under the lanes at the top.
        case add
    }

    enum Target: Equatable {
        /// Before another lane there, or after them all.
        case lane(Document.LanePlace, before: String?)
        /// Before another row of stems, or after them all.
        case row(before: Row?)
        /// The same, among the drums.
        case drum(before: String?)
    }

    private(set) var moving: Row?
    /// Where the line is, and what it means.
    private(set) var landing: (y: Double, indent: Double, target: Target)?
    @ObservationIgnored var places: [Row: ClosedRange<Double>] = [:]
    /// Which view said so. One that's gone may have been replaced already.
    @ObservationIgnored fileprivate var tellers: [Row: UUID] = [:]
    /// Where the rows that scroll can be seen, under Main.
    @ObservationIgnored var seen: ClosedRange<Double>?
    @ObservationIgnored weak var finder: NSView?
    @ObservationIgnored private var pointer = 0.0
    @ObservationIgnored private var timer: Timer?

    func drag(_ row: Row, to y: Double, in document: Document) {
        if case .stem(let id) = row, document.stems.contains(where: { $0.id == id && ($0.isTimecode || $0.isMain) }) {
            return
        }
        guard document.canEdit, !document.isImporting else { return }
        moving = row
        pointer = y
        land(in: document)
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self, weak document] _ in
            MainActor.assumeIsolated { if let document { self?.scroll(in: document) } }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func drop(in document: Document) {
        if let moving, let target = landing?.target { document.put(moving, target) }
        cancel()
    }

    func cancel() {
        timer?.invalidate()
        (timer, moving, landing) = (nil, nil, nil)
    }

    private func land(in document: Document) {
        guard let moving else { return }
        let mains = Set(document.stems.filter(\.isMain).map(\.id))
        let all = Self.targets(for: moving, in: document, places).filter { place in
            // what has scrolled out of sight could be behind Main
            if case .lane(.stem(let id), _) = place.target, mains.contains(id) { return true }
            return seen?.contains(place.y) ?? true
        }
        landing = all.min { abs($0.y - pointer) < abs($1.y - pointer) }
    }

    /// Near the top or bottom, the rows scroll along under the pointer.
    private func scroll(in document: Document) {
        // the rows' places follow a moment after they've scrolled
        defer { land(in: document) }
        guard let view = finder?.enclosingScrollView, let whole = view.documentView, let seen else { return }
        // over Main, it's going there
        if seen.lowerBound > 0, pointer < seen.lowerBound { return }
        let edge = 36.0
        let over =
            pointer < seen.lowerBound + edge
            ? pointer - seen.lowerBound - edge : max(0, pointer - seen.upperBound + edge)
        let now = view.contentView.bounds
        let last = max(0, whole.bounds.height - now.height)
        let to = min(max(0, now.minY + min(max(-edge, over), edge) * 0.4), last)
        guard over != 0, abs(to - now.minY) > 0.1 else { return }
        view.contentView.setBoundsOrigin(NSPoint(x: now.minX, y: to))
        view.reflectScrolledClipView(view.contentView)
    }

    /// All the places something could go, and how far down each is.
    static func targets(for row: Row, in document: Document, _ places: [Row: ClosedRange<Double>])
        -> [(y: Double, indent: Double, target: Target)]
    {
        var found: [(y: Double, indent: Double, target: Target)] = []
        let rows = document.stemRows
        let name = { (group: Document.StemGroup) -> Row in
            if case .stem(let stem) = group { .stem(stem.id) } else { .drums }
        }
        switch row {
        case .lane(let id):
            func add(_ place: Document.LanePlace, under start: Double?, _ indent: Double) {
                let lanes = document.lanes(at: place).filter { $0.id != id }
                for lane in lanes {
                    if let y = places[.lane(lane.id)]?.lowerBound {
                        found.append((y, indent, .lane(place, before: lane.id)))
                    }
                }
                let end = lanes.last.map { places[.lane($0.id)]?.upperBound } ?? start
                if let end { found.append((end, indent, .lane(place, before: nil))) }
            }
            add(.top, under: places[.add]?.lowerBound, 0)
            for group in rows {
                if case .drums = group {
                    if document.foldsDrums || !document.lanes(at: .drums).isEmpty {
                        add(.drums, under: places[.drums]?.upperBound, 16)
                    }
                    if document.foldsDrums { continue }
                }
                for stem in group.stems where document.beside(.stem(stem.id)) != nil {
                    add(.stem(stem.id), under: places[.stem(stem.id)]?.upperBound, 16)
                }
            }
        case .stem, .drums:
            let bottom = places.values.map(\.upperBound).max() ?? 0
            if case .stem(let id) = row, let kit = rows.first(where: { name($0) == .drums })?.stems,
                kit.contains(where: { $0.id == id })
            {
                for stem in kit {
                    if let y = places[.stem(stem.id)]?.lowerBound { found.append((y, 16, .drum(before: stem.id))) }
                }
                let after = rows.firstIndex { name($0) == .drums }! + 1
                let end = after < rows.count ? places[name(rows[after])]?.lowerBound : bottom
                if let end { found.append((end, 16, .drum(before: nil))) }
                return found
            }
            for group in rows where !group.isMain {
                if let y = places[name(group)]?.lowerBound { found.append((y, 0, .row(before: name(group)))) }
            }
            found.append((bottom, 0, .row(before: nil)))
        case .add: break
        }
        return found
    }
}

extension Document {
    /// What a lane's `below` says to be somewhere, or nil if none would put it
    /// there. Lanes are the same in all tracks, so it goes by the stem's type,
    /// or by its name if it has none or isn't the first of its type.
    func beside(_ place: LanePlace) -> String? {
        switch place {
        case .top: return "top"
        case .drums: return "drums"
        case .stem(let id):
            guard let stem = stems.first(where: { $0.id == id }), !stem.isTimecode else { return nil }
            let first = stems.first { !$0.isTimecode && $0.type?.id == stem.type?.id }
            if let type = stem.type?.id, first?.id == id { return type }
            return self.stem(called: stem.name)?.id == id ? "stem:" + stem.name : nil
        }
    }

    func put(_ row: Arranger.Row, _ target: Arranger.Target) {
        switch (row, target) {
        case (.lane(let id), .lane(let place, let next)):
            guard let lane = lanes.first(where: { $0.id == id }), let below = beside(place) else { return }
            let group = lanes(at: place).filter { $0.id != id }
            let at = group.firstIndex { $0.id == next } ?? group.count
            let last = at > 0 ? group[at - 1].item[.order] : nil
            var change = Change(id)
            if at == group.count || group[at].id != self.next(after: id, in: place) {
                change = change.setting(.order, Order.between(last, at < group.count ? group[at].item[.order] : nil))
            }
            // Where it would be anyway doesn't need saying.
            if self.place(of: lane) != place {
                let usual = self.place(of: lane, below: nil) == place
                change = change.setting(.below, usual ? nil : below)
            }
            edit("Move \(lane.name)", [change])
        case (.stem(let id), .drum(let next)):
            guard let track, let kit = stemRows.first(where: { $0.id == "drums" })?.stems,
                let moved = kit.first(where: { $0.id == id }), next != id
            else { return }
            var order = kit.map(\.id).filter { $0 != id }
            order.insert(id, at: order.firstIndex { $0 == next } ?? order.count)
            guard order != kit.map(\.id) else { return }
            let changes = sorted(stemRows.flatMap { $0.id == "drums" ? order : $0.stems.map(\.id) })
            edit("Move \(moved.name)", changes + [Change(track.id).setting(.ordersDrums, true)])
        case (.stem, .row(let next)), (.drums, .row(let next)):
            var rows = stemRows
            let key = { (row: Arranger.Row) -> String in if case .stem(let id) = row { id } else { "drums" } }
            guard next != row, let from = rows.firstIndex(where: { $0.id == key(row) }) else { return }
            let moved = rows.remove(at: from)
            let to = next.flatMap { next in rows.firstIndex { $0.id == key(next) } } ?? rows.count
            guard to != from else { return }
            rows.insert(moved, at: to)
            let name = if case .stem(let stem) = moved { stem.name } else { "drums" }
            edit("Move \(name)", sorted(rows.flatMap { $0.stems.map(\.id) }))
        default: break
        }
    }

    private func next(after lane: String, in place: LanePlace) -> String? {
        let group = lanes(at: place)
        guard let at = group.firstIndex(where: { $0.id == lane }), at + 1 < group.count else { return nil }
        return group[at + 1].id
    }

    /// The changes that put the stems in this order. The timecode stays first.
    private func sorted(_ ids: [String]) -> [Change] {
        var last: String?
        return (timecode.map(\.id) + ids).map { id in
            last = Order.between(last, nil)
            return Change(id).setting(.order, last)
        }
    }
}

extension View {
    /// Says where a row is.
    func arranged(_ row: Arranger.Row, in document: Document) -> some View {
        modifier(Arranged(row: row, arranger: document.arranger))
    }

    /// For a row's heading, to drag it by.
    @ViewBuilder func arranges(_ row: Arranger.Row, in document: Document, isButton: Bool = false) -> some View {
        let arranger = document.arranger
        let drag = DragGesture(minimumDistance: 5, coordinateSpace: .named(ArrangerLine.space))
            .onChanged { arranger.drag(row, to: $0.location.y, in: document) }
            .onEnded { _ in arranger.drop(in: document) }
        // A button would keep the press to itself.
        if isButton { highPriorityGesture(drag) } else { gesture(drag) }
    }
}

private struct Arranged: ViewModifier {
    let row: Arranger.Row
    let arranger: Arranger
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .opacity(arranger.moving == row ? 0.4 : 1)
            .onGeometryChange(for: ClosedRange<Double>.self) {
                let frame = $0.frame(in: .named(ArrangerLine.space))
                return frame.minY...max(frame.minY, frame.maxY)
            } action: {
                arranger.places[row] = $0
                arranger.tellers[row] = id
            }
            .onDisappear {
                guard arranger.tellers[row] == id else { return }
                (arranger.places[row], arranger.tellers[row]) = (nil, nil)
            }
    }
}

/// Where what's being dragged will land.
struct ArrangerLine: View {
    static let space = "rows"
    let arranger: Arranger

    var body: some View {
        if let landing = arranger.landing {
            HStack(spacing: 0) {
                Circle().stroke(.tint, lineWidth: 2).frame(width: 7, height: 7)
                Rectangle().fill(.tint).frame(height: 2)
            }
            .padding(.leading, 4 + landing.indent)
            .offset(y: landing.y - 4)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Finds what the rows scroll in.
struct ScrollFinder: NSViewRepresentable {
    let arranger: Arranger

    final class Finder: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }
    func makeNSView(context: Context) -> Finder {
        let view = Finder()
        arranger.finder = view
        return view
    }
    func updateNSView(_ view: Finder, context: Context) {}
}
