import MarkeryEngine
import MarkeryModel
import SwiftUI

/// The chosen song: its ruler, the lanes and the stems, with a playhead across
/// them all.
struct SongView: View {
    let document: Document
    let song: Item
    static let headerWidth = 250.0

    var body: some View {
        VStack(spacing: 0) {
            Ruler(document: document)
                .frame(height: 24)
                .onGeometryChange(for: Double.self) {
                    $0.size.width
                } action: {
                    document.view.resize($0)
                }
                .padding(.leading, Self.headerWidth)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    lanes
                    Divider()
                    if document.stems.isEmpty {
                        ContentUnavailableView(
                            "No Stems", systemImage: "waveform",
                            description: Text("Drop audio here to add it to this song.")
                        )
                        .frame(minHeight: 260)
                    }
                    ForEach(document.stems) { stem in
                        StemRow(document: document, stem: stem)
                        Divider()
                    }
                }
            }
            ScrollBar(view: document.view).padding(.leading, Self.headerWidth)
        }
        .overlay { Playhead(document: document).padding(.leading, Self.headerWidth) }
    }

    private var lanes: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(Array(document.lanes.enumerated()), id: \.element.id) { place, lane in
                    LaneHeader(document: document, lane: lane, place: place).frame(height: LanesView.rowHeight)
                }
                Menu {
                    Button("New Lane") { document.addLane() }
                    Divider()
                    ForEach(StemType.all, id: \.id) { type in
                        Button(type.name, systemImage: type.icon) { document.addLane(following: type) }
                    }
                } label: {
                    Label("Add Lane", systemImage: "plus")
                } primaryAction: {
                    document.addLane()
                }
                .menuStyle(.button).buttonStyle(.borderless).controlSize(.small).fixedSize()
                .padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 26).disabled(!document.canEdit)
            }
            .frame(width: Self.headerWidth)
            if document.lanes.isEmpty {
                Text("Press M to add a marker at the playhead.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).frame(height: 26)
            } else {
                Lanes(document: document).frame(height: Double(document.lanes.count) * LanesView.rowHeight)
            }
        }
    }
}

private struct Playhead: View {
    let document: Document

