import AVFoundation
import CoreText
import Foundation
import MarkeryEngine
import MarkeryModel

/// A made-up recording of a show: Harbour Lights going into Paper Lanterns,
/// with the crowd. The desk has a file for each side and one for its timecode,
/// and the camera was started a few seconds later.
struct ShowRecord {
    /// A track as it was made for the demo.
    struct Part {
        var name: String
        var start: String
        var length: Double
        var stems: [String: [Float]]
    }

    static let name = "Harbour Hall, Night One"
    static let camera = 3.2
    private static let rate = 48_000
    let parts: [Part]
    /// Where each starts, in seconds: the second comes in over the end of the
    /// first.
    let starts: [Double]
    let length: Double

    init(_ parts: [Part]) {
        self.parts = parts
        starts = [6, 6 + parts[0].length - 6]
        length = starts[1] + parts[1].length + 8
    }

    private var frames: Int { Int(length * Double(Self.rate)) }

    /// Louder before, between and after.
    private func crowd() -> [Float] {
        var (seed, low, all): (UInt64, Float, [Float]) = (3, 0, [])
        all.reserveCapacity(frames)
        for i in 0..<frames {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Float(seed >> 33) / Float(1 << 30) - 1
            low += 0.12 * (noise - low)
            let time = Double(i) / Double(Self.rate)
            let near = [starts[0], starts[1] + 1, starts[1] + parts[1].length].map { exp(-pow((time - $0) / 5, 2)) }
                .max()!
            all.append(low * Float(0.03 + 0.22 * near))
        }
        return all
    }

    /// How much of a stem is on the left and right of the mix.
    private func pan(_ name: String) -> (Float, Float) {
        switch name {
        case "Keys": (0.42, 0.24)
        case "Hihat", "Synth": (0.22, 0.4)
        default: (0.34, 0.34)
        }
    }

    func write(to folder: URL) async throws {
        let crowd = crowd()
        var (left, right) = (crowd.map { $0 * 0.4 }, crowd.map { $0 * 0.4 })
        for (part, start) in zip(parts, starts) {
            let first = Int(start * Double(Self.rate))
            for (name, samples) in part.stems {
                let (l, r) = pan(name)
                for (i, sample) in samples.enumerated() where first + i < frames {
                    left[first + i] += sample * l
                    right[first + i] += sample * r
                }
            }
        }
        left = left.map { tanh($0) * 0.9 }
        right = right.map { tanh($0) * 0.9 }
        var code = [Float](repeating: 0, count: frames)
        for (place, part) in parts.enumerated() {
            let end = place + 1 < starts.count ? starts[place + 1] - 1 : starts[place] + part.length
            let signal = timecode(part.start, seconds: end - starts[place])
            let first = Int(starts[place] * Double(Self.rate))
            code.replaceSubrange(first..<first + signal.count, with: signal)
        }
        try save(code, folder.appending(path: "60-LTC.wav"))
        try save(left, folder.appending(path: "61-Main Mix L.wav"))
        try save(right, folder.appending(path: "62-Main Mix R.wav"))
        // from the back of the room
        let late = Int(Self.camera * Double(Self.rate))
        let heard = (late..<frames).map { tanh((left[$0] + right[$0]) * 0.3 + crowd[$0] * 1.4) }
        try await film(folder.appending(path: "Camera.mov"), sound: heard)
    }

