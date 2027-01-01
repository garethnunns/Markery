import Foundation

/// Something that can be shown beside the timeline.
enum Panel: String, Codable, CaseIterable {
    case tracks, markers, notes, stem, lyrics, video, versions, history, show, waterfall, desk

    var name: String {
        switch self {
        case .tracks: "Tracks"
        case .markers: "Markers"
        case .notes: "Notes"
        case .stem: "Details"
        case .lyrics: "Lyrics"
        case .video: "Video"
        case .versions: "Versions"
        case .history: "History"
        case .show: "Show View"
        case .waterfall: "Waterfall"
        case .desk: "grandMA3 Page"
        }
    }

    var icon: String {
        switch self {
        case .tracks: "sidebar.left"
        case .markers: "list.bullet"
        case .notes: "note.text"
        case .stem: "slider.horizontal.3"
        case .lyrics: "quote.bubble"
        case .video: "film"
        case .versions: "square.stack"
        case .history: "clock.arrow.circlepath"
        case .show: "timer"
        case .waterfall: "arrow.down.to.line"
        case .desk: "square.grid.3x2"
        }
    }
}

/// Which panels are open, where, and how big. The timeline has what's left.
struct Layout: Codable, Equatable {
    enum Edge: String, Codable, CaseIterable { case left, right, bottom }

    /// The panels along one edge: one above another at the sides, and side by
    /// side at the bottom.
    struct Dock: Codable, Equatable {
        var panels: [Panel] = []
        /// How far it comes in from the edge.
        var size: Double
        /// How much of the edge each panel has, against the others.
        var shares: [Double] = []

        /// Where each starts and ends, from 0 to 1.
        var parts: [Range<Double>] {
            let all = max(shares.reduce(0, +), 0.001)
            var from = 0.0
            return shares.map { share in
                defer { from += share / all }
                return from..<(from + share / all)
            }
        }
    }

    var left = Dock(panels: [.tracks], size: 230, shares: [1])
    var right = Dock(size: 380)
    var bottom = Dock(size: 240)
    /// Where the ones that are closed were.
    private var homes: [String: Edge] = [:]

    /// A panel in a window of its own, on any screen.
    struct Own: Codable, Equatable {
        var panel: Panel
        var frame: CGRect
    }

    // Nil when there are none, as in layouts saved before there were any.
    private var own: [Own]?
    private var closedOwn: [Own]?
    var windows: [Own] { own ?? [] }
    static let windowSize = CGSize(width: 420, height: 520)

    subscript(edge: Edge) -> Dock {
        get {
            switch edge {
            case .left: left
            case .right: right
            case .bottom: bottom
            }
        }
        set {
            switch edge {
            case .left: left = newValue
            case .right: right = newValue
            case .bottom: bottom = newValue
            }
        }
    }

    func edge(of panel: Panel) -> Edge? { Edge.allCases.first { self[$0].panels.contains(panel) } }
    func shows(_ panel: Panel) -> Bool { edge(of: panel) != nil || windows.contains { $0.panel == panel } }

    mutating func show(_ panel: Panel) {
        guard !shows(panel) else { return }
        if let was = closedOwn?.first(where: { $0.panel == panel }) { return move(panel, toWindow: was.frame) }
        let edge = homes[panel.rawValue] ?? (panel == .tracks ? .left : panel == .desk ? .bottom : .right)
        insert(panel, at: edge, panel == .tracks ? 0 : self[edge].panels.count)
    }

    mutating func hide(_ panel: Panel) {
        if let was = windows.first(where: { $0.panel == panel }) {
            own = Self.without(panel, own)
            closedOwn = (Self.without(panel, closedOwn) ?? []) + [was]
            return
        }
        guard let edge = edge(of: panel), let place = self[edge].panels.firstIndex(of: panel) else { return }
        self[edge].panels.remove(at: place)
        self[edge].shares.remove(at: place)
        homes[panel.rawValue] = edge
        closedOwn = Self.without(panel, closedOwn)
    }

    private static func without(_ panel: Panel, _ all: [Own]?) -> [Own]? {
        let left = (all ?? []).filter { $0.panel != panel }
        return left.isEmpty ? nil : left
    }

