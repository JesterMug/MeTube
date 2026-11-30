import CoreGraphics
import Foundation
import SwiftUI
import Vision
import os

/// Which picture of a video Continue Watching shows, and what in it must stay in view: faces first,
/// otherwise whatever the eye goes to. Worked out once per video by Vision on the device (a fraction
/// of a second, on a small copy of the picture) and remembered.
actor HeroFraming {
    static let shared = HeroFraming()

    struct Choice: Codable, Equatable, Sendable {
        /// The still to show (1–3); 0 is the thumbnail.
        var still: Int
        /// What to keep in view, as a place in the picture (0…1 from the top left).
        var x: Double
        var y: Double

        static let centre = Choice(still: 0, x: 0.5, y: 0.5)
    }

    /// Read at once, so a picture worked out before is placed right in its first frame.
    private static let known = OSAllocatedUnfairLock<[String: Choice]>(
        initialState: (try? JSONDecoder().decode([String: Choice].self, from: Data(contentsOf: file))) ?? [:])
    nonisolated static func known(_ videoId: String, preferred: Int?) -> Choice? { known.withLock { $0["\(videoId)|\(preferred ?? 0)"] } }

    private var working: [String: Task<Choice?, Never>] = [:]
    private static let limit = 200
    private static var file: URL { URL.cachesDirectory.appending(path: "MeTube/hero-framing.json") }

    /// `preferred`: the still nearest where the video was left, or nil for the thumbnail.
    func choice(for videoId: String, preferred: Int?) async -> Choice? {
        let key = "\(videoId)|\(preferred ?? 0)"
        if let choice = Self.known(videoId, preferred: preferred) { return choice }
        if let task = working[key] { return await task.value }
        let task = Task(priority: .utility) { await Self.work(videoId, preferred: preferred) }
        working[key] = task
        let choice = await task.value
        working[key] = nil
        // No picture (offline): asked again another time.
        guard let choice else { return nil }
        let all = Self.known.withLock { known in
            if known.count >= Self.limit { known = [:] }
            known[key] = choice
            return known
        }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(all).write(to: Self.file, options: .atomic)
        return choice
    }

    /// With Clear History: the file is, in effect, a list of videos watched.
    func forgetAll() {
        Self.known.withLock { $0 = [:] }
        try? FileManager.default.removeItem(at: Self.file)
    }

    private static func work(_ videoId: String, preferred: Int?) async -> Choice? {
        func picture(_ names: [String]) async -> CGImage? {
            for name in names {
                guard let url = URL(string: "https://i.ytimg.com/vi/\(videoId)/\(name).jpg") else { continue }
                if let image = await ImageCache.shared.image(for: url, maxPixels: 480) { return image }
            }
            return nil
        }
        // The still where it was left, unless it's a bad frame (black, blurred, part of a fade, barred at
        // the sides) or its subject is low, where the words go: then the better of the others, and
        // the thumbnail when none is good.
        if let preferred {
            var low: Choice?
            for still in [preferred] + [2, 1, 3].filter({ $0 != preferred }) {
                guard let image = await picture(["maxres\(still)", "sd\(still)", "hq\(still)"]), await isGood(image) else { continue }
                let place = await subject(of: image)
                // Stills are drawn larger, to lose their black bars.
                let zoom = Double(HeroPicture.stillZoom)
                let choice = Choice(still: still, x: min(max(0.5 + (place.x - 0.5) * zoom, 0), 1), y: min(max(0.5 + (place.y - 0.5) * zoom, 0), 1))
                if choice.y <= 0.62 { return choice }
                if choice.y < (low?.y ?? 1) { low = choice }
            }
            if let low, low.y <= 0.75 { return low }
        }
        guard let image = await picture(["maxresdefault", "hqdefault"]) else { return nil }
        let place = await subject(of: image)
        return Choice(still: 0, x: place.x, y: place.y)
    }

    /// Simulators have no Neural Engine: there the CPU does it.
    private static func onDevice<Request: VisionRequest>(_ request: Request) -> Request {
        #if targetEnvironment(simulator)
        var request = request
        for (stage, devices) in request.supportedComputeStageDevices {
            for device in devices { if case .cpu = device { request.setComputeDevice(device, for: stage) } }
        }
        return request
        #else
        return request
        #endif
    }

    private static func subject(of image: CGImage) async -> CGPoint {
        if let faces = try? await onDevice(DetectFaceRectanglesRequest()).perform(on: image), !faces.isEmpty {
            // The biggest faces, weighted by size: two people talking are both kept.
            let boxes = faces.map(\.boundingBox.cgRect).filter { $0.width * $0.height > 0.004 }
            let total = boxes.reduce(0) { $0 + $1.width * $1.height }
            if total > 0 {
                let x = boxes.reduce(0) { $0 + $1.midX * $1.width * $1.height } / total
                let y = boxes.reduce(0) { $0 + $1.midY * $1.width * $1.height } / total
                return CGPoint(x: x, y: 1 - y)  // Vision counts from the bottom
            }
        }
        if let saliency = try? await onDevice(GenerateAttentionBasedSaliencyImageRequest()).perform(on: image),
           let box = saliency.salientObjects.map(\.boundingBox.cgRect).max(by: { $0.width * $0.height < $1.width * $1.height }) {
            return CGPoint(x: box.midX, y: 1 - box.midY)
        }
        return CGPoint(x: 0.5, y: 0.5)
    }

    /// Bright enough to see, with something in it, and not a blur.
    private static func isGood(_ image: CGImage) async -> Bool {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return true }
        // The middle, without the bars.
        let middle = pixels[(side * 8)..<(side * (side - 8))].map(Double.init)
        let mean = middle.reduce(0, +) / Double(middle.count)
        let spread = (middle.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(middle.count)).squareRoot()
        guard mean > 22, mean < 238, spread > 14 else { return false }
        // Black bars down both sides (an old 4:3 video): the thumbnail looks better.
        func column(_ x: Int) -> Double { (side / 4..<side * 3 / 4).reduce(0.0) { $0 + Double(pixels[$1 * side + x]) } / Double(side / 2) }
        if (0..<5).allSatisfy({ column($0) < 10 && column(side - 1 - $0) < 10 }) { return false }
        // Vision's own word on how good a picture is (-1…1): a blurred or half-faded frame is low.
        if let score = try? await onDevice(CalculateImageAestheticsScoresRequest()).perform(on: image) { return score.overallScore > -0.45 }
        return true
    }
}

/// A picture filling its frame, shifted (as far as it has room to) so that its subject is at `target`:
/// the part of the frame that's clear of the title and buttons.
struct FramedFill<Content: View>: View {
    let focus: UnitPoint
    let target: UnitPoint
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.size
            let scale = max(frame.width / 16, frame.height / 9)
            let size = CGSize(width: 16 * scale, height: 9 * scale)
            let x = min(0, max(frame.width - size.width, frame.width * target.x - size.width * focus.x))
            let y = min(0, max(frame.height - size.height, frame.height * target.y - size.height * focus.y))
            content()
                .frame(width: size.width, height: size.height)
                .clipped()
                .offset(x: x, y: y)
        }
        .clipped()
    }
}
