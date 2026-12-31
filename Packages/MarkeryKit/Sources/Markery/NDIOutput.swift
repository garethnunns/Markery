import AppKit
import MarkeryEngine
import SwiftUI

/// The show view and the waterfall, for screens elsewhere on the network. What's
/// sent is of the project in front, and drawn for it, so neither has to be open
/// here.
@MainActor @Observable final class NDIOutput {
    static let shared = NDIOutput(.standard)

    enum Source: String, Codable, CaseIterable {
        case show, waterfall

        var panel: Panel { self == .show ? .show : .waterfall }
        /// What it's called in other programs, after this Mac's name.
        var name: String { "Markery \(panel.name)" }
    }

    struct Settings: Codable, Equatable {
        var sources: Set<Source> = []
        var isLight = false
    }

    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: "ndi") }
            use()
        }
    }
    /// It's been turned on, and NDI isn't on this Mac.
    private(set) var isMissing = false
    /// How many are showing each.
    private(set) var watchers: [Source: Int] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var front: () -> Document? = { nil }
    @ObservationIgnored private var senders: [Source: NDISender] = [:]
    @ObservationIgnored private var views: [Source: LiveView] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var hasStarted = false

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        settings =
            defaults.data(forKey: "ndi").flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    func start(_ front: @escaping () -> Document?) {
        self.front = front
        hasStarted = true
        use()
    }

    /// Looks for NDI again, once it's been installed.
    func use() {
        guard hasStarted else { return }
        // it isn't loaded until it's wanted
        isMissing = !settings.sources.isEmpty && !NDISender.isInstalled()
        for source in Source.allCases {
            if !settings.sources.contains(source) || isMissing {
                senders[source] = nil
                watchers[source] = nil
                views[source] = nil
            } else if senders[source] == nil {
                senders[source] = NDISender(name: source.name)
            }
        }
        if senders.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: 1 / Double(NDISender.rate), repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            // while a menu's open or something's being dragged, too
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private func tick() {
        ticks += 1
        let document = front()
        // so that one that's been closed is let go of
        if document == nil { views = [:] }
        let isMoving = document.map { $0.transport.isPlaying || $0.transport.scrub != nil } ?? false
        for (source, sender) in senders {
            let count = sender.watchers
            if watchers[source] != count { watchers[source] = count }
            // often enough for something new to show, and no more than it's worth
            let every = count == 0 ? NDISender.rate : isMoving ? 1 : 6
            guard ticks % every == 0 else { continue }
            sender.send { draw(source, of: document, in: $0) }
        }
    }

    /// Drawn at half the size and twice the scale, as on a Mac's own screen.
    func draw(_ source: Source, of document: Document?, in context: CGContext) {
        let size = CGSize(width: Double(NDISender.width) / 2, height: Double(NDISender.height) / 2)
        context.translateBy(x: 0, y: size.height * 2)
        context.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSAppearance(named: settings.isLight ? .aqua : .darkAqua)?.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            CGRect(origin: .zero, size: size).fill()
            guard let document, document.song != nil else { return }
            let view = view(source, of: document)
            view.frame = CGRect(origin: .zero, size: size)
            view.draw(at: document.transport.position)
        }
    }

    /// With the lanes and zoom that were last chosen in the panel.
    private func view(_ source: Source, of document: Document) -> LiveView {
        let known = views[source].flatMap { $0.document === document ? $0 : nil }
        switch source {
        case .show:
            let face = known as? ShowFace ?? ShowFace(document)
            face.lanes = LiveLanes("showViewLanes", hasHits: false)
            views[source] = face
            return face
        case .waterfall:
            let waterfall = known as? WaterfallView ?? WaterfallView(document)
            waterfall.lanes = LiveLanes("waterfallLanes", hasHits: true)
            waterfall.useSavedZoom()
            views[source] = waterfall
            return waterfall
        }
    }
}

struct NDISettings: View {
    @Bindable var output = NDIOutput.shared

    var body: some View {
        Form {
            Section {
                ForEach(NDIOutput.Source.allCases, id: \.self) { source in
                    Toggle(
                        isOn: Binding(
                            get: { output.settings.sources.contains(source) },
                            set: { isOn in
                                if isOn {
                                    output.settings.sources.insert(source)
                                } else {
                                    output.settings.sources.remove(source)
                                }
                            })
                    ) {
                        Text(source.panel.name)
                        if let count = output.watchers[source] {
                            Text(
                                count == 0 ? "Nothing's showing it" : count == 1 ? "On 1 screen" : "On \(count) screens"
                            )
                        }
                    }
                }
                Picker("Background", selection: $output.settings.isLight) {
                    Text("Dark").tag(false)
                    Text("Light").tag(true)
                }
                if output.isMissing {
                    LabeledContent {
                        Button("Look Again") { output.use() }
                    } label: {
                        Label("NDI isn't installed on this Mac", systemImage: "exclamationmark.triangle")
                        Text("Any of [NDI's own tools](https://ndi.video/tools) installs it.")
                    }
                }
            } header: {
                Text("Send Over NDI®")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Any screen on the network that takes NDI can show them, with the lanes chosen in each panel.")
                    Text("NDI® is a registered trademark of Vizrt NDI AB. [ndi.video](https://ndi.video)")
                }
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped).frame(width: 540).fixedSize(horizontal: false, vertical: true)
    }
}