    /// Out to a window of its own.
    mutating func move(_ panel: Panel, toWindow frame: CGRect) {
        hide(panel)
        closedOwn = Self.without(panel, closedOwn)
        own = windows + [Own(panel: panel, frame: frame)]
    }

    /// Its window has been moved.
    mutating func place(_ panel: Panel, at frame: CGRect) {
        guard let place = windows.firstIndex(where: { $0.panel == panel }), windows[place].frame != frame else {
            return
        }
        own?[place].frame = frame
    }

    /// Where a window goes with the screens there are: the one it was on may
    /// not be plugged in. Its heading has to be somewhere it can be got hold of.
    static func onScreen(_ frame: CGRect, _ screens: [CGRect]) -> CGRect {
        let heading = CGRect(x: frame.minX, y: frame.maxY - 28, width: frame.width, height: 28)
        let isSeen = screens.contains { screen in
            let seen = screen.intersection(heading)
            return seen.width >= min(100, frame.width) && seen.height >= 20
        }
        guard !isSeen, let screen = screens.first else { return frame }
        let size = CGSize(width: min(frame.width, screen.width), height: min(frame.height, screen.height))
        return CGRect(
            x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
    }

    mutating func toggle(_ panel: Panel) { if shows(panel) { hide(panel) } else { show(panel) } }

    /// To a place among the ones at an edge, counted as they are now.
    mutating func move(_ panel: Panel, to edge: Edge, at place: Int? = nil) {
        var place = place ?? self[edge].panels.count
        if let from = self[edge].panels.firstIndex(of: panel) {
            if place == from || place == from + 1 { return }
            if place > from { place -= 1 }
        }
        hide(panel)
        closedOwn = Self.without(panel, closedOwn)
        insert(panel, at: edge, place)
    }

    private mutating func insert(_ panel: Panel, at edge: Edge, _ place: Int) {
        let place = min(max(0, place), self[edge].panels.count)
        let shares = self[edge].shares
        self[edge].panels.insert(panel, at: place)
        self[edge].shares.insert(shares.isEmpty ? 1 : shares.reduce(0, +) / Double(shares.count), at: place)
    }

    /// Moves the line between two panels at an edge, by part of the edge.
    mutating func resize(_ edge: Edge, after place: Int, from old: Dock, by part: Double) {
        guard old.shares.indices.contains(place + 1), self[edge].panels == old.panels else { return }
        let all = old.shares.reduce(0, +)
        let least = 0.12 * all
        let both = old.shares[place] + old.shares[place + 1]
        guard both > 2 * least else { return }
        let first = min(max(least, old.shares[place] + part * all), both - least)
        self[edge].shares[place] = first
        self[edge].shares[place + 1] = both - first
    }

    // MARK: On screen

    static let least: [Edge: Double] = [.left: 180, .right: 240, .bottom: 120]
    /// What the timeline is never smaller than.
    static let timeline = CGSize(width: 480, height: 220)

    /// How big each edge is in a window of this size: what it wants, or less
    /// if the timeline would have no room.
    func sizes(in window: CGSize) -> [Edge: Double] {
        func want(_ edge: Edge) -> Double { self[edge].panels.isEmpty ? 0 : max(self[edge].size, Self.least[edge]!) }
        var (left, right) = (want(.left), want(.right))
        let room = max(0, window.width - Self.timeline.width)
        if left + right > room {
            let scale = room / (left + right)
            (left, right) = (left * scale, right * scale)
        }
        return [.left: left, .right: right, .bottom: min(want(.bottom), max(0, window.height - Self.timeline.height))]
    }

    func frames(in window: CGSize) -> [Edge: CGRect] {
        let sizes = sizes(in: window)
        let (left, right, bottom) = (sizes[.left]!, sizes[.right]!, sizes[.bottom]!)
        return [
            .left: CGRect(x: 0, y: 0, width: left, height: window.height),
            .right: CGRect(x: window.width - right, y: 0, width: right, height: window.height),
            .bottom: CGRect(x: left, y: window.height - bottom, width: window.width - left - right, height: bottom),
        ]
    }

    /// Where a panel that's dragged here would go: among the ones at an edge,
    /// or to an edge that has none if it's near it.
    func place(at point: CGPoint, in window: CGSize) -> (edge: Edge, place: Int, frame: CGRect)? {
        let frames = frames(in: window)
        for edge in Edge.allCases where !self[edge].panels.isEmpty && frames[edge]!.contains(point) {
            let frame = frames[edge]!
            let isAcross = edge == .bottom
            let along = isAcross ? (point.x - frame.minX) / frame.width : (point.y - frame.minY) / frame.height
            let parts = self[edge].parts
            let place = parts.firstIndex { along < ($0.lowerBound + $0.upperBound) / 2 } ?? parts.count
            let line = place < parts.count ? parts[place].lowerBound : 1
            let mark =
                isAcross
                ? CGRect(x: frame.minX + line * frame.width - 2, y: frame.minY, width: 4, height: frame.height)
                : CGRect(x: frame.minX, y: frame.minY + line * frame.height - 2, width: frame.width, height: 4)
            return (edge, place, mark)
        }
        let middle = CGRect(
            x: frames[.left]!.maxX, y: 0, width: frames[.right]!.minX - frames[.left]!.maxX,
            height: frames[.bottom]!.minY)
        guard middle.contains(point) else { return nil }
        let size = { (edge: Edge) in max(self[edge].size, Self.least[edge]!) }
        if left.panels.isEmpty, point.x < middle.minX + middle.width / 5 {
            return (.left, 0, CGRect(x: 0, y: 0, width: min(size(.left), middle.width / 2), height: window.height))
        }
        if right.panels.isEmpty, point.x > middle.maxX - middle.width / 5 {
            let width = min(size(.right), middle.width / 2)
            return (.right, 0, CGRect(x: window.width - width, y: 0, width: width, height: window.height))
        }
        if bottom.panels.isEmpty, point.y > middle.maxY - middle.height / 3 {
            let height = min(size(.bottom), middle.height / 2)
            return (.bottom, 0, CGRect(x: middle.minX, y: window.height - height, width: middle.width, height: height))
        }
        return nil
    }
}

/// The layouts to choose from: a few to start with, then the ones that have
/// been saved. They're for this Mac, not the project.
@MainActor @Observable final class Layouts {
    struct Named: Codable, Equatable {
        var name: String
        var layout: Layout
    }

