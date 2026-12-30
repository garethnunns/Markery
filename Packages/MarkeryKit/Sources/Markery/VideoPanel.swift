import AVFoundation
import MarkeryModel
import SwiftUI

/// Keeps a video in step with the song. Its own sound is off: that's a stem,
/// played with the others.
@MainActor final class VideoFollower {
    let player = AVPlayer()
    private let transport: Transport
    private(set) var url: URL?
    /// Where in the video the song starts, in seconds.
    private var offset = 0.0
    private var ends = Double.infinity
    /// It's on its way somewhere, and is asked again once it's there.
    private var isSeeking = false
    /// Not put right again until this, in seconds of the Mac's own clock.
    private var settled = 0.0
    /// Told if the video can't be played.
    var failed: (Bool) -> Void = { _ in }
    private var watching: NSKeyValueObservation?

    /// Further out than this shows.
    static let most = 0.03

    init(_ transport: Transport) {
        self.transport = transport
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
    }

    func show(_ part: MediaPart?) {
        let url = part?.url
        offset = part?.offset.seconds ?? 0
        ends = part.flatMap { part in part.length.map { (part.start + $0).seconds } } ?? .infinity
        guard url != self.url else { return }
        self.url = url
        isSeeking = false
        settled = 0
        failed(false)
        guard let url else { return player.replaceCurrentItem(with: nil) }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        watching = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let self, self.url == url else { return }
                if status == .failed { self.failed(true) } else { self.follow() }
            }
        }
        player.replaceCurrentItem(with: item)
    }

    func close() {
        watching = nil
        show(nil)
    }

    /// Asked for each frame while it plays, and whenever the playhead moves.
    func follow() {
        guard let item = player.currentItem, item.status == .readyToPlay, !isSeeking else { return }
        let place = transport.position + offset
        let length = min(item.duration.isNumeric ? item.duration.seconds : 0, ends)
        let isPlaying = transport.isPlaying && transport.scrub == nil && place < length && place >= 0
        let still = max(0, min(place, length))
        let off = player.currentTime().seconds - still
        guard isPlaying else {
            if player.rate != 0 { player.pause() }
            if abs(off) > 0.002 { seek(to: still) }
            return
        }
        if player.rate == 0 || abs(off) > 0.5 {
            // to where it'll be once it's got there
            seek(to: place + (abs(off) < 0.05 ? 0 : 0.1), starts: true)
        } else if abs(off) > Self.most, CMClockGetTime(CMClockGetHostTimeClock()).seconds > settled {
            start()
        }
    }

    /// Exactly in time, from where the song is now.
    private func start() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        player.setRate(1, time: Self.time(max(0, transport.position + offset)), atHostTime: now)
        settled = now.seconds + 1
    }

    private func seek(to seconds: Double, starts: Bool = false) {
        isSeeking = true
        let wanted = url
        player.seek(to: Self.time(seconds), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.url == wanted else { return }
                self.isSeeking = false
                if starts, self.transport.isPlaying, self.transport.scrub == nil { self.start() } else { self.follow() }
            }
        }
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600_000) }
}

/// The picture.
final class VideoView: NSView {
    private let document: Document
    let follower: VideoFollower
    let picture: AVPlayerLayer
    private var link: CADisplayLink?

    init(_ document: Document, failed: @escaping (Bool) -> Void) {
        self.document = document
        follower = VideoFollower(document.transport)
        picture = AVPlayerLayer(player: follower.player)
        super.init(frame: .zero)
        follower.failed = failed
        wantsLayer = true
        layer?.backgroundColor = .black
        picture.videoGravity = .resizeAspect
        layer?.addSublayer(picture)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
    }

    /// The link keeps hold of this, so it goes when the window does.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return follower.close() }
        link = displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        link?.add(to: .main, forMode: .common)
    }

    func show(_ part: MediaPart?) {
        follower.show(part)
        link?.isPaused = !document.transport.isPlaying
        follower.follow()
    }

    @objc private func tick() { follower.follow() }
}

private struct Picture: NSViewRepresentable {
    let document: Document
    let part: MediaPart
    @Binding var hasFailed: Bool

    func makeNSView(context: Context) -> VideoView {
        VideoView(document) { failed in
            // it can be told while the window's being laid out
            Task { if hasFailed != failed { hasFailed = failed } }
        }
    }

    func updateNSView(_ view: VideoView, context: Context) {
        let transport = document.transport
        // so it's put right when any of these change
        _ = (transport.isPlaying, transport.position)
        view.show(part)
    }

    static func dismantleNSView(_ view: VideoView, coordinator: ()) { view.follower.close() }
}

/// The song's video, in step with the playhead.
struct VideoPanel: View {
    let document: Document
    /// The one that's chosen, if there are several.
    @State private var chosen: String?
    @State private var hasFailed = false

    var body: some View {
        let videos = document.stems.filter(\.isVideo)
        if let video = videos.first(where: { $0.id == chosen }) ?? videos.first {
            VStack(spacing: 0) {
                if videos.count > 1 {
                    Picker("Video", selection: Binding(get: { video.id }, set: { chosen = $0 })) {
                        ForEach(videos) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().controlSize(.small).padding(6)
                }
                if let part = video.part {
                    ZStack {
                        Picture(document: document, part: part, hasFailed: $hasFailed).accessibilityLabel(video.name)
                        if hasFailed {
                            Label("This Mac can't play \(video.name)", systemImage: "exclamationmark.triangle.fill")
                                .symbolRenderingMode(.multicolor).padding(10).background(.regularMaterial)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "\(video.name) Is Missing", systemImage: "exclamationmark.triangle",
                        description: Text(video.media?[.path] ?? "Its file isn't where it was."))
                }
            }
        } else {
            ContentUnavailableView(
                "No Video", systemImage: "film", description: Text("Drop one on the track to see it here."))
        }
    }
}
