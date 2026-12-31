import CoreGraphics
import Foundation
import MarkeryEngineCore

/// Sends pictures over the network with NDI, on a queue of its own.
public final class NDISender: @unchecked Sendable {
    public static let (width, height, rate) = (1920, 1080, 30)

    private let queue = DispatchQueue(label: "app.markery.ndi", qos: .userInitiated)
    private let sender: OpaquePointer
    private let context: CGContext
    private let lock = NSLock()
    private var isSending = false
    private var watching = 0

    /// Whether NDI is installed. It takes a moment the first time.
    public static func isInstalled() -> Bool { mk_ndi_load() }

    public init?(name: String) {
        guard let sender = mk_ndi_create(name) else { return nil }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard
            let context = CGContext(
                data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
        else {
            mk_ndi_destroy(sender)
            return nil
        }
        (self.sender, self.context) = (sender, context)
    }

    deinit { mk_ndi_destroy(sender) }

    /// How many are showing it, as of the last picture.
    public var watchers: Int { lock.withLock { watching } }

    /// Draws the next picture here, then sends it from the queue. If the last is
    /// still going, this one's left out. It says whether it was drawn.
    @discardableResult public func send(_ draw: (CGContext) -> Void) -> Bool {
        let isFree = lock.withLock {
            defer { isSending = true }
            return !isSending
        }
        guard isFree else { return false }
        context.saveGState()
        draw(context)
        context.restoreGState()
        queue.async { [self] in
            if let data = context.data {
                mk_ndi_send(
                    sender, data.assumingMemoryBound(to: UInt8.self), Int32(Self.width), Int32(Self.height),
                    Int32(context.bytesPerRow), Int32(Self.rate))
            }
            let count = Int(mk_ndi_watchers(sender))
            lock.withLock { (isSending, watching) = (false, count) }
        }
        return true
    }
}
