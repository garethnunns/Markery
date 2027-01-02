import MarkeryEngine
import MarkeryModel
import SwiftUI

/// The chosen track: its ruler, the lanes and the stems, with a playhead across
/// them all.
struct TrackView: View {
    let document: Document
    let track: Item
    static let headerWidth = 250.0
    /// How tall the rows can be, and Main's with its lanes.
    @State private var room = 0.0
    @State private var mainHeight: Double?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // its place is kept while there's nothing in it
                HStack { SoloSign(document: document) }.padding(.horizontal, 10)
                    .frame(width: Self.headerWidth, alignment: .trailing)
                Ruler(document: document)
                    .onGeometryChange(for: Double.self) {
                        $0.size.width
                    } action: {
                        document.view.resize($0)
                    }
            }
            .frame(height: 24)
            HStack(spacing: 0) {
                TempoHeader(document: document).padding(.horizontal, 10).frame(width: Self.headerWidth)
                TempoStrip(document: document)
            }
            .frame(height: TempoView.height)
            HStack(spacing: 0) {
                HStack {
                    Text("Sections").foregroundStyle(.secondary)
                    Spacer()
                    Button("Find Sections", systemImage: "wand.and.sparkles") { document.findSections() }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help(
                            "Find the verses, choruses and so on",
                            as: #selector(ProjectWindow.findSections(_:))
                        )
                        .disabled(!document.canFind)
                    Button("Add Section", systemImage: "plus") { document.addSection(at: document.transport.position) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help(
                            "Start a section at the playhead", as: #selector(ProjectWindow.addSection(_:))
                        )
                        .disabled(!document.canEdit)
                }
                .padding(.horizontal, 10).frame(width: Self.headerWidth)
                Sections(document: document)
            }
            .frame(height: SectionsView.height)
            if !document.lyrics.isEmpty, document.sung == nil { lyrics() }
            Divider()
            VStack(spacing: 0) {
                mains
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(document.timecode) { stem in
                            StemRow(document: document, stem: stem)
                            Divider()
                        }
                        LaneRows(document: document, place: .top)
                        addLane
                        Divider()
                        if document.stems.isEmpty {
                            ContentUnavailableView(
                                "No Stems", systemImage: "waveform",
                                description: Text("Drop audio here to add it to this track.")
                            )
                            .frame(minHeight: 260)
                        }
                        ForEach(document.stemRows.filter { !$0.isMain }) { row in
                            switch row {
                            case .stem(let stem):
                                stemRow(stem)
                            case .drums(let stems):
                                DrumsRow(document: document, stems: stems)
                                LaneRows(document: document, place: .drums, indent: 26)
                                Divider()
                                if !document.foldsDrums {
                                    ForEach(stems) { stem in
                                        stemRow(stem, isInGroup: true)
                                    }
                                }
                            }
                        }
                    }
                    .background { ScrollFinder(arranger: document.arranger) }
                }
                .onGeometryChange(for: ClosedRange<Double>.self) {
                    let frame = $0.frame(in: .named(ArrangerLine.space))
                    return frame.minY...max(frame.minY, frame.maxY)
                } action: {
                    document.arranger.seen = $0
                }
            }
            .overlay(alignment: .top) { ArrangerLine(arranger: document.arranger) }
            .coordinateSpace(.named(ArrangerLine.space))
            .onGeometryChange(for: Double.self) {
                $0.size.height
            } action: {
                room = $0
            }
            .overlay { Grid(document: document).padding(.leading, Self.headerWidth) }
            Divider()
            if let finding = document.finding {
                FindingBar(document: document, finding: finding)
                Divider()
            }
            if let splitting = document.splitting {
                SplittingBar(document: document, splitting: splitting)
                Divider()
            }
            if let shrinking = document.shrinking {
                ShrinkingProgress(document: document, shrinking: shrinking).controlSize(.small)
                    .padding(.horizontal, 12).frame(height: FindingBar.height).background(.bar)
                Divider()
            }
            if let transcribing = document.transcribing {
                TranscribingBar(document: document, transcribing: transcribing)
                Divider()
            }
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    ZoomSlider(view: document.view)
                    HeightButton(document: document)
                }
                .padding(.horizontal, 10).frame(width: Self.headerWidth)
                ScrollBar(view: document.view)
            }
            .frame(height: 24)
        }
        .overlay {
            let bars = [
                document.finding == nil, document.splitting == nil, document.shrinking == nil,
                document.transcribing == nil,
            ].count { !$0 }
            Playhead(document: document).padding(.leading, Self.headerWidth)
                .padding(.bottom, 25 + Double(bars) * (FindingBar.height + 1))
        }
    }

    /// Main and its lanes stay at the top as the rest scrolls, in half the room
    /// at most.
    @ViewBuilder private var mains: some View {
        let mains = document.stemRows.filter(\.isMain).flatMap(\.stems)
        if !mains.isEmpty {
            ScrollView {
                VStack(spacing: 0) { ForEach(mains) { stemRow($0) } }
                    .onGeometryChange(for: Double.self) {
                        $0.size.height
                    } action: {
                        mainHeight = $0
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(mainHeight ?? document.stemHeight, max(StemRow.usual, room / 2)))
        }
    }

    private var addLane: some View {
        HStack(spacing: 0) {
            Menu {
                Button("New Lane") { document.addLane() }
                Button("New Cue Stack") { document.addStack() }
                Button("New Curve") { document.addCurveLane() }
                Divider()
                ForEach(document.stemTypes.filter { $0 != .timecode }, id: \.id) { type in
                    Button(type.name, stem: type.icon) { document.addLane(following: type) }
                }
                let hidden = document.lanes.filter { document.hiddenLanes.contains($0.id) }
                if !hidden.isEmpty {
                    Section("Empty Lanes") {
                        ForEach(hidden) { lane in Button(lane.name) { document.show(lane) } }
                        Divider()
                        Button("Show All") { document.showsEmptyLanes = true }
                    }
                }
            } label: {
                Label("Add Lane", systemImage: "plus")
            } primaryAction: {
                document.addLane()
            }
            .menuStyle(.button).buttonStyle(.borderless).controlSize(.small).fixedSize()
            .padding(.horizontal, 10).frame(width: Self.headerWidth, alignment: .leading)
            .disabled(!document.canEdit)
            Seeker(document: document)
                .overlay(alignment: .leading) {
                    if document.lanes.count == document.hiddenLanes.count {
                        let lane = document.lanes.first { $0.id == document.chosenLane }
                        Text("Press M to add a marker\(lane.map { " to \($0.name)" } ?? "") at the playhead.").font(
                            .callout
                        ).foregroundStyle(.secondary)
                            .padding(.leading, 10).allowsHitTesting(false)
                    }
                }
        }
        .frame(height: 26)
        .arranged(.add, in: document)
    }

    private func lyrics(indent: Double = 10) -> some View {
        HStack(spacing: 0) {
            Text("Lyrics").foregroundStyle(.secondary).padding(.leading, indent).padding(.trailing, 10)
                .frame(width: Self.headerWidth, alignment: .leading)
            LyricsStrip(document: document)
        }
        .frame(height: LyricsView.height)
    }

    /// A stem, and the lanes that go with it.
    @ViewBuilder private func stemRow(_ stem: Document.Stem, isInGroup: Bool = false) -> some View {
        StemRow(document: document, stem: stem, isInGroup: isInGroup)
        if !document.lyrics.isEmpty, document.sung?.id == stem.id { lyrics(indent: 26) }
        LaneRows(document: document, place: .stem(stem.id), indent: isInGroup ? 42 : 26)
        Divider()
    }
}

