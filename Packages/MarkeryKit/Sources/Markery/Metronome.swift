import SwiftUI

/// The clicks from the beat grid: when they're heard, and where.
struct MetronomeSection: View {
    let transport: Transport
    @Bindable var routes = Routes.shared

    var body: some View {
        let click = routes.metronome
        Section {
            Toggle("Click along with the track", isOn: $routes.metronome.isOn)
            Picker("Count in", selection: $routes.metronome.bars) {
                Text("None").tag(0)
                Text("1 bar").tag(1)
                Text("2 bars").tag(2)
            }
            if click.isUsed {
                LabeledContent("Outputs") {
                    Toggle(
                        "With Main",
                        isOn: Binding(
                            get: { click.pair == nil },
                            set: { isWith in
                                (routes.metronome.device, routes.metronome.pair) = (nil, isWith ? nil : other)
                            })
                    )
                    .toggleStyle(.checkbox)
                    if let pair = click.pair {
                        PairMenu(transport: transport, device: click.device, pair: pair) {
                            (routes.metronome.device, routes.metronome.pair) = ($0, $1)
                        }
                    }
                }
                LabeledContent("Level") {
                    Slider(
                        value: Binding(
                            get: { Fader.travel(for: click.level) },
                            set: { routes.metronome.level = Fader.gain(at: $0) }), in: 0...1
                    )
                    .labelsHidden().accessibilityLabel("Metronome level")
                    Text("\(Fader.text(click.level)) dB").monospacedDigit().frame(width: 60, alignment: .trailing)
                }
            }
        } header: {
            Text("Metronome")
        } footer: {
            Text("It goes by the beat grid, and isn't changed by Main's level. Timecode starts after the count-in.")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Somewhere Main isn't, if there is anywhere.
    private var other: Int {
        guard let device = transport.device else { return 0 }
        let main = routes.pair(on: device.name)
        return device.pairs.first { $0 != main } ?? main
    }
}
