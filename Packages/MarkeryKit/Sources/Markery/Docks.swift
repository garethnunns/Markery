import SwiftUI

/// The timeline, with the panels round it where they've been put.
struct Docks<Timeline: View>: View {
    let document: Document
    @ViewBuilder let timeline: Timeline
    /// The panel being dragged by its title, and where to.
    @State private var dragged: (panel: Panel, at: CGPoint)?

    var body: some View {
        GeometryReader { space in
            let window = space.size
            let sizes = document.layout.sizes(in: window)
            HStack(spacing: 0) {
                if let width = sizes[.left], width > 0 {
                    dock(.left).frame(width: width)
                    Edge(document: document, edge: .left, size: width)
                }
                VStack(spacing: 0) {
                    timeline.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let height = sizes[.bottom], height > 0 {
                        Edge(document: document, edge: .bottom, size: height)
                        dock(.bottom).frame(height: height)
                    }
                }
                if let width = sizes[.right], width > 0 {
                    Edge(document: document, edge: .right, size: width)
                    dock(.right).frame(width: width)
                }
            }
            .overlay(alignment: .topLeading) {
                if let dragged, let place = document.layout.place(at: dragged.at, in: window) {
                    Rectangle().fill(.tint.opacity(place.frame.width <= 4 || place.frame.height <= 4 ? 1 : 0.25))
                        .frame(width: place.frame.width, height: place.frame.height)
                        .offset(x: place.frame.minX, y: place.frame.minY).allowsHitTesting(false)
                }
            }
            .coordinateSpace(.named("docks"))
            .environment(
                \.dragPanel,
                DragPanel { panel, at, isOver in
                    guard isOver else {
                        dragged = (panel, at)
                        return
                    }
                    dragged = nil
                    if let place = document.layout.place(at: at, in: window) {
                        document.layout.move(panel, to: place.edge, at: place.place)
                    } else if !CGRect(origin: .zero, size: window).insetBy(dx: -20, dy: -60).contains(at) {
                        // well outside: its own window, with its heading there
                        document.layout.move(panel, toWindow: Self.frame(under: NSEvent.mouseLocation))
                    }
                })
        }
    }

    private static func frame(under mouse: CGPoint) -> CGRect {
        let size = Layout.windowSize
        return CGRect(
            x: mouse.x - size.width / 2, y: mouse.y + 14 - size.height, width: size.width, height: size.height)
    }

    private func dock(_ edge: Layout.Edge) -> some View { DockView(document: document, edge: edge) }
}

/// The panels along one edge.
private struct DockView: View {
    let document: Document
    let edge: Layout.Edge
    @State private var old: Layout.Dock?

    var body: some View {
        let dock = document.layout[edge]
        let isAcross = edge == .bottom
        let stack = isAcross ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        GeometryReader { space in
            let along = isAcross ? space.size.width : space.size.height
            stack {
                ForEach(Array(zip(dock.panels, dock.parts).enumerated()), id: \.element.0) { place, part in
                    let length = max(0, (part.1.upperBound - part.1.lowerBound) * along - (place > 0 ? 1 : 0))
                    if place > 0 {
                        Divider().overlay {
                            Grip(isAcross: isAcross) { by, isOver in
                                let from = old ?? dock
                                old = isOver ? nil : from
                                document.layout.resize(edge, after: place - 1, from: from, by: by / max(1, along))
                            }
                        }
                        .zIndex(1)
                    }
                    PanelView(document: document, panel: part.0)
                        .frame(width: isAcross ? length : nil, height: isAcross ? nil : length)
                }
            }
        }
    }
}

/// The line between an edge's panels and the timeline, to drag.
private struct Edge: View {
    let document: Document
    let edge: Layout.Edge
    let size: Double
    @State private var from: Double?

    var body: some View {
        Divider().overlay {
            Grip(isAcross: edge != .bottom) { by, isOver in
                let start = from ?? size
                from = isOver ? nil : start
                let new = start + (edge == .left ? by : -by)
                document.layout[edge].size = min(max(new, Layout.least[edge]!), 1200)
            }
        }
        .zIndex(1)
    }
}

/// Wider than the line it's on, so it can be got hold of.
private struct Grip: View {
    let isAcross: Bool
    let moved: (_ by: Double, _ isOver: Bool) -> Void

