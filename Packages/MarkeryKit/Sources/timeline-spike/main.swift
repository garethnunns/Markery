// Scrolls and zooms a made-up track's timeline, and says how many frames came
// late: 16 waveforms and 2,000 markers over five minutes.
//
//   timeline-spike [--seconds 20] [--slow]

import AppKit
import IOSurface

let arguments = CommandLine.arguments
let seconds = arguments.firstIndex(of: "--seconds").flatMap { Double(arguments[$0 + 1]) } ?? 20

let sampleRate = 48_000.0
let trackSamples = 300 * sampleRate
let stemCount = 16
let tileWidth = 512.0

/// The loudest sample in each 64, then in each 128, and so on up.
struct Peaks: Sendable {
    static let base = 6
    let levels: [[Float]]

    init(stem: Int) {
        var level = (0..<Int(trackSamples / 64)).map { i -> Float in
            let time = Double(i) * 64 / sampleRate
            let beat = (time * 2 + Double(stem) / 16).truncatingRemainder(dividingBy: 1)
            return Float(exp(-beat * Double(2 + stem % 5)) * Double.random(in: 0.5...1))
        }
        var levels = [level]
        while level.count > 1_000 {
            level = stride(from: 0, to: level.count - 1, by: 2).map { max(level[$0], level[$0 + 1]) }
            levels.append(level)
        }
        self.levels = levels
    }
}

struct Marker: Sendable {
    let sample: Double
    let name: String
    let hue: Double
}

struct TileKey: Hashable, Sendable {
    let row: Int
    /// Drawn at 2 to this many samples a point.
    let zoom: Int
    let index: Int
}

let peaks = (0..<stemCount).map { Peaks(stem: $0) }
let markers = (0..<2_000).map {
    Marker(sample: Double($0) * trackSamples / 2_000, name: "Cue \($0 + 1)", hue: Double($0 % 8) / 8)
}

