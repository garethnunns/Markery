// Plays made-up stems for as long as it's told, muted, while blocking the main
// thread on purpose, and says if anything dropped out.
//
//   playback-soak [--minutes 1] [--stems 16] [--device <part of its name>] [--also <another>] [--load <threads>]

import AVFAudio
import Foundation
import MarkeryEngine
import MarkeryModel

func option(_ name: String) -> String? {
    let arguments = CommandLine.arguments
    guard let at = arguments.firstIndex(of: "--\(name)"), at + 1 < arguments.count else { return nil }
    return arguments[at + 1]
}

let minutes = option("minutes").flatMap(Double.init) ?? 1
let stemCount = option("stems").flatMap(Int.init) ?? 16
let load = option("load").flatMap(Int.init) ?? 0
let wanted = option("device") ?? "Speakers"
let devices = AudioDevice.all()
guard let device = devices.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) else {
    print("No output called \(wanted). There are: \(devices.map(\.name).joined(separator: ", "))")
    exit(2)
}
let also = option("also").flatMap { name in devices.first { $0.name.localizedCaseInsensitiveContains(name) } }
if option("also") != nil, also == nil { print("The other device isn't there.") }
let joined = try also.map { try JoinedDevice([device, $0], clock: device) }
let outputs = joined?.device.outputs ?? device.outputs

// A minute of each stem, as 24-bit files, gone round and round.
let folder = FileManager.default.temporaryDirectory.appending(path: "playback-soak-\(getpid())")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let format = AVAudioFormat(standardFormatWithSampleRate: Double(device.sampleRate), channels: 2)!
let second = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(device.sampleRate))!
second.frameLength = second.frameCapacity
var stems: [URL] = []
for stem in 0..<stemCount {
    let url = folder.appending(path: "stem \(stem + 1).wav")
    let file = try AVAudioFile(
        forWriting: url,
        settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
        ])
    for i in 0..<device.sampleRate {
        let phase = Double(i) * Double(110 * (stem + 1)) / format.sampleRate
        let value = Float(sin(phase * 2 * .pi)) * 0.05
        second.floatChannelData![0][i] = value
        second.floatChannelData![1][i] = value
    }
    for _ in 0..<60 { try file.write(from: second) }
    stems.append(url)
}

let player = try Player(stems: stems, sampleRate: device.sampleRate, outputs: outputs)
let pairs = max(1, outputs / 2)
for stem in 0..<stemCount { player.setOutput(stem % pairs * 2, track: stem) }
player.setLTC(output: outputs - 1, start: Timecode("01:00:00:00", rate: .fps25)!)
player.setLoop(0..<player.length)
// the metronome too, at 120 bpm and with a bar before
let beat = Int64(device.sampleRate / 2)
player.setClicks((-4..<(player.length / beat)).map { .init(position: $0 * beat, isBar: $0 % 4 == 0) })
player.setMetronome(gain: 0.5, lead: 0.5, output: 0)
player.seek(to: 0, lead: 4 * beat)

// Art-Net, to this Mac only, and MTC, to measure how close each frame is to
// the sound it goes with.
let sender = TimecodeSender()
let arrivals = Arrivals()
var timecode = TimecodeSender.Settings()
timecode.sendsArtNet = true
timecode.sendsMTC = true
timecode.address = "127.0.0.1"
timecode.artNetPort = arrivals.port
sender.use(timecode)
sender.follow(player, start: Timecode(frame: 0, rate: .fps30))
try player.startOutput(on: joined?.device ?? device, muted: true)
Thread.sleep(forTimeInterval: 0.5)
player.play()
print(
    "\(stemCount) stems, LTC and the metronome on \(joined?.device.name ?? device.name), \(outputs) outputs at \(device.sampleRate) Hz, muted"
)

for _ in 0..<load {
    Thread.detachNewThread {
        var x = 1.0
        while true { x = (x * 1.000_001).truncatingRemainder(dividingBy: 1_000) }
    }
}

// The main thread is held the whole time, asleep or flat out, as a stuck
// window would hold it.
let began = Date()
var silent = 0
var faults = 0
@MainActor func note() {
    let s = player.status
    guard s.underruns + s.overloads + s.skips > faults else { return }
    faults = s.underruns + s.overloads + s.skips
    let at = String(format: "%.1f", Date().timeIntervalSince(began))
    print("  by \(at) s: ran dry \(s.underruns), overloads \(s.overloads), skips \(s.skips)")
}
note()
while Date().timeIntervalSince(began) < minutes * 60 {
    let until = Date().addingTimeInterval(1)
    while Date() < until { note() }
    Thread.sleep(forTimeInterval: 1)
    if player.takePeak() < 0.01 { silent += 1 }
}

let status = player.status
sender.follow(nil, start: Timecode(frame: 0, rate: .fps30))
player.close()
let good = status.underruns == 0 && status.overloads == 0 && status.skips == 0 && silent == 0 && status.failure == nil
print(
    """
    \(good ? "✓ nothing dropped out" : "✗ playback wasn't clean") in \(minutes) minutes
      ran dry \(status.underruns), overloads \(status.overloads), skips \(status.skips), silent checks \(silent)
      the longest render took \(String(format: "%.1f", status.worstLoad * 100))% of its time
      \(arrivals.summary)
    """)
if let failure = status.failure { print("  \(failure)") }
try? FileManager.default.removeItem(at: folder)
exit(good ? 0 : 1)
