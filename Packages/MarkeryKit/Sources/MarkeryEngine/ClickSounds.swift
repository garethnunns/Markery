import Foundation
import MarkeryEngineCore

/// The metronome's two sounds, made here: higher for the first beat of a bar.
struct ClickSounds {
    private let bar: [Float]
    private let beat: [Float]

    init(sampleRate: Int) {
        // it goes from nothing in half a millisecond, and is gone in 40
        func sound(_ hertz: Double) -> [Float] {
            (0..<sampleRate / 25).map { i in
                let seconds = Double(i) / Double(sampleRate)
                let level = min(1, seconds / 0.0005) * exp(-seconds / 0.006)
                return Float(0.7 * level * sin(2 * .pi * hertz * seconds))
            }
        }
        (bar, beat) = (sound(1_760), sound(1_175))
    }

    /// Adds what's heard of the clicks in a block, to its left and then its
    /// right. None at `before` or after it start.
    func write(
        _ clicks: [Player.Click], at start: Int64, frames: Int, before: Int64 = .max,
        to block: UnsafeMutablePointer<Float>
    ) {
        var (low, high) = (0, clicks.count)
        while low < high {
            let middle = (low + high) / 2
            if clicks[middle].position + Int64(beat.count) <= start { low = middle + 1 } else { high = middle }
        }
        for click in clicks[low...] {
            guard click.position < min(before, start + Int64(frames)) else { break }
            let sound = click.isBar ? bar : beat
            let from = Int(max(0, click.position - start))
            for i in from..<max(from, min(frames, Int(click.position - start) + sound.count)) {
                let value = sound[i - Int(click.position - start)]
                block[i] += value
                block[i + Int(MK_BLOCK_FRAMES)] += value
            }
        }
    }
}
