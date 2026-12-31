import AppKit
import IOSurface
import MarkeryEngine
import MarkeryModel

/// A piece of a waveform, 512 points across.
struct TileKey: Hashable, Sendable {
    static let width = 512.0
    /// The id of what it's of.
    let media: String
    /// Nil to colour it by what's low, middle and high.
    let colour: String?
    /// For a light window, which wants them darker.
    var isLight = false
    let height: Double
    let scale: Double
    /// Each step is twice as much of the track in a point.
    let zoom: Int
    let index: Int

    static func perPoint(_ zoom: Int) -> Double { pow(2, Double(zoom)) / 48_000 }
    var perPoint: Double { Self.perPoint(zoom) }
    var seconds: Double { Self.width * perPoint }
}

/// Draws waveforms away from the main thread and keeps the ones used last.
/// `timeline-spike` is where this was worked out, and measured.
@MainActor final class TileStore {
    static let shared = TileStore()
    private static let most = 500

    private var images: [TileKey: (surface: IOSurface, used: Int)] = [:]
    private var pending: Set<TileKey> = []
    private var uses = 0
    /// Told when there's a new tile.
    private let views = NSHashTable<WaveView>.weakObjects()
    /// A few at a time, so drawing never takes the cores the window needs.
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 6
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func add(_ view: WaveView) { views.add(view) }

    func image(_ key: TileKey) -> IOSurface? {
        guard let found = images[key] else { return nil }
        uses += 1
        images[key]?.used = uses
        return found.surface
    }

    func request(_ key: TileKey, of peaks: Peaks, now: Bool) {
        guard images[key] == nil, pending.insert(key).inserted else { return }
        let operation = BlockOperation {
            let surface = Self.draw(key, of: peaks)
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(key, surface) } }
        }
        operation.queuePriority = now ? .high : .low
        queue.addOperation(operation)
    }

    private func finish(_ key: TileKey, _ surface: IOSurface?) {
        pending.remove(key)
        guard let surface else { return }
        uses += 1
        images[key] = (surface, uses)
        if images.count > Self.most { forget() }
        for view in views.allObjects where view.media == key.media { view.refresh() }
    }

    /// Lets go of a few at a time, on another thread: freeing a lot at once
    /// holds the window up.
    private func forget() {
        let oldest = images.sorted { $0.value.used < $1.value.used }.prefix(24)
        let freed = oldest.map(\.value.surface)
        for (key, _) in oldest { images[key] = nil }
        DispatchQueue.global(qos: .utility).async { _ = freed.count }
    }

    /// Straight into memory the screen can use, as a `CGImage` would be copied
    /// there on the main thread the first time it's shown.
    nonisolated static func draw(_ key: TileKey, of peaks: Peaks) -> IOSurface? {
        let columns = Int(TileKey.width * key.scale)
        let rows = Int(key.height * key.scale)
        guard columns > 0, rows > 0,
            let surface = IOSurface(properties: [
                .width: columns, .height: rows, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
            ])
        else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard
            let context = CGContext(
                data: surface.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
                bytesPerRow: surface.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: columns, height: rows))
        let step = key.perPoint / key.scale
        let start = Double(key.index) * key.seconds
        if let colour = key.colour { context.setFillColor(CGColor.hex(colour)) }
        let bands = [Colours.low, Colours.middle, Colours.high, Colours.plain].map(rgb)
        var bars: [CGRect] = []
        bars.reserveCapacity(columns)
        for column in 0..<columns {
            let from = start + Double(column) * step
            if from >= peaks.length { break }
            let tall = max(key.scale, Double(peaks.loudest(from: from, to: from + step)) * Double(rows))
            let bar = CGRect(x: Double(column), y: (Double(rows) - tall) / 2, width: 1, height: tall)
            if key.colour != nil {
                bars.append(bar)
            } else {
                let mix = blend(peaks.bands(from: from, to: from + step), bands) * (key.isLight ? 0.72 : 1)
                context.setFillColor(red: mix.x, green: mix.y, blue: mix.z, alpha: 1)
                context.fill(bar)
            }
        }
        context.fill(bars)
        return surface
    }

    /// The bands' colours, each as much as there is of it, as bright as they
    /// go, or the last colour for silence. Highs are quieter than lows in most music, so they count for more.
    nonisolated static func blend(
        _ bands: (low: Float, middle: Float, high: Float), _ colours: [SIMD3<Double>]
    ) -> SIMD3<Double> {
        // only noise
        guard max(bands.low, bands.middle, bands.high) > 0.01 else { return colours[3] }
        let parts = [Double(bands.low), Double(bands.middle) * 1.5, Double(bands.high) * 3].map { $0 * $0 }
        let mixed = zip(parts, colours).reduce(SIMD3<Double>()) { $0 + $1.0 * $1.1 }
        return mixed / mixed.max()
    }
}

private func rgb(_ hex: String) -> SIMD3<Double> {
    let value = Int(hex.dropFirst(), radix: 16) ?? 0x808080
    return SIMD3(Double(value >> 16 & 0xFF), Double(value >> 8 & 0xFF), Double(value & 0xFF)) / 255
}

extension CGColor {
    static func hex(_ hex: String) -> CGColor {
        let colour = rgb(hex)
        return CGColor(srgbRed: colour.x, green: colour.y, blue: colour.z, alpha: 1)
    }
}
