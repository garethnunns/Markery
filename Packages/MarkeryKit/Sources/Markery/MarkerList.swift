import AppKit
import MarkeryModel
import SwiftUI

/// A marker or a section, as a line in the list.
struct MarkerRow: Equatable, Identifiable {
    let id: String
    var isSection = false
    let colour: String
    var number = ""
    let name: String
    let time: Ticks
    /// In seconds.
    let length: Double
    /// Its bar and beat, once there's a grid.
    let bar: String?
    let timecode: String
    let lane: String

    /// One with no name is called what its lane is: a snare.
    var shownName: String { name.isEmpty ? lane : name }

    enum Column: String, CaseIterable {
        case colour, number, name, bar, time, timecode, length, lane

        var title: String {
            switch self {
            case .colour: ""
            case .number: "Cue"
            case .name: "Name"
            case .bar: "Bar"
            case .time: "Time"
            case .timecode: "Timecode"
            case .length: "Length"
            case .lane: "Lane"
            }
        }
        var width: Double {
            switch self {
            case .colour: 14
            case .number: 34
            case .name: 80
            case .time: 60
            case .timecode: 76
            case .bar: 50
            case .length: 42
            case .lane: 60
            }
        }
    }

    func text(_ column: Column) -> String {
        switch column {
        case .colour: ""
        case .number: number
        case .name: name
        case .bar: bar ?? ""
        case .time: Markery.text(time)
        case .timecode: timecode
        case .length: length > 0 ? clock(length, places: 1) : ""
        case .lane: lane
        }
    }

    /// Which of two comes first, going by a column. Those that are the same
    /// stay in order of time.
    static func areInOrder(_ a: MarkerRow, _ b: MarkerRow, by column: Column) -> ComparisonResult {
        switch column {
        case .bar, .time, .timecode:
            a.time < b.time ? .orderedAscending : a.time == b.time ? .orderedSame : .orderedDescending
        case .length:
            a.length < b.length ? .orderedAscending : a.length == b.length ? .orderedSame : .orderedDescending
        case .colour: a.colour.compare(b.colour)
        case .name: a.shownName.localizedStandardCompare(b.shownName)
        case .number, .lane: a.text(column).localizedStandardCompare(b.text(column))
        }
    }
}