/// Draws a tile straight into memory the screen can use, as a CGImage would
/// be copied there on the main thread the first time it's shown.
func drawTile(_ key: TileKey, height: Double, scale: Double) -> IOSurface? {
    let width = Int(tileWidth * scale)
    guard
        let surface = IOSurface(properties: [
            .width: width, .height: Int(height * scale), .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ])
    else { return nil }
    surface.lock(options: [], seed: nil)
    defer { surface.unlock(options: [], seed: nil) }
    guard
        let context = CGContext(
            data: surface.baseAddress, width: width, height: Int(height * scale), bitsPerComponent: 8,
            bytesPerRow: surface.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    context.clear(CGRect(x: 0, y: 0, width: width, height: Int(height * scale)))
    context.scaleBy(x: scale, y: scale)
    let samplesPerPoint = Double(1 << key.zoom)
    let start = Double(key.index) * tileWidth * samplesPerPoint
    if key.row == 0 {
        let first = max(0, Int(start / trackSamples * 2_000) - 40)
        let last = min(markers.count, Int((start + tileWidth * samplesPerPoint) / trackSamples * 2_000) + 1)
        guard first < last else { return surface }
        for marker in markers[first..<last] {
            let x = (marker.sample - start) / samplesPerPoint
            let colour = NSColor(hue: marker.hue, saturation: 0.6, brightness: 0.9, alpha: 1).cgColor
            context.setFillColor(colour)
            context.fill(CGRect(x: x, y: 0, width: 2, height: height))
            let text = NSAttributedString(
                string: marker.name,
                attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.white])
            context.textPosition = CGPoint(x: x + 5, y: height / 2 - 4)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
    } else {
        let track = peaks[key.row - 1]
        let level = min(max(key.zoom - 1 - Peaks.base, 0), track.levels.count - 1)
        let data = track.levels[level]
        let perBucket = Double(64 << level)
        context.setFillColor(CGColor(srgbRed: 0.35, green: 0.65, blue: 0.95, alpha: 1))
        let columns = Int(tileWidth * scale)
        var bars: [CGRect] = []
        bars.reserveCapacity(columns)
        for column in 0..<columns {
            let x = Double(column) / scale
            let bucket = Int((start + x * samplesPerPoint) / perBucket)
            guard bucket >= 0, bucket < data.count else { continue }
            let tall = Double(data[bucket]) * height * 0.95
            bars.append(CGRect(x: x, y: (height - tall) / 2, width: 1 / scale, height: tall))
        }
        context.fill(bars)
    }
    return surface
}

final class TimelineView: NSView {
    let rowHeight = 44.0
    /// Used in order each frame, whichever tiles they show.
    var layers: [CALayer] = []
    var showing: [TileKey?] = []
    var images: [TileKey: IOSurface] = [:]
    var pending: Set<TileKey> = []
    /// The zoom the tiles on screen were drawn at. It stays, stretched, until
    /// all of the next one's are ready.
    var drawnZoom: Int?
    /// A few at a time, so drawing never takes the cores the window needs.
    let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 6
        queue.qualityOfService = .userInitiated
        return queue
    }()
    var slow: [String] = []
    var link: CADisplayLink?
    var began = 0.0
    var previous = 0.0
    var gaps: [Double] = []
    var refresh = 1.0 / 60
    var work: [Double] = []
    var shown = 0
    var missing = 0
    let playhead = CALayer()

    override var isFlipped: Bool { true }

    func start() {
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0.1, alpha: 1)
        playhead.backgroundColor = CGColor(srgbRed: 1, green: 0.4, blue: 0.3, alpha: 1)
        playhead.zPosition = 1
        layer?.addSublayer(playhead)
        link = displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link?.add(to: .main, forMode: .common)
    }

    @objc func tick(_ link: CADisplayLink) {
        let entered = CACurrentMediaTime()
        if began == 0 { began = link.timestamp }
        let elapsed = link.timestamp - began
        // the first second is for the window to open and the first tiles to draw
        if previous > 0, elapsed > 1 { gaps.append(link.timestamp - previous) }
        previous = link.timestamp
        refresh = link.duration
        if elapsed > seconds { return report() }

        // scrolls at a steady zoom for the first half, then zooms in and out
        let half = seconds / 2
        if layers.isEmpty { for _ in 0..<(stemCount + 1) * 9 { addLayer() } }
        let zoom = elapsed < half ? 9.0 : 9.0 + 2.5 * sin((elapsed - half) * 1.5)
        let samplesPerPoint = pow(2, zoom)
        let centre = trackSamples / 2 + elapsed * 400 * 512
        layOut(from: centre - bounds.width / 2 * samplesPerPoint, samplesPerPoint: samplesPerPoint, count: elapsed > 1)
        if elapsed > 1 {
            let took = CACurrentMediaTime() - entered
            work.append(took)
            if took > 0.004 || (gaps.last ?? 0) > refresh * 1.5 {
                slow.append(
                    String(
                        format: "  at %.2f s: work %.1f ms, gap %.1f ms, zoom %d, %d images, %d pending", elapsed,
                        took * 1_000, (gaps.last ?? 0) * 1_000, drawnZoom ?? 0, images.count, pending.count))
            }
        }
    }

    /// The tiles across the view at a zoom.
    func span(_ zoom: Int, from start: Double, samplesPerPoint: Double) -> ClosedRange<Int> {
        let tileSamples = tileWidth * Double(1 << zoom)
        let first = Int((start / tileSamples).rounded(.down))
        return first...Int(((start + bounds.width * samplesPerPoint) / tileSamples).rounded(.down))
    }

    func layOut(from start: Double, samplesPerPoint: Double, count: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let exact = samplesPerPoint.logarithm2
        let wanted = Int(exact.rounded(.down))
        // the next zoom each way is drawn as it comes near
        let part = exact - Double(wanted)
        let near = part > 0.6 ? wanted + 1 : part < 0.4 ? wanted - 1 : wanted
        for zoom in Set([wanted, near]) {
            let across = span(zoom, from: start, samplesPerPoint: samplesPerPoint)
            // one more each side is drawn before it's needed
            for index in (across.lowerBound - 1)...(across.upperBound + 1) {
                let now = zoom == wanted && across.contains(index)
                for row in 0...stemCount { request(TileKey(row: row, zoom: zoom, index: index), now: now) }
            }
        }
        let across = span(wanted, from: start, samplesPerPoint: samplesPerPoint)
        let ready = across.allSatisfy { index in
            (0...stemCount).allSatisfy { images[TileKey(row: $0, zoom: wanted, index: index)] != nil }
        }
        if ready || drawnZoom == nil { drawnZoom = wanted }
        let zoom = drawnZoom!

        let tileSamples = tileWidth * Double(1 << zoom)
        let width = tileSamples / samplesPerPoint
        var used = 0
        for index in span(zoom, from: start, samplesPerPoint: samplesPerPoint) {
            let x = (Double(index) * tileSamples - start) / samplesPerPoint
            for row in 0...stemCount {
                let key = TileKey(row: row, zoom: zoom, index: index)
                let image = images[key]
                if count {
                    shown += 1
                    if image == nil { missing += 1 }
                }
                if used == layers.count { addLayer() }
                let layer = layers[used]
                if showing[used] != key || layer.contents == nil {
                    layer.contents = image
                    showing[used] = key
                }
                layer.isHidden = false
                layer.frame = CGRect(x: x, y: Double(row) * (rowHeight + 4), width: width, height: rowHeight)
                used += 1
            }
        }
        for index in used..<layers.count { layers[index].isHidden = true }
        if images.count > 900 { forget(near: wanted, from: start, samplesPerPoint: samplesPerPoint) }
        playhead.frame = CGRect(x: bounds.width / 2, y: 0, width: 1, height: bounds.height)
    }

    /// Lets go of a few tiles that are nowhere near, away from the main
    /// thread: freeing a thousand at once takes two frames.
    func forget(near zoom: Int, from start: Double, samplesPerPoint: Double) {
        let spans = Dictionary(
            uniqueKeysWithValues: (zoom - 1...zoom + 1).map {
                ($0, span($0, from: start, samplesPerPoint: samplesPerPoint))
            })
        var freed: [IOSurface] = []
        for key in images.keys {
            if let across = spans[key.zoom], key.index >= across.lowerBound - 2, key.index <= across.upperBound + 2 {
                continue
            }
            if key.zoom == drawnZoom, key.zoom != zoom { continue }
            if let image = images.removeValue(forKey: key) { freed.append(image) }
            if freed.count == 24 { break }
        }
        DispatchQueue.global(qos: .utility).async { [freed] in _ = freed.count }
    }

    func addLayer() {
        let layer = CALayer()
        self.layer?.addSublayer(layer)
        layers.append(layer)
        showing.append(nil)
    }

    func request(_ key: TileKey, now: Bool) {
        guard images[key] == nil, pending.insert(key).inserted else { return }
        let height = rowHeight
        let scale = window?.backingScaleFactor ?? 2
        let operation = BlockOperation {
            let image = drawTile(key, height: height, scale: scale)
            DispatchQueue.main.async { [self] in
                pending.remove(key)
                images[key] = image
            }
        }
        operation.queuePriority = now ? .high : .low
        queue.addOperation(operation)
    }

    func report() {
        link?.invalidate()
        let late = gaps.filter { $0 > refresh * 1.5 }.count
        let ours = work.filter { $0 > refresh }.count
        let sorted = work.sorted()
        func ms(_ value: Double) -> String { String(format: "%.2f ms", value * 1_000) }
        print(
            """
            \(Int((1 / refresh).rounded())) Hz display, \(gaps.count) frames, \(late) late (\(String(format: "%.2f", 100 * Double(late) / Double(max(gaps.count, 1))))%), \(ours) of them ours
              longest gap \(ms(gaps.max() ?? 0)); work a frame: middle \(ms(sorted[sorted.count / 2])), 99% \(ms(sorted[sorted.count * 99 / 100])), worst \(ms(sorted.last ?? 0))
              tiles not drawn in time \(String(format: "%.2f", 100 * Double(missing) / Double(max(shown, 1))))%
            """)
        if arguments.contains("--slow") { print(slow.joined(separator: "\n")) }
        exit(0)
    }
}

extension Double {
    var logarithm2: Double { log2(self) }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 1_600, height: 860), styleMask: [.titled, .closable], backing: .buffered,
    defer: false)
window.title = "Timeline test - closes by itself"
let view = TimelineView(frame: window.contentLayoutRect)
window.contentView = view
window.center()
window.makeKeyAndOrderFront(nil)
app.activate()
view.start()
app.run()