    var body: some View {
        Color.clear.contentShape(Rectangle())
            .frame(width: isAcross ? 9 : nil, height: isAcross ? nil : 9)
            .pointerStyle(isAcross ? .columnResize : .rowResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("docks"))
                    .onChanged { moved(isAcross ? $0.translation.width : $0.translation.height, false) }
                    .onEnded { moved(isAcross ? $0.translation.width : $0.translation.height, true) }
            )
            .accessibilityHidden(true)
    }
}

/// One panel, with a title to drag it by.
private struct PanelView: View {
    let document: Document
    let panel: Panel
    @Environment(\.dragPanel) private var drag
    @State private var isOver = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(panel.name).font(.callout.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Group {
                    PanelMenu(document: document, panel: panel)
                    Button("Close \(panel.name)", systemImage: "xmark") { document.layout.hide(panel) }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small).fixedSize()
            }
            .padding(.horizontal, 10).frame(height: 28).contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("docks"))
                    .onChanged { drag.moved(panel, $0.location, false) }
                    .onEnded { drag.moved(panel, $0.location, true) })
            Divider()
            PanelContent(document: document, panel: panel)
        }
        .background(.background.secondary)
        .accessibilityElement(children: .contain).accessibilityLabel(panel.name)
    }

}

/// Where else a panel can go.
struct PanelMenu: View {
    let document: Document
    let panel: Panel

    var body: some View {
        Menu("Move \(panel.name)", systemImage: "ellipsis") {
            move("Left", .left)
            move("Right", .right)
            move("Bottom", .bottom)
            Button("Move to Its Own Window") {
                let screen = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame ?? .zero
                let size = Layout.windowSize
                document.layout.move(
                    panel,
                    toWindow: CGRect(
                        x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width,
                        height: size.height))
            }
            .disabled(document.layout.windows.contains { $0.panel == panel })
        }
        .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly).buttonStyle(.borderless)
        .controlSize(.small).fixedSize()
    }

    private func move(_ name: String, _ to: Layout.Edge) -> some View {
        Button("Move to the \(name)") { document.layout.move(panel, to: to) }
            .disabled(document.layout.edge(of: panel) == to)
    }
}

/// What's in a panel, wherever it is.
struct PanelContent: View {
    let document: Document
    let panel: Panel

    var body: some View { content.frame(maxWidth: .infinity, maxHeight: .infinity) }

    @ViewBuilder private var content: some View {
        switch panel {
        case .tracks: TrackList(document: document)
        case .markers: if document.track != nil { MarkerList(document: document) } else { none }
        case .history: HistoryPanel(document: document)
        case .video: if document.track != nil { VideoPanel(document: document) } else { none }
        case .versions:
            if document.track != nil {
                VersionsPanel(document: document) { document.asksForVersion += 1 }
            } else {
                none
            }
        case .notes: if document.track != nil { NotesPanel(document: document) } else { none }
        case .lyrics: if document.track != nil { LyricsPanel(document: document) } else { none }
        case .show: if document.track != nil { ShowPanel(document: document) } else { none }
        case .waterfall: if document.track != nil { WaterfallPanel(document: document) } else { none }
        case .desk: if document.track != nil { DeskPanel(document: document) } else { none }
        case .stem: if document.track != nil { StemPanel(document: document) } else { none }
        }
    }

    private var none: some View { Text("No track chosen").foregroundStyle(.secondary) }
}

/// Told as a panel's title is dragged, and when it's let go.
struct DragPanel {
    var moved: (_ panel: Panel, _ at: CGPoint, _ isOver: Bool) -> Void = { _, _, _ in }
}

extension EnvironmentValues {
    @Entry var dragPanel = DragPanel()
}

/// Asks what to call a layout.
struct SaveLayoutSheet: View {
    let document: Document
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        let layouts = Layouts.shared
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Layout").font(.title2.bold())
            TextField("Name", text: $name).onSubmit(save)
            Text(
                layouts.has(name)
                    ? "This replaces the one you have of that name."
                    : "Which panels are open, where they are and their sizes, on all your screens."
            )
            .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!layouts.canSave(as: name))
            }
        }
        .padding(20).frame(width: 360)
    }

    private func save() {
        guard Layouts.shared.canSave(as: name) else { return }
        Layouts.shared.save(document.layout, as: name)
        dismiss()
    }
}