extension Document {
    /// The markers and sections there are to list, in order of time.
    /// `only` is the lanes to keep to, by id, or empty for all of them.
    func markerRows(
        markers showsMarkers: Bool, sections showsSections: Bool, lanes only: Set<String> = [], matching search: String
    ) -> [MarkerRow] {
        let lanes = Dictionary(lanes.map { ($0.id, $0) }) { first, _ in first }
        let bar = { (time: Ticks) in self.tempo.text(at: time.seconds) }
        let (start, rate) = (startTimecode, frameRate)
        let code = { (time: Ticks) in
            Timecode(frame: start.frame + Timecode(at: time + Ticks(seconds: 1e-6), rate: rate).frame, rate: rate)
                .description
        }
        var rows: [MarkerRow] = []
        if showsSections {
            rows += sections.map {
                MarkerRow(
                    id: $0.id, isSection: true, colour: $0.colour, number: $0.number, name: $0.name, time: $0.time,
                    length: ($0.end - $0.time).seconds, bar: bar($0.time), timecode: code($0.time), lane: "Section")
            }
        }
        if showsMarkers {
            rows += markers.filter { only.isEmpty || only.contains($0.lane) }.map {
                MarkerRow(
                    id: $0.id, colour: $0.colour ?? lanes[$0.lane]?.colour ?? Colours.plain,
                    number: $0.item[.number] ?? "", name: $0.name, time: $0.time, length: $0.length, bar: bar($0.time),
                    timecode: code($0.time),
                    lane: lanes[$0.lane]?.name ?? "")
            }
        }
        let search = search.trimmingCharacters(in: .whitespaces)
        if !search.isEmpty {
            rows = rows.filter { row in
                [row.name, row.number, row.lane].contains { $0.localizedStandardContains(search) }
            }
        }
        return rows.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    /// What's chosen in the list is chosen in the timeline. A section is chosen
    /// on its own, so markers come first.
    func choose(_ rows: [MarkerRow]) {
        let markers = Set(rows.filter { !$0.isSection }.map(\.id))
        if markers.isEmpty, let section = rows.first {
            chosenSection = section.id
        } else {
            if markers.isEmpty { chosenSection = nil }
            chosenMarkers = markers
        }
    }

    /// Changes what was typed in the list. It's false if it isn't a time.
    @discardableResult func change(_ row: MarkerRow, _ column: MarkerRow.Column, to text: String) -> Bool {
        // The time is only written to the thousandth, so left alone it isn't set.
        guard text != row.text(column) else { return true }
        var time = row.time
        if column == .time {
            guard let typed = moment(text) else { return false }
            time = typed
        }
        if let section = sections.first(where: { $0.id == row.id }) {
            change(
                section, name: column == .name ? text : nil, number: column == .number ? text : nil,
                time: column == .time ? time : nil)
        } else if let marker = markers.first(where: { $0.id == row.id }) {
            change(
                marker, name: column == .name ? text : marker.name,
                number: column == .number ? text : marker.item[.number] ?? "", note: marker.item[.note] ?? "",
                time: time)
        }
        return true
    }

    /// Nil goes back to the lane's.
    func setColourOfChosen(_ colour: String?) {
        if let section = sections.first(where: { $0.id == chosenSection }) {
            if let colour { change(section, colour: colour) }
        } else if !chosenMarkers.isEmpty {
            let count = chosenMarkers.count
            edit(
                "Change colour of \(count == 1 ? "marker" : "\(count) markers")",
                chosenMarkers.sorted().map { Change($0).setting(.colour, colour) })
        }
    }
}

/// All of a track's markers and sections, to find, go to and change.
struct MarkerList: View {
    let document: Document
    @State private var search = ""
    /// Empty is all of them.
    @State private var only: Set<String> = []
    // These are for this Mac, not the project.
    @AppStorage("listsMarkers") private var showsMarkers = true
    @AppStorage("listsSections") private var showsSections = true

    var body: some View {
        let rows = document.markerRows(markers: showsMarkers, sections: showsSections, lanes: only, matching: search)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                lanesMenu
                Toggle("Markers", isOn: $showsMarkers)
                Toggle("Sections", isOn: $showsSections)
            }
            .toggleStyle(.button).controlSize(.small).padding(8)
            Divider()
            MarkerTable(
                document: document, rows: rows, chosen: document.chosenMarkers, section: document.chosenSection,
                hasGrid: !document.tempo.isEmpty
            )
            .overlay {
                if rows.isEmpty {
                    if document.markers.isEmpty, document.sections.isEmpty {
                        ContentUnavailableView(
                            "No Markers", systemImage: "list.bullet",
                            description: Text("Press M to add one at the playhead, or S for a section."))
                    } else {
                        ContentUnavailableView("Nothing Found", systemImage: "magnifyingglass")
                    }
                }
            }
        }
    }

    /// Those with something in, and any that are chosen, to turn off again.
    private var lanesMenu: some View {
        let used = Set(document.markers.map(\.lane)).union(only)
        return Menu {
            Toggle("All Lanes", isOn: Binding(get: { only.isEmpty }, set: { _ in only = [] }))
            Divider()
            ForEach(document.lanes.filter { used.contains($0.id) }) { lane in
                Toggle(
                    lane.name,
                    isOn: Binding(
                        get: { only.contains(lane.id) },
                        set: { isOn in
                            if isOn { only.insert(lane.id) } else { only.remove(lane.id) }
                            if isOn { showsMarkers = true }
                        }))
            }
        } label: {
            Label("Lanes", systemImage: "line.3.horizontal.decrease.circle\(only.isEmpty ? "" : ".fill")")
                .labelStyle(.iconOnly).foregroundStyle(only.isEmpty ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
        }
        .menuIndicator(.hidden).buttonStyle(.borderless).fixedSize()
        .help("Choose which lanes are listed")
    }
}

private struct MarkerTable: NSViewRepresentable {
    let document: Document
    let rows: [MarkerRow]
    let chosen: Set<String>
    let section: String?
    let hasGrid: Bool

