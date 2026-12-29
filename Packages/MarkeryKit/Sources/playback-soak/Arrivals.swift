import Foundation
import MarkeryEngine
import Synchronization

/// Listens for the timecode and notes how regularly it comes: a frame of it
/// should be a thirtieth of a second after the last.
final class Arrivals: Sendable {
    let port: UInt16
    private let gaps = Mutex<[Double]>([])

    init() {
        let socket = socket(AF_INET, SOCK_DGRAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        port = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                _ = bind(socket, address, size)
                getsockname(socket, address, &size)
            }
            return UInt16(bigEndian: $0.pointee.sin_port)
        }
        let thread = Thread { [self] in
            // or it's this that's late
            HostClock.makeThisThreadPunctual()
            var bytes = [UInt8](repeating: 0, count: 64)
            var last: (frame: Int, at: UInt64)?
            while recv(socket, &bytes, 64, 0) == 19 {
                let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                let frame = ((Int(bytes[17]) * 60 + Int(bytes[16])) * 60 + Int(bytes[15])) * 30 + Int(bytes[14])
                if let last, frame > last.frame {
                    let gap = Double(now - last.at) / 1e6 - Double(frame - last.frame) * 1000 / 30
                    gaps.withLock { $0.append(abs(gap)) }
                }
                last = (frame, now)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    var summary: String {
        let sorted = gaps.withLock { $0.sorted() }
        guard !sorted.isEmpty else { return "no timecode arrived" }
        let late = { (part: Double) in String(format: "%.2f", sorted[Int(Double(sorted.count - 1) * part)]) }
        return "\(sorted.count) frames of Art-Net, 99 in 100 within \(late(0.99)) ms, and all within \(late(1)) ms"
    }
}