/// Says what's soloed, wherever the stems are scrolled to.
private struct SoloSign: View {
    let document: Document

    var body: some View {
        let soloed = document.stems.filter(\.isSolo)
        if !soloed.isEmpty {
            Button {
                document.unsolo()
            } label: {
                HStack(spacing: 4) {
                    Text("Solo: \(soloed.count == 1 ? soloed[0].name : "\(soloed.count) stems")")
                        .lineLimit(1).truncationMode(.tail)
                    Image(systemName: "xmark").font(.caption2.bold())
                }
                .font(.caption.bold()).padding(.horizontal, 7).frame(height: 18)
                .foregroundStyle(Color(hex: Colours.onLit))
                .background(Color(hex: Colours.solo), in: .rect(cornerRadius: 4))
            }
            .buttonStyle(.plain).disabled(!document.canEdit)
            .help(soloed.count == 1 ? "Turn the solo off" : soloed.map(\.name).formatted(.list(type: .and)))
            .accessibilityHint("Turns solo off")
        }
    }
}

/// Which part of the track is on screen.
private struct ScrollBar: View {
    let view: Viewport
    @State private var held: Double?

    var body: some View {
        GeometryReader { space in
            let whole = max(view.length, 0.001)
            let width = max(24, view.span / whole * space.size.width)
            let travel = max(1, space.size.width - width)
            let room = max(0.001, whole - view.span)
            // All the way across, and fainter, when that's all of the track.
            Capsule().fill(!view.isZoomed ? .quaternary : held == nil ? .tertiary : .secondary)
                .frame(width: view.isZoomed ? width : space.size.width, height: 7)
                .frame(maxHeight: .infinity).contentShape(Rectangle())
                .offset(x: view.isZoomed ? view.start / room * travel : 0)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("bar"))
                        .onChanged {
                            let from = held ?? view.start
                            held = from
                            view.lookAround()
                            view.scroll(to: from + $0.translation.width / travel * room)
                        }
                        .onEnded { _ in held = nil })
        }
        .coordinateSpace(.named("bar"))
        .accessibilityHidden(true)
    }
}