    func makeCoordinator() -> MarkerTableKeeper { MarkerTableKeeper(document) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.show(rows, chosen: chosen.union([section].compactMap(\.self)), hasGrid: hasGrid)
    }
}

/// A table with the keys and menu that its rows need.
final class MarkerTableView: NSTableView {
    var remove: () -> Void = {}
    var makeMenu: (_ row: Int) -> NSMenu? = { _ in nil }

    @objc func delete(_ sender: Any?) { remove() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(delete(_:)) ? !selectedRowIndexes.isEmpty : super.validateUserInterfaceItem(item)
    }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .delete?, .deleteForward?, .backspace?: remove()
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return makeMenu(row)
    }
}

/// One with a line under it if the playhead is between it and the next.
final class MarkerRowView: NSTableRowView {
    var isHere = false { didSet { if isHere != oldValue { needsDisplay = true } } }

    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        guard isHere else { return }
        NSColor(cgColor: .hex(Colours.playhead))!.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.height - 1.5 : 0, width: bounds.width, height: 1.5).fill()
    }
}

/// Looks after the table. It's AppKit's, as clicking a row that's already
/// chosen has to go there again.
@MainActor
final class MarkerTableKeeper: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
    NSMenuDelegate,
    Flashing
{
    let scroll = NSScrollView()
    let table = MarkerTableView()
    private let document: Document
    /// As they were given, in order of time.
    private var given: [MarkerRow] = []
    private(set) var rows: [MarkerRow] = []
    /// While the selection is being put right, rather than somebody choosing.
    private var isShowing = false
    /// What's being typed in.
    private var editing: (row: MarkerRow, column: MarkerRow.Column)?
    private var isCancelled = false

    init(_ document: Document) {
        self.document = document
        super.init()
        document.flashing.add(self)
        for column in MarkerRow.Column.allCases {
            let made = NSTableColumn(identifier: .init(column.rawValue))
            made.title = column.title
            made.width = column.width
            made.minWidth = column == .colour ? 14 : column == .name ? 60 : 30
            made.isEditable = false
            made.resizingMask =
                column == .colour ? [] : column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            // they're there to turn on: what has no name is called what its lane is
            made.isHidden = column == .timecode || column == .lane
            made.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            table.addTableColumn(made)
        }
        table.autosaveName = "markerColumns"
        table.autosaveTableColumns = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.style = .fullWidth
        table.allowsTypeSelect = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        table.headerView?.menu = NSMenu()
        table.headerView?.menu?.delegate = self
        table.remove = { [weak self] in self?.remove() }
        table.makeMenu = { [weak self] in self?.menu(for: $0) }
        table.setAccessibilityLabel("Markers and sections")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(lookAround), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    }

    // MARK: Following

    /// The last one the playhead has reached, by its id.
    private(set) var here: String?
    /// Somebody has scrolled off to look at something, so it's left there for
    /// a little.
    private var awayUntil = 0.0

    @objc private func lookAround() { awayUntil = CACurrentMediaTime() + 5 }

    func follow(to seconds: Double) {
        var (low, high) = (0, given.count)
        while low < high {
            let middle = (low + high) / 2
            if given[middle].time.seconds <= seconds + 0.001 { low = middle + 1 } else { high = middle }
        }
        let now = low > 0 ? given[low - 1].id : nil
        guard now != here else { return }
        here = now
        showHere()
        guard editing == nil, table.window != nil, CACurrentMediaTime() > awayUntil else { return }
        // with nothing reached yet, the start
        guard let place = now == nil ? (rows.isEmpty ? nil : 0) : rows.firstIndex(where: { $0.id == now }) else {
            return
        }
        let row = table.rect(ofRow: place)
        let clip = scroll.contentView
        let seen = clip.documentVisibleRect
        // Left alone while it's well in sight, so that it isn't always moving.
        let top = seen.minY + clip.contentInsets.top
        if row.minY > top + row.height, row.maxY < seen.maxY - row.height * 2 { return }
        let wanted = row.midY - seen.height / 3 - clip.contentInsets.top
        let last = max(0, table.bounds.height - seen.height)
        let to = NSPoint(x: seen.minX, y: min(max(-clip.contentInsets.top, wanted), last))
        // Animations don't run with the screen off or locked, which would leave the list behind.
        let isSeen = table.window?.occlusionState.contains(.visible) == true
        if !isSeen || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clip.setBoundsOrigin(to)
        } else {
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.25
                clip.animator().setBoundsOrigin(to)
            }
        }
        scroll.reflectScrolledClipView(clip)
    }

    /// Marks where it is, among those in sight.
    private func showHere() {
        table.enumerateAvailableRowViews { view, place in
            (view as? MarkerRowView)?.isHere = rows.indices.contains(place) && rows[place].id == here
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = MarkerRowView()
        view.isHere = rows.indices.contains(row) && rows[row].id == here
        return view
    }

    // MARK: Showing

    func show(_ new: [MarkerRow], chosen: Set<String>, hasGrid: Bool) {
        // What's being typed would be lost. It's shown once that's finished.
        given = new
        guard editing == nil else { return }
        let bar = table.tableColumn(withIdentifier: .init(MarkerRow.Column.bar.rawValue))
        if bar?.isHidden != !hasGrid {
            bar?.isHidden = !hasGrid
            // the name gives up what it takes
            table.sizeToFit()
        }
        let sorted = sorted(new)
        isShowing = true
        defer { isShowing = false }
        if sorted != rows {
            rows = sorted
            table.reloadData()
            showHere()
        }
        let places = IndexSet(rows.indices.filter { chosen.contains(rows[$0].id) })
        guard places != table.selectedRowIndexes else { return }
        table.selectRowIndexes(places, byExtendingSelection: false)
        if places.count == 1, let place = places.first { table.scrollRowToVisible(place) }
    }

    private var flashes = Flashes()

    /// Only those in sight: it doesn't scroll to them.
    func flash(_ markers: [Marker]) {
        guard table.window != nil else { return }
        let passed = Set(markers.map(\.id))
        let shown = table.rows(in: table.visibleRect)
        for place in shown.lowerBound..<min(shown.upperBound, rows.count) where passed.contains(rows[place].id) {
            guard let view = table.rowView(atRow: place, makeIfNecessary: false), let layer = view.layer else {
                continue
            }
            flashes.add(view.bounds, rows[place].colour, strength: 0.35, to: layer)
        }
    }

    private func sorted(_ rows: [MarkerRow]) -> [MarkerRow] {
        guard let by = table.sortDescriptors.first, let column = by.key.flatMap(MarkerRow.Column.init) else {
            return rows
        }
        let wanted: ComparisonResult = by.ascending ? .orderedAscending : .orderedDescending
        return rows.enumerated().sorted { a, b in
            let order = MarkerRow.areInOrder(a.element, b.element, by: column)
            return order == .orderedSame ? a.offset < b.offset : order == wanted
        }.map(\.element)
    }

    private var chosen: Set<String> {
        document.chosenMarkers.union([document.chosenSection].compactMap(\.self))
    }

    private func showAgain() {
        show(given, chosen: chosen, hasGrid: !document.tempo.isEmpty)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) { showAgain() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let column = MarkerRow.Column(rawValue: id.rawValue) else { return nil }
        let row = rows[row]
        if column == .colour {
            let image = NSImageView()
            image.image = NSImage(
                systemSymbolName: row.isSection ? "rectangle.fill" : "circle.fill",
                accessibilityDescription: row.isSection ? "Section" : "Marker")
            image.contentTintColor = NSColor(cgColor: .hex(row.colour))
            return image
        }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.cell(id, column)
        cell.textField?.stringValue = column == .name ? row.shownName : row.text(column)
        if column == .name { cell.textField?.textColor = row.name.isEmpty ? .tertiaryLabelColor : .labelColor }
        cell.textField?.delegate = self
        return cell
    }

    private static func cell(_ id: NSUserInterfaceItemIdentifier, _ column: MarkerRow.Column) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.font =
            column == .name || column == .lane
            ? .systemFont(ofSize: 12) : .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        if column == .lane || column == .length { field.textColor = .secondaryLabelColor }
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// The columns, to show or hide. The name stays, and the bar is there when
    /// there's a grid.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items = [MarkerRow.Column.number, .time, .timecode, .length, .lane].compactMap { column in
            guard let there = table.tableColumn(withIdentifier: .init(column.rawValue)) else { return nil }
            return ActionItem(column.title, isOn: !there.isHidden) { there.isHidden.toggle() }
        }
    }

    // MARK: Choosing

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isShowing else { return }
        document.choose(table.selectedRowIndexes.map { rows[$0] })
        // With the arrow keys it goes there too.
        if NSApp.currentEvent?.type == .keyDown { goToChosen() }
    }

    private func goToChosen() {
        guard table.selectedRowIndexes.count == 1, let row = table.selectedRowIndexes.first else { return }
        document.transport.seek(to: rows[row].time.seconds)
    }

    @objc private func clicked() {
        guard rows.indices.contains(table.clickedRow) else { return }
        goToChosen()
    }

    // MARK: Changing

    @objc private func doubleClicked() {
        guard rows.indices.contains(table.clickedRow), table.clickedColumn >= 0 else { return }
        let id = table.tableColumns[table.clickedColumn].identifier.rawValue
        edit(table.clickedRow, MarkerRow.Column(rawValue: id) ?? .name)
    }

    /// The name, for a column that can't be typed in.
    func edit(_ place: Int, _ column: MarkerRow.Column) {
        guard document.canEdit, rows.indices.contains(place) else { return }
        let row = rows[place]
        let canType = [.name, .time, .number].contains(column)
        let column = canType ? column : .name
        let across = table.column(withIdentifier: .init(column.rawValue))
        table.scrollColumnToVisible(across)
        guard let cell = table.view(atColumn: across, row: place, makeIfNecessary: true) as? NSTableCellView,
            let field = cell.textField
        else { return }
        // without the name of its lane, which isn't its own
        field.stringValue = row.text(column)
        field.textColor = .labelColor
        field.isEditable = true
        editing = (row, column)
        isCancelled = false
        if table.window?.makeFirstResponder(field) != true { finish(field) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        isCancelled = true
        table.window?.makeFirstResponder(table)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        finish(field)
        // Return leaves the cursor there otherwise, and Space wouldn't play.
        if notification.userInfo?["NSTextMovement"] as? Int == NSTextMovement.return.rawValue {
            table.window?.makeFirstResponder(table)
        }
    }

    private func finish(_ field: NSTextField) {
        guard let (row, column) = editing else { return }
        editing = nil
        field.isEditable = false
        let typed = field.stringValue
        if !isCancelled, !document.change(row, column, to: typed) { NSSound.beep() }
        showAgain()
    }

    private func remove() {
        guard document.canEdit else { return }
        if document.chosenSection != nil {
            document.removeSection()
        } else if !document.chosenMarkers.isEmpty {
            document.removeMarkers()
        }
    }

    private func menu(for place: Int) -> NSMenu {
        let row = rows[place]
        let colours = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        colours.submenu = NSMenu()
        if !row.isSection {
            colours.submenu?.items = [
                ActionItem("The Lane's") { [document] in document.setColourOfChosen(nil) }, .separator(),
            ]
        }
        for (name, colour) in Colours.lanes {
            colours.submenu?.addItem(
                ActionItem(name, colour: colour) { [document] in document.setColourOfChosen(colour) })
        }
        let menu = NSMenu()
        menu.items = [ActionItem("Rename") { [weak self] in self?.edit(place, .name) }, colours]
        if row.isSection {
            menu.addItem(
                ActionItem("Loop") { [document] in
                    if let section = document.sections.first(where: { $0.id == row.id }) {
                        document.loop(section.range)
                    }
                })
        } else {
            let lanes = NSMenuItem(title: "Move to Lane", action: nil, keyEquivalent: "")
            lanes.submenu = NSMenu()
            for lane in document.markerLanes {
                lanes.submenu?.addItem(
                    ActionItem(lane.name) { [document] in document.moveMarkers(by: Ticks(0), to: lane.id) })
            }
            lanes.submenu?.addItem(.separator())
            lanes.submenu?.addItem(ActionItem("New Lane") { [document] in document.moveMarkersToNewLane() })
            menu.addItem(lanes)
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Delete") { [weak self] in self?.remove() })
        if !document.canEdit { menu.items.removeAll { $0.title != "Loop" } }
        return menu
    }
}
