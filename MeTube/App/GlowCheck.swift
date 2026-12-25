#if DEBUG
import CoreGraphics
import Foundation

/// The checks of the light behind a page (`--library-check`): words can be read on it whatever the picture.
@MainActor enum GlowCheck {
    private static func plain(_ red: Double, _ green: Double, _ blue: Double) -> CGImage? {
        let context = CGContext(data: nil, width: 160, height: 90, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        return context?.makeImage()
    }

    private static func colours(_ image: CGImage?) -> [Glow.Parts] {
        guard let data = image?.dataProvider?.data as Data? else { return [] }
        return stride(from: 0, to: data.count, by: 4).map { (Double(data[$0]) / 255, Double(data[$0 + 1]) / 255, Double(data[$0 + 2]) / 255) }
    }

    static func results() -> [(name: String, actual: [String], wanted: [String])] {
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        func light(_ shade: AccentShade) -> Double { Glow.luminance((shade.red, shade.green, shade.blue)) }
        let tint: Glow.Parts = (0.2, 0.52, 0.98)
        let pictures = [plain(1, 1, 1), plain(0, 0, 0), plain(0.5, 0.5, 0.5), plain(1, 0.95, 0), plain(0, 1, 0), plain(0, 0, 1), plain(1, 0, 0), plain(0, 1, 1), plain(1, 0, 1), nil]
        let shades = [AccentShade(1.0, 0.27, 0.23)] + Profiles.shades.dropFirst()
        var quiet: [String] = [], coloured: [String] = []
        for dark in [true, false] {
            var least = (quiet: 21.0, coloured: 21.0)
            let ink = dark ? 1.0 : 0.0, words = shades.map { light(dark ? $0.lightened(to: 7.4) : $0.deepened(to: 7)) }
            for picture in pictures {
                for c in colours(Glow.make(picture, tint: tint, dark: dark)) {
                    let page = Glow.luminance(c)
                    // (Quiet words are the page's ink at 64 percent.)
                    let grey: Glow.Parts = (ink * 0.64 + c.red * 0.36, ink * 0.64 + c.green * 0.36, ink * 0.64 + c.blue * 0.36)
                    least.quiet = min(least.quiet, contrast(page, Glow.luminance(grey)))
                    for word in words { least.coloured = min(least.coloured, contrast(page, word)) }
                }
            }
            quiet.append("\(least.quiet >= 4.5)")
            coloured.append("\(least.coloured >= 4.5)")
        }
        let grey = colours(Glow.make(plain(0.5, 0.5, 0.5), tint: tint, dark: true)).first, red = colours(Glow.make(plain(0.8, 0.1, 0.1), tint: tint, dark: true)).first
        let foot = colours(Glow.make(plain(0.8, 0.1, 0.1), tint: tint, dark: true)).last
        let began = Date.now
        for _ in 0..<3 { _ = Glow.make(pictures[4], tint: tint, dark: true) }
        let each = Date.now.timeIntervalSince(began) / 3
        return [
            ("glow: quiet words can be read on any picture's light, dark and light", quiet, ["true", "true"]),
            ("glow: and words in every profile's colour", coloured, ["true", "true"]),
            ("glow: a grey picture takes the profile's colour, another keeps its own", ["\((grey?.blue ?? 0) > (grey?.red ?? 1))", "\((red?.red ?? 0) > (red?.blue ?? 1))"], ["true", "true"]),
            ("glow: gone by the page's foot", ["\(abs((foot?.red ?? 1) - Glow.darkBase.red) < 0.01)"], ["true"]),
            // (Many times quicker in the app you get: these checks are in a build that isn't sped up.)
            ("glow: quick to make", ["\(each < 0.5)"], ["true"]),
        ]
    }
}
#endif
