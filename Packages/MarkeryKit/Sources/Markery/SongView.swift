import MarkeryEngine
import MarkeryModel
import SwiftUI

/// The chosen song's stems, with a playhead across them.
struct SongView: View {
    let document: Document
    let song: Item
    static let headerWidth = 250.0

    var body: some View {
        VStack(spacing: 0) {
            Ruler(length: document.length)
                .frame(height: 24)
                .contentShape(Rectangle())
                .modifier(Seeks(document: document))
                .padding(.leading, Self.headerWidth)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(document.stems) { stem in
                        StemRow(document: document, stem: stem)
                        Divider()
                    }
                }
            }
        }
        .overlay { Playhead(document: document).padding(.leading, Self.headerWidth) }
        .overlay {
            if document.stems.isEmpty {
                ContentUnavailableView(
                    "No Stems", systemImage: "waveform", description: Text("Drop audio here to add it to this song."))
            }
        }
    }
}

/// Moves the playhead to where it's clicked or dragged.
private struct Seeks: ViewModifier {
    let document: Document
    @State private var width = 1.0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Double.self) {
                $0.size.width
            } action: {
                width = max(1, $0)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { document.transport.scrub = place($0.location.x) }
                    .onEnded {
                        document.transport.scrub = nil
                        document.transport.seek(to: place($0.location.x))
                    })
    }

    private func place(_ x: Double) -> Double { min(max(0, x / width), 1) * document.length }
}

private struct Playhead: View {
    let document: Document

    var body: some View {
        let transport = document.transport
        TimelineView(.animation(paused: !transport.isPlaying)) { _ in
            GeometryReader { space in
                let length = document.length
                Rectangle().fill(Color(hex: Colours.playhead)).frame(width: 1.5)
                    .offset(x: length > 0 ? transport.position / length * space.size.width : 0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct Ruler: View {
    let length: Double

    var body: some View {
        Canvas { context, size in
            guard length > 0 else { return }
            let perPoint = length / size.width
            let steps = [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
            let step = steps.first { $0 / perPoint > 64 } ?? 7200
            for time in stride(from: 0, to: length, by: step) {
                let x = time / perPoint
                context.fill(Path(CGRect(x: x, y: 14, width: 1, height: 10)), with: .style(.tertiary))
                let text = context.resolve(
                    Text(clock(time)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary))
                if x + 5 + text.measure(in: size).width < size.width {
                    context.draw(text, at: CGPoint(x: x + 5, y: 11), anchor: .leading)
                }
            }
        }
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
        if let url = stem.url {
            Waveform(
                peaks: document.peaks[url], colour: colour.opacity(stem.isMuted ? 0.3 : 0.9), length: document.length
            )
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .modifier(Seeks(document: document))
            .task(id: url) { await document.readPeaks(url) }
            .accessibilityHidden(true)
        } else {
            Label(missing, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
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