/// How far in it's zoomed: all of the track is at the left.
private struct ZoomSlider: View {
    let view: Viewport

    var body: some View {
        HStack(spacing: 6) {
            Button("Zoom to Fit", systemImage: "arrow.left.and.right.square") { view.fit() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!view.isZoomed)
                .help("Zoom to fit", as: #selector(ProjectWindow.zoomToFit(_:)))
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { view.zoom(0.5) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!view.isZoomed)
                .help("Zoom out", as: #selector(ProjectWindow.zoomOut(_:)))
            Slider(value: Binding(get: { view.depth }, set: { view.zoom(toDepth: $0) }), in: 0...1) { Text("Zoom") }
                .labelsHidden().controlSize(.mini)
            Button("Zoom In", systemImage: "plus.magnifyingglass") { view.zoom(2) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(view.depth >= 1)
                .help("Zoom in", as: #selector(ProjectWindow.zoomIn(_:)))
        }
    }
}

/// How tall the stems are, to see more of them or more of each.
private struct HeightButton: View {
    @Bindable var document: Document
    @State private var isOpen = false

    var body: some View {
        Button("Stem Height", systemImage: "arrow.up.and.down.square") { isOpen = true }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Make the stems taller or shorter")
            .popover(isPresented: $isOpen, arrowEdge: .top) {
                VStack(spacing: 2) {
                    Slider(value: Binding(get: { document.stemSize }, set: { set($0) }), in: 0...1) {
                        Text("Stem height")
                    }
                    .labelsHidden()
                    Rectangle().fill(.secondary).frame(width: 1, height: 5).accessibilityHidden(true)
                }
                .frame(width: 180).padding(12)
            }
    }

    /// It catches on the usual height, half way.
    private func set(_ size: Double) {
        let size = abs(size - 0.5) < 0.04 ? 0.5 : size
        guard size != document.stemSize else { return }
        if size == 0.5 { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        document.stemSize = size
    }
}

/// M or S.
private struct LetterButton: View {
    let letter: String
    let name: String
    let colour: String
    let isOn: Bool
    let action: () -> Void

    init(_ letter: String, _ name: String, _ colour: String, isOn: Bool, action: @escaping () -> Void) {
        (self.letter, self.name, self.colour, self.isOn, self.action) = (letter, name, colour, isOn, action)
    }

    var body: some View {
        Button(action: action) {
            Text(letter).font(.caption.bold()).frame(width: 20, height: 18)
                .foregroundStyle(isOn ? AnyShapeStyle(Color(hex: Colours.onLit)) : AnyShapeStyle(.secondary))
                .background(
                    isOn ? AnyShapeStyle(Color(hex: colour)) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// All the drums together. Folded, it has their waveforms, one over another.
private struct DrumsRow: View {
    let document: Document
    let stems: [Document.Stem]

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    document.foldsDrums.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(document.foldsDrums ? 0 : 90)).frame(width: 18)
                        Text("Drums").fontWeight(.medium)
                        Text("\(stems.count)").foregroundStyle(.secondary).monospacedDigit()
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(document.foldsDrums ? "Show each drum" : "Fold the drums away")
                LetterButton("M", "Mute all the drums", Colours.mute, isOn: stems.allSatisfy(\.isMuted)) {
                    document.toggle(.muted, of: stems, as: "drums", "Mute", "Unmute")
                }
                .disabled(!document.canEdit)
                LetterButton(
                    "S", "Solo all the drums. Option-click for only them.", Colours.solo,
                    isOn: stems.allSatisfy(\.isSolo)
                ) {
                    if NSEvent.modifierFlags.contains(.option) {
                        document.soloOnly(stems, as: "drums")
                    } else {
                        document.toggle(.solo, of: stems, as: "drums", "Solo", "Unsolo")
                    }
                }
                .disabled(!document.canEdit)
            }
            .padding(.horizontal, 10).frame(width: TrackView.headerWidth).frame(maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if document.foldsDrums {
                    Meter(document: document, stems: stems, colour: Colours.stem("drums") ?? Colours.plain)
                        .frame(height: 3).padding(.horizontal, 10).padding(.bottom, 1)
                }
            }
            .arranges(.drums, in: document, isButton: true)
            ZStack {
                if document.foldsDrums {
                    let drums = Colours.stem("drums") ?? Colours.plain
                    let length = stems.map(\.end).max() ?? 0
                    let title = document.areStemsShort ? 0 : RegionView.titleHeight
                    Region(document: document, name: title > 0 ? "Drums" : "", colour: drums, range: 0..<length)
                    ForEach(stems) { stem in
                        if stem.media != nil { StemWave(document: document, stem: stem).opacity(0.75) }
                    }
                    .padding(.top, title)
                    LaneLines(document: document, place: .drums).padding(.top, title)
                } else {
                    Seeker(document: document)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: document.foldsDrums ? document.stemHeight : 30)
        .arranged(.drums, in: document)
        .contextMenu {
            Button("Markers from Transients…") {
                document.findTransients(in: stems, name: "Drums", type: "drums")
            }
            .disabled(!document.canFind)
        }
    }
}

/// A stem's waveform, read if it hasn't been.
private struct StemWave: View {
    let document: Document
    let stem: Document.Stem

    var body: some View {
        Waveform(
            document: document, stem: stem,
            colour: document.isColoured ? nil : stem.colour
        )
        .opacity(stem.isMuted || stem.url == nil ? 0.3 : 1)
        .padding(.vertical, 4)
        .task(id: "\(stem.source) \(stem.url?.path ?? "")") { await document.readPeaks(of: stem) }
        .accessibilityHidden(true)
    }
}

private struct StemRow: View {
    let document: Document
    let stem: Document.Stem
    var isInGroup = false
    static let usual = 76.0
    @State private var isRenaming = false
    /// Where the fader is, while it's being moved.
    @State private var moving: Double?

    private var colour: Color { Color(hex: stem.colour) }
    private var isCollapsed: Bool { document.collapsedStems.contains(stem.id) }
    /// All on one line.
    private var isShort: Bool { isCollapsed || document.areStemsShort }
    private var isChosen: Bool { document.chosenStems.contains(stem.id) }

    var body: some View {
        HStack(spacing: 0) {
            header.padding(.leading, isInGroup ? 26 : 10).padding(.trailing, 10)
                .frame(width: TrackView.headerWidth).frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if isShort, !stem.isTimecode {
                        Meter(document: document, stems: [stem], colour: stem.colour).frame(height: 3)
                            .padding(.leading, isInGroup ? 26 : 10).padding(.trailing, 10).padding(.bottom, 1)
                    }
                }
                .background(isChosen ? AnyShapeStyle(.selection.opacity(0.35)) : AnyShapeStyle(.clear))
                .contentShape(Rectangle())
                .onTapGesture { document.choose(stem, NSEvent.modifierFlags) }
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .arranges(.stem(stem.id), in: document)
            waveform.frame(maxWidth: .infinity)
        }
        .frame(height: stem.isTimecode ? 32 : isCollapsed ? 30 : document.stemHeight)
        .arranged(.stem(stem.id), in: document)
        .contextMenu { menu }
    }

    @ViewBuilder private var header: some View {
        if stem.isTimecode { timecodeHeader } else { fullHeader }
    }

    /// All on one line, with no solo: it isn't part of the mix.
    private var timecodeHeader: some View {
        HStack(spacing: 6) {
            StemIcon.image(stem.icon).foregroundStyle(colour).frame(width: 18)
            Name(text: stem.name, isEditing: $isRenaming) { document.rename(stem.item, to: $0) }
            Spacer(minLength: 4)
            fader.frame(width: 70).help("\(Fader.text(moving.map(Fader.gain) ?? stem.gain)) dB")
            outputMenu
            mute
        }
        .disabled(!document.canEdit)
    }

    private var mute: some View {
        LetterButton("M", "Mute \(stem.name)", Colours.mute, isOn: stem.isMuted) {
            document.toggle(.muted, of: [stem], as: stem.name, "Mute", "Unmute")
        }
    }

    private var fader: some View { StemFader(document: document, stem: stem, moving: $moving) }

    private var fullHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    document.collapse(stem, all: NSEvent.modifierFlags.contains(.option))
                } label: {
                    Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90)).frame(width: 10, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Option-click for all the stems")
                .accessibilityLabel("\(isCollapsed ? "Expand" : "Collapse") \(stem.name)")
                StemIcon.image(stem.icon).foregroundStyle(colour).frame(width: 18)
                Name(text: stem.name, isEditing: $isRenaming) { document.rename(stem.item, to: $0) }
                Spacer(minLength: 4)
                mute
                LetterButton(
                    "S", "Solo \(stem.name). Option-click for only this.", Colours.solo, isOn: stem.isSolo
                ) {
                    if NSEvent.modifierFlags.contains(.option) {
                        document.soloOnly([stem], as: stem.name)
                    } else {
                        document.toggle(.solo, of: [stem], as: stem.name, "Solo", "Unsolo")
                    }
                }
            }
            if !isShort {
                HStack(spacing: 6) {
                    fader
                    Text(Fader.text(moving.map(Fader.gain) ?? stem.gain))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(
                            width: 36, alignment: .trailing
                        )
                        .onTapGesture(count: 2) { document.set(.gain, nil, of: stem, "Reset level of") }
                        .help("Double-click for 0 dB")
                    if outputs > 2 || stem.output != nil || Routes.shared.route(for: stem.type?.id) != nil {
                        outputMenu
                    }
                }
            }
        }
        .disabled(!document.canEdit)
    }

    private var outputs: Int { document.transport.device?.outputs ?? 0 }

    private var outputMenu: some View {
        let isThere = stem.output.map { $0 < outputs } ?? true
        return Menu(stem.output.map { "\($0 + 1)-\($0 + 2)" } ?? document.usualOutput(of: stem)) {
            Button(document.usualOutput(of: stem)) { document.set(.output, nil, of: stem, "Change output of") }
            Divider()
            ForEach(Array(stride(from: 0, to: outputs, by: 2)), id: \.self) { first in
                Button(Outputs.shared.title(first / 2, of: document.transport.device)) {
                    document.set(.output, String(first + 1), of: stem, "Change output of")
                }
            }
        }
        .controlSize(.mini).fixedSize()
        .foregroundStyle(isThere ? .primary : Color(hex: Colours.warning))
        .help(isThere ? "The outputs this plays on" : "This device doesn't have these outputs")
    }

    /// The file's name, along the top of its waveform.
    private var hasTitle: Bool { !stem.isTimecode && !isShort }

    @ViewBuilder private var waveform: some View {
        ZStack {
            if stem.media != nil {
                Region(
                    document: document, name: hasTitle ? stem.media?[.name] ?? "" : "", colour: stem.colour,
                    range: stem.start..<max(stem.start, stem.end)
                )
                .opacity(stem.isMuted || stem.url == nil ? 0.4 : 1)
                StemWave(document: document, stem: stem)
                    .padding(.top, hasTitle ? RegionView.titleHeight : 0)
            }
            LaneLines(document: document, place: .stem(stem.id))
                .padding(.top, hasTitle ? RegionView.titleHeight : 0)
            if document.finding?.isOf(stem) == true {
                Found(document: document).padding(.top, hasTitle ? RegionView.titleHeight : 0)
            }
            if stem.isTimecode, stem.url != nil { TimecodeOffsets(document: document, stem: stem) }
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
        Button("Show Details") {
            if !isChosen { document.choose(stem) }
            document.layout.show(.stem)
        }
        Menu("Stem") {
            Button("None") { document.setType(nil, of: [stem]) }
            Divider()
            ForEach(document.stemTypes, id: \.id) { type in
                Button(type.name, stem: type.icon) { document.setType(type, of: [stem]) }
            }
            Divider()
            TypeButtons(document: document, stems: [stem])
        }
        .disabled(!document.canEdit)
        if !stem.isTimecode {
            Button("Add Marker Lane") { document.addLane(with: stem) }.disabled(!document.canEdit)
            ForEach(
                document.lanes.filter {
                    document.place(of: $0) == .stem(stem.id) && document.hiddenLanes.contains($0.id)
                }
            ) {
                lane in Button("Show \(lane.name)") { document.show(lane) }
            }
            Button("Markers from Transients…") {
                document.findTransients(in: [stem], name: stem.name, type: stem.type?.id)
            }
            .disabled(!document.canFind || stem.url == nil)
            if !stem.isVideo {
                Button("Curve from Volume and Pitch…") { document.findCurve(in: stem) }
                    .disabled(!document.canFind || stem.url == nil)
            }
            Button("Split into Stems…") { document.splitAsked = stem }.disabled(!document.canSplit(stem))
            if document.instrumental(for: stem) != nil {
                Button("Vocals from Instrumental") { document.takeVocals(from: stem) }
                    .disabled(!document.canTakeVocals(from: stem))
            }
            if !stem.isVideo {
                Button("Transcribe Lyrics…") { document.askForLyrics(from: stem) }
                    .disabled(!document.canAskForLyrics || stem.url == nil)
            }
            Button("Normalise") { document.normalise([stem]) }.disabled(!document.canNormalise([stem]))
            if stem.isStereo {
                Button("Split Channels") { Task { await document.splitChannels(of: stem) } }
                    .disabled(!document.canSplitChannels(stem))
            }
            Button("Duplicate Stem") { document.duplicate(stem) }.disabled(!document.canEdit)
        }
        if let url = stem.url, stem.media?[.sha256] == nil {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Divider()
        Button("Remove Stem", role: .destructive) { document.remove(stem.item) }.disabled(!document.canEdit)
    }
}