    static let shared = Layouts(.standard)
    static let given = [
        Named(name: "Standard", layout: Layout()),
        Named(
            name: "Marking Up",
            layout: {
                var layout = Layout()
                layout.show(.markers)
                return layout
            }()),
        Named(
            name: "Lists Below",
            layout: {
                var layout = Layout()
                layout.move(.markers, to: .bottom)
                layout.move(.notes, to: .bottom)
                return layout
            }()),
        Named(
            name: "Timeline Only",
            layout: {
                var layout = Layout()
                layout.hide(.tracks)
                return layout
            }()),
    ]

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var saved: [Named] { didSet { keep(saved, "layouts") } }
    var all: [Named] { Self.given + saved }

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        saved = defaults.data(forKey: "layouts").flatMap { try? JSONDecoder().decode([Named].self, from: $0) } ?? []
    }

    /// The one that was there last, for a window that's opening.
    var last: Layout {
        get { defaults.data(forKey: "layout").flatMap { try? JSONDecoder().decode(Layout.self, from: $0) } ?? Layout() }
        set { keep(newValue, "layout") }
    }

    private func keep(_ value: some Encodable, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    /// The ones that come with Markery can't be saved over.
    func canSave(as name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespaces)
        return !name.isEmpty
            && !Self.given.contains { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    func has(_ name: String) -> Bool { place(of: name) != nil }

    private func place(of name: String) -> Int? {
        saved.firstIndex {
            $0.name.localizedCaseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame
        }
    }

    /// In place of one of that name, if there is one.
    func save(_ layout: Layout, as name: String) {
        guard canSave(as: name) else { return }
        let named = Named(name: name.trimmingCharacters(in: .whitespaces), layout: layout)
        if let place = place(of: name) { saved[place] = named } else { saved.append(named) }
    }

    func remove(_ name: String) { saved.removeAll { $0.name == name } }
}