    var body: some View {
        let transport = document.transport
        let view = document.view
        TimelineView(.animation(paused: !transport.isPlaying)) { _ in
            Canvas { context, size in
                let x = view.x(transport.position)
                guard x >= 0, x <= size.width else { return }
                context.fill(
                    Path(CGRect(x: min(x, size.width - 1.5), y: 0, width: 1.5, height: size.height)),
                    with: .color(Color(hex: Colours.playhead)))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Which part of the song is on screen, once it's zoomed in.
private struct ScrollBar: View {
    let view: Viewport
    @State private var held: Double?

    var body: some View {
        GeometryReader { space in
            let whole = max(view.length, 0.001)
            let width = max(24, view.span / whole * space.size.width)
            let travel = max(1, space.size.width - width)
            let room = max(0.001, whole - view.span)
            if view.isZoomed {
                Capsule().fill(held == nil ? .tertiary : .secondary)
                    .frame(width: width, height: 7).padding(.vertical, 2).contentShape(Rectangle())
                    .offset(x: view.start / room * travel)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("bar"))
                            .onChanged {
                                let from = held ?? view.start
                                held = from
                                view.scroll(to: from + $0.translation.width / travel * room)
                            }
                            .onEnded { _ in held = nil })
            }
        }
        .coordinateSpace(.named("bar"))
        .frame(height: 11)
        .accessibilityHidden(true)
    }
}

private struct StemRow: View {
    let document: Document
    let stem: Document.Stem
    @State private var isRenaming = false
    /// Where the fader is, while it's being moved.
    @State private var moving: Double?

    private var colour: Color { Color(hex: stem.colour) }

    var body: some View {
        HStack(spacing: 0) {
            header.padding(.horizontal, 10).frame(width: SongView.headerWidth)
            waveform.frame(maxWidth: .infinity)
        }
        .frame(height: 64)
        .contextMenu { menu }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: stem.icon).foregroundStyle(colour).frame(width: 18)
                Name(text: stem.name, isEditing: $isRenaming) { document.rename(stem.track, to: $0) }
                Spacer(minLength: 4)
                toggle("M", "Mute", Colours.mute, isOn: stem.isMuted) {
                    document.set(.muted, stem.isMuted ? nil : true, of: stem, stem.isMuted ? "Unmute" : "Mute")
                }
                toggle("S", "Solo", Colours.solo, isOn: stem.isSolo) {
                    document.set(.solo, stem.isSolo ? nil : true, of: stem, stem.isSolo ? "Unsolo" : "Solo")
                }
            }
            HStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { moving ?? Fader.travel(for: stem.gain) },
                        set: {
                            moving = $0
                            document.transport.setGain(Fader.gain(at: $0), of: stem)
                        }), in: 0...1
                ) { isMoving in
                    guard !isMoving, let place = moving else { return }
                    document.set(.gain, Fader.gain(at: place), of: stem, "Change level of")
                    moving = nil
                }
                .controlSize(.mini)
                .accessibilityLabel("Level of \(stem.name)")
                Text(Fader.text(moving.map(Fader.gain) ?? stem.gain))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                    .onTapGesture(count: 2) { document.set(.gain, nil, of: stem, "Reset level of") }
                    .help("Double-click for 0 dB")
                if outputs > 2 || stem.output > 0 { outputMenu }
            }
        }
        .disabled(!document.canEdit)
    }

    private func toggle(
        _ letter: String, _ name: String, _ colour: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(letter).font(.caption.bold()).frame(width: 20, height: 18)
                .foregroundStyle(isOn ? AnyShapeStyle(Color(hex: Colours.onLit)) : AnyShapeStyle(.secondary))
                .background(
                    isOn ? AnyShapeStyle(Color(hex: colour)) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel("\(name) \(stem.name)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var outputs: Int { document.transport.device?.outputs ?? 0 }

    private var outputMenu: some View {
        let isThere = stem.output < outputs
        return Menu("\(stem.output + 1)-\(stem.output + 2)") {
            ForEach(Array(stride(from: 0, to: outputs, by: 2)), id: \.self) { first in
                Button("Outputs \(first + 1)-\(first + 2)") {
                    document.set(.output, first == 0 ? nil : String(first + 1), of: stem, "Change output of")
                }
            }
        }
        .controlSize(.mini).fixedSize()
        .foregroundStyle(isThere ? .primary : Color(hex: Colours.warning))
        .help(isThere ? "The outputs this plays on" : "This device doesn't have these outputs")
    }

    @ViewBuilder private var waveform: some View {
        ZStack {
            if let media = stem.media {
                Waveform(document: document, media: media.id, colour: document.isColoured ? nil : stem.colour)
                    .opacity(stem.isMuted || stem.url == nil ? 0.3 : 1)
                    .padding(.vertical, 4)
                    .task(id: "\(media.id) \(stem.url?.path ?? "")") { await document.readPeaks(of: stem) }
                    .accessibilityHidden(true)
            }
            if stem.url == nil {
                Label(missing, systemImage: "exclamationmark.triangle")
                    .padding(.horizontal, 8).padding(.vertical, 4).background(.regularMaterial, in: .capsule)
            }
        }
    }

    private var missing: String {
        let name = stem.media?[.name] ?? "Its file"
        return if case .changed = stem.state { "\(name) has changed since it was added" } else { "\(name) is missing" }
    }

    @ViewBuilder private var menu: some View {
        Button("Rename") { isRenaming = true }.disabled(!document.canEdit)
        Menu("Type") {
            Button("None") { document.setType(nil, of: stem) }
            Divider()
            ForEach(StemType.all, id: \.id) { type in
                Button(type.name, systemImage: type.icon) { document.setType(type, of: stem) }
            }
        }
        .disabled(!document.canEdit)
        if let url = stem.url, stem.media?[.sha256] == nil {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button("Remove Stem", role: .destructive) { document.remove(stem.track) }.disabled(!document.canEdit)
    }
}