    private func save(_ samples: [Float], _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(Self.rate), channels: 1)!
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Double(Self.rate), AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
            ])
        try file.write(from: buffer(samples[...], format))
    }

    private func buffer(_ samples: ArraySlice<Float>, _ format: AVAudioFormat) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
        return buffer
    }

    // MARK: The camera

    private static let (width, height) = (640, 360)

    /// A stage with lights that go with the music, and what's being played.
    private func film(_ url: URL, sound: [Float]) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let picture = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.width, AVVideoHeightKey: Self.height,
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: picture,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: Self.height,
            ])
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(Self.rate), channels: 1)!
        let audio = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 96_000,
            ], sourceFormatHint: format.formatDescription)
        writer.add(picture)
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let each = Self.rate / 25
        var glow = [Double](repeating: 0, count: 8)
        // Either can make the other wait, so it's whichever is ready.
        var (frame, heard) = (0, 0)
        let count = sound.count / each
        while frame < count || heard < sound.count {
            if heard < sound.count, audio.isReadyForMoreMediaData {
                let to = min(heard + Self.rate / 2, sound.count)
                audio.append(try sample(buffer(sound[heard..<to], format), at: heard))
                heard = to
                if heard == sound.count { audio.markAsFinished() }
            } else if frame < count, picture.isReadyForMoreMediaData {
                var made: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
                guard let made else { throw CocoaError(.fileWriteUnknown) }
                let loud = Double(sound[frame * each..<(frame + 1) * each].lazy.map(abs).max() ?? 0)
                // each light picks up the last one's a frame later
                glow = [max(loud * 1.5, glow[0] * 0.8)] + glow.dropLast()
                draw(made, glow, at: Self.camera + Double(frame) / 25)
                adaptor.append(made, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 25))
                frame += 1
                if frame == count { picture.markAsFinished() }
            } else {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func sample(_ buffer: AVAudioPCMBuffer, at frame: Int) throws -> CMSampleBuffer {
        var made: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: buffer.format.formatDescription, sampleCount: CMItemCount(buffer.frameLength),
            presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(Self.rate)),
            packetDescriptions: nil, sampleBufferOut: &made)
        guard let made else { throw CocoaError(.fileWriteUnknown) }
        CMSampleBufferSetDataBufferFromAudioBufferList(
            made, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
            bufferList: buffer.audioBufferList)
        CMSampleBufferSetDataReady(made)
        return made
    }

    private func draw(_ buffer: CVPixelBuffer, _ glow: [Double], at time: Double) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: Self.width, height: Self.height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        let size = CGSize(width: Self.width, height: Self.height)
        context.setFillColor(CGColor(srgbRed: 0.03, green: 0.03, blue: 0.06, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let playing = starts.lastIndex { $0 <= time && time < $0 + parts[starts.firstIndex(of: $0)!].length }
        let tint: (Double, Double, Double) =
            playing == 0 ? (0.2, 0.6, 0.9) : playing == 1 ? (1, 0.5, 0.15) : (0.4, 0.4, 0.4)
        for (place, level) in glow.enumerated() {
            let x = (Double(place) + 0.5) / 8 * size.width
            let lean = sin(time * 0.7 + Double(place)) * 60
            context.setFillColor(
                CGColor(srgbRed: tint.0, green: tint.1, blue: tint.2, alpha: min(0.75, 0.06 + level * 0.7)))
            context.move(to: CGPoint(x: x - 4, y: size.height))
            context.addLine(to: CGPoint(x: x + 4, y: size.height))
            context.addLine(to: CGPoint(x: x + lean + 46, y: 60))
            context.addLine(to: CGPoint(x: x + lean - 46, y: 60))
            context.fillPath()
        }
        let text = playing.map { parts[$0].name } ?? Self.name
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 26, nil),
                    .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.9),
                ]))
        context.textPosition = CGPoint(x: 24, y: 22)
        CTLineDraw(line, context)
    }

    // MARK: Into the project

    /// The show record as a track, and its part of each of the others.
    func add(to file: ProjectFile, from folder: URL, list: String?) async throws {
        var plan = ImportPlan(files: await MediaScan([folder]).files)
        plan.join()
        plan.tracks[0].name = Self.name
        plan.tracks[0].isShow = true
        for stem in plan.tracks[0].stems.indices {
            plan.tracks[0].stems[stem].copies = true
            if plan.tracks[0].stems[stem].file.isVideo { plan.tracks[0].stems[stem].time = Ticks(seconds: Self.camera) }
        }
        _ = try file.perform(plan, into: list) { _ in }
        guard let show = file.project.all(.track).first(where: { $0[.name] == Self.name }) else { return }
        // the camera's own sound is only heard when it's asked for
        let films = file.project.all(.clip, of: .version, show[.version] ?? "").filter {
            $0[.media].flatMap { file.project[$0] }?.isVideo == true
        }
        _ = try file.perform(
            "Mute the camera", films.compactMap { $0[.stem] }.map { Change($0).setting(.muted, true) })
        let runs = try await TimecodeRun.read(folder.appending(path: "60-LTC.wav"))
        let known = parts.compactMap { part in
            file.project.all(.track).first { $0[.name] == part.name }.map {
                ShowTrack.Known(
                    id: $0.id, name: part.name, start: Timecode(part.start, rate: .fps25), length: part.length)
            }
        }
        let found = ShowTrack.find(in: runs, of: known, length: length)
        _ = try file.perform(
            "Split \(Self.name) into tracks",
            file.project.split(
                show, into: found, named: "Night One", runsOn: Ticks(seconds: 20), takesMarkers: false, list: list))
    }
}
