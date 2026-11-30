#if !os(tvOS)
import AVFoundation
import VideoToolbox

/// Which of a video's streams to download for a resolution: the same picture in the fewest bytes.
/// YouTube makes each resolution in more than one format, and the newer ones (VP9, AV1) hold the same
/// picture in about a third less than H.264. They're saved exactly as YouTube sends them (converting
/// always loses a little), and only where this device decodes them in hardware: in software they'd
/// cost battery and heat every time they're played.
enum DownloadCodec {
    static let playsAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)
    static let playsVP9: Bool = {
        #if os(macOS)
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        #endif
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9)
    }()

    /// The stream to download, as the download task asks for it; nil to leave it to the task.
    /// AVFoundation doesn't name the codec of a VP9 or AV1 stream: the manifest does, and the streams
    /// are matched to it by their bit rate.
    static func qualifier(of asset: AVURLAsset, master: String, height: Int) async -> AVAssetVariantQualifier? {
        guard let variants = try? await asset.load(.variants) else { return nil }
        var codecs: [Int: String] = [:]
        for line in master.split(separator: "\n") where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let rate = line.firstMatch(of: /[:,]BANDWIDTH=(\d+)/).flatMap({ Int($0.1) }),
                  let names = line.firstMatch(of: /CODECS="([^"]+)"/) else { continue }
            codecs[rate] = String(names.1)
        }
        struct Option { let variant: AVAssetVariant; let side: Int; let rate: Int; let bits: Double; let fullSound: Bool }
        let options = variants.compactMap { variant -> Option? in
            guard let video = variant.videoAttributes, let bits = variant.peakBitRate, let codec = codecs[Int(bits)] else { return nil }
            if codec.hasPrefix("vp09") { guard playsVP9 else { return nil } }
            if codec.hasPrefix("av01") { guard playsAV1 else { return nil } }
            let size = video.presentationSize
            return Option(variant: variant, side: Int(min(size.width, size.height).rounded()),
                          rate: Int((video.nominalFrameRate ?? 30).rounded()), bits: bits, fullSound: codec.contains("mp4a.40.2"))
        }
        // The best at or below what was chosen, then the smoothest of those, then the fewest bytes
        // (never with the thinner sound the smallest streams come with).
        let within = options.filter { $0.side <= height }
        guard let side = within.map(\.side).max() else { return nil }
        let best = within.filter { $0.side == side }
        let rate = best.map(\.rate).max() ?? 0
        let smooth = best.filter { $0.rate >= rate - 1 }
        let sounding = smooth.filter(\.fullSound)
        guard let chosen = (sounding.isEmpty ? smooth : sounding).min(by: { $0.bits < $1.bits }) else { return nil }
        return AVAssetVariantQualifier(predicate: NSPredicate(format: "peakBitRate > %f AND peakBitRate < %f", chosen.bits - 1, chosen.bits + 1))
    }
}
#endif
