import Accelerate
import ImageIO
import SwiftUI

/// The light behind a page: its picture's colours, made tiny and blurred once, then stretched. Nothing is blurred
/// while the page scrolls or a video plays.
///
/// The page's own colour is in it already, and how light or dark it may get is held (see `brightest`), so
/// every kind of word can be read on any picture.
enum Glow {
    typealias Parts = (red: Double, green: Double, blue: Double)

    static let width = 96, height = 54, grain = 8
    #if os(macOS)
    static let darkBase: Parts = (0.063, 0.059, 0.071)
    #else
    static let darkBase: Parts = (0.043, 0.039, 0.051)
    #endif
    static let lightBase: Parts = (0.961, 0.953, 0.945)
    /// The most and the least light (WCAG luminance) a dark and a light page may have.
    static let brightest = 0.030, dimmest = 0.66
    /// Below this much colour, a picture is as good as grey: the profile's colour stands in.
    static let leastColour = 0.05

    static func base(dark: Bool) -> Color {
        let base = dark ? darkBase : lightBase
        return Color(red: base.red, green: base.green, blue: base.blue)
    }

    /// `picture`'s light, or `tint`'s where there's no picture, or one with hardly any colour.
    static func make(_ picture: CGImage?, tint: Parts, dark: Bool) -> CGImage? {
        let row = width * 4
        var pixels = [UInt8](repeating: 128, count: row * height)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.noneSkipLast.rawValue
        if let picture {
            // Filled, as a card shows it.
            let scale = max(Double(width) / Double(picture.width), Double(height) / Double(picture.height))
            let size = CGSize(width: Double(picture.width) * scale, height: Double(picture.height) * scale)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row,
                                              space: space, bitmapInfo: info) else { return false }
                context.interpolationQuality = .medium
                context.draw(picture, in: CGRect(origin: CGPoint(x: (Double(width) - size.width) / 2, y: (Double(height) - size.height) / 2), size: size))
                return true
            }
            guard drawn else { return nil }
            // Three plain blurs are as good as a soft one.
            var other = pixels
            for _ in 0..<3 {
                pixels.withUnsafeMutableBytes { from in
                    other.withUnsafeMutableBytes { to in
                        var source = vImage_Buffer(data: from.baseAddress, height: UInt(height), width: UInt(width), rowBytes: row)
                        var result = vImage_Buffer(data: to.baseAddress, height: UInt(height), width: UInt(width), rowBytes: row)
                        vImageBoxConvolve_ARGB8888(&source, &result, nil, 0, 0, 19, 23, nil, vImage_Flags(kvImageEdgeExtend))
                    }
                }
                swap(&pixels, &other)
            }
        }
        var colour = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            colour += Double(max(pixels[i], pixels[i + 1], pixels[i + 2]) - min(pixels[i], pixels[i + 1], pixels[i + 2])) / 255
        }
        let isGrey = colour / Double(width * height) < leastColour
        let base = dark ? darkBase : lightBase
        var light = [Float](repeating: 0, count: width * height * 3)
        for line in 0..<height {
            // Full behind the top of the page, gone by its foot.
            let left = 1 - Double(line) / Double(height - 1), strength = left * left * (3 - 2 * left)
            for column in 0..<width {
                let i = (line * width + column) * 4
                var c: Parts = (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
                let y = 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue
                if isGrey {
                    // As light and dark as the picture is.
                    let k = dark ? 0.35 + 0.65 * y : 1
                    c = mix(base, (tint.red * k, tint.green * k, tint.blue * k), picture == nil ? 0.34 : 0.45)
                } else {
                    // Blurring greys colours: given back.
                    c = (clamp(y + (c.red - y) * 1.5), clamp(y + (c.green - y) * 1.5), clamp(y + (c.blue - y) * 1.5))
                }
                // (A light page is only tinted: whole yellow or green is too much of it. It takes a dark picture's
                // colour, not its darkness.)
                c = dark ? held(c) : lifted(mix(base, bright(c), 0.6))
                c = mix(base, c, strength)
                let at = (line * width + column) * 3
                light[at] = Float(c.red) * 255
                light[at + 1] = Float(c.green) * 255
                light[at + 2] = Float(c.blue) * 255
            }
        }
        return smooth(light, space: space, info: info)
    }

    /// Drawn larger, each step between two colours broken up by a grain too fine to see: a dark page has few
    /// steps to go through, and whole, they'd show as stripes on a big screen.
    private static func smooth(_ light: [Float], space: CGColorSpace, info: UInt32) -> CGImage? {
        let wide = width * grain, tall = height * grain
        var pixels = [UInt8](repeating: 255, count: wide * tall * 4)
        var seed: UInt32 = 0x9E37_79B9
        light.withUnsafeBufferPointer { light in
            pixels.withUnsafeMutableBufferPointer { pixels in
                for y in 0..<tall {
                    let v = min(max((Float(y) + 0.5) / Float(grain) - 0.5, 0), Float(height - 1)), top = Int(v), down = v - Float(top)
                    let above = top * width * 3, below = min(top + 1, height - 1) * width * 3
                    for x in 0..<wide {
                        let u = min(max((Float(x) + 0.5) / Float(grain) - 0.5, 0), Float(width - 1)), left = Int(u), across = u - Float(left)
                        let l = left * 3, r = min(left + 1, width - 1) * 3
                        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
                        let speck = Float(seed & 0xFFFF) / 65_536
                        for part in 0..<3 {
                            let a = light[above + l + part] * (1 - across) + light[above + r + part] * across
                            let b = light[below + l + part] * (1 - across) + light[below + r + part] * across
                            pixels[(y * wide + x) * 4 + part] = UInt8(min(a * (1 - down) + b * down + speck, 255))
                        }
                    }
                }
            }
        }
        guard let data = CFDataCreate(nil, pixels, pixels.count), let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: wide, height: tall, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wide * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: Colours

    static func luminance(_ c: Parts) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    private static func clamp(_ v: Double) -> Double { min(max(v, 0), 1) }
    private static func mix(_ a: Parts, _ b: Parts, _ much: Double) -> Parts {
        (a.red + (b.red - a.red) * much, a.green + (b.green - a.green) * much, a.blue + (b.blue - a.blue) * much)
    }

    private static func bright(_ c: Parts) -> Parts {
        let most = max(c.red, c.green, c.blue, 0.01), k = max(most, 0.92) / most
        // (Nearly black has no colour to speak of.)
        let part = min(most / 0.2, 1)
        return mix((0.92, 0.92, 0.92), (c.red * k, c.green * k, c.blue * k), part)
    }

    private static func held(_ c: Parts) -> Parts {
        let now = luminance(c)
        guard now > brightest else { return c }
        var k = pow(brightest / now, 1 / 2.4)
        while luminance((c.red * k, c.green * k, c.blue * k)) > brightest { k *= 0.97 }
        return (c.red * k, c.green * k, c.blue * k)
    }

    private static func lifted(_ c: Parts) -> Parts {
        var c = c
        while luminance(c) < dimmest { c = mix(c, (1, 1, 1), 0.06) }
        return c
    }
}

/// What lights a page: a video's picture, another picture on it, or a chosen cover. None: the profile's colour.
struct Light: Hashable, Sendable {
    /// Tried in order: a picture may not come in every size.
    var pictures: [URL] = []
    var cover: Data?
    /// A profile's colour, where it isn't the one showing.
    var tint: Int?

    static func video(_ id: String?) -> Light {
        Light(pictures: id.map { id in ["mqdefault", "hq720", "hqdefault"].compactMap { URL(string: "https://i.ytimg.com/vi/\(id)/\($0).jpg") } } ?? [])
    }
    /// A profile: its photo, or its colour.
    static func profile(_ photo: Data?, tint: Int) -> Light { Light(cover: photo, tint: tint) }
    static func picture(_ address: String?) -> Light { Light(pictures: address.flatMap(URL.init(string:)).map { [$0] } ?? []) }
    /// A playlist: its own cover, or its first video.
    static func list(cover: Data?, first: String?) -> Light { cover == nil ? video(first) : Light(cover: cover) }
}

/// Home's light: whichever video its big card shows. Apart from the page, which isn't redrawn as it changes.
@MainActor @Observable
final class HomeLamp { var videoId: String? }

/// Glows already made, and the making of new ones, off the main thread.
enum GlowStore {
    struct Key: Hashable, Sendable {
        let light: Light
        let tint: Int
        let dark: Bool
        fileprivate var name: NSString {
            let picture = light.cover.map { "\($0.count) \($0.hashValue)" } ?? light.pictures.first?.absoluteString ?? "none"
            return "\(picture)|\(tint)|\(dark)" as NSString
        }
    }

    private nonisolated(unsafe) static let made: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 4  // (1.3 MB each. A page's is made again in a few thousandths of a second.)
        return cache
    }()

    static func ready(_ key: Key) -> CGImage? { made.object(forKey: key.name) }

    /// The light of the page before, for the next to begin with: from one to the other, never through the dark.
    @MainActor private static var last: (glow: CGImage, dark: Bool)?
    @MainActor static func leftOn(dark: Bool) -> CGImage? { last.flatMap { $0.dark == dark ? $0.glow : nil } }
    @MainActor static func isOn(_ glow: CGImage, dark: Bool) { last = (glow, dark) }

    static func glow(_ key: Key) async -> CGImage? {
        if let ready = ready(key) { return ready }
        var picture: CGImage?
        // One that's here already (the card the page was opened from has drawn it) before asking for another.
        let pictures = key.light.pictures.filter(ImageCache.shared.isKept) + key.light.pictures.filter { !ImageCache.shared.isKept($0) }
        for url in pictures where picture == nil {
            picture = await ImageCache.shared.image(for: url, maxPixels: 160)
            if Task.isCancelled { return nil }
        }
        let found = picture, cover = key.light.cover, shade = Profiles.shades[key.tint]
        let glow = await Task.detached(priority: .userInitiated) {
            Glow.make(cover.flatMap(small) ?? found.map(ImageCache.shared.trimmed), tint: (shade.red, shade.green, shade.blue), dark: key.dark)
        }.value
        // (Without its picture yet, offline say, it's the profile's colour for now and made again next time.)
        if let glow, found != nil || key.light.pictures.isEmpty { made.setObject(glow, forKey: key.name) }
        return glow
    }

    private static func small(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160] as CFDictionary)
    }
}

/// The page's colour, with its light over the top. One light gives way to the next.
private struct Room: View {
    /// (Read here, not by the page: only this is drawn again as they change.)
    let light: () -> Light
    let isDown: () -> Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var plain
    @Environment(\.colorSchemeContrast) private var contrast
    /// The light showing, and the one it came after (under it until it's all the way up).
    @State private var over: CGImage?
    @State private var under: CGImage?
    @State private var isUp = false

    #if os(tvOS)
    private static let height: CGFloat = 1080
    #elseif os(macOS)
    private static let height: CGFloat = 820
    private static let beyond: CGFloat = 290, beyondHeight: CGFloat = 40
    #else
    private static let height: CGFloat = 680
    #endif

    private var isLit: Bool { !plain && contrast != .increased }
    private var key: GlowStore.Key { key(for: light()) }
    private func key(for light: Light) -> GlowStore.Key {
        GlowStore.Key(light: light, tint: light.tint.map { min($0, Profiles.shades.count - 1) } ?? ProfileState.shared.shownIndex, dark: scheme == .dark)
    }

    var body: some View {
        let key = key, isDown = isDown()
        ZStack(alignment: .top) {
            Glow.base(dark: scheme == .dark)
            if isLit {
                Group {
                    if let below = under ?? (over == nil ? GlowStore.ready(key) ?? GlowStore.leftOn(dark: key.dark) : nil) { shine(below) }
                    if let over { shine(over).opacity(isUp ? 1 : 0) }
                }
                .opacity(isDown ? 0.5 : 1)
                .animation(.easeInOut(duration: 0.9), value: isDown)
            }
        }
        #if os(macOS)
        // Past the window's edges, as the page slides along when the sidebar opens and closes.
        .padding(.horizontal, -Self.beyond)
        .padding(.top, -Self.beyondHeight)
        // (And down behind the mini player, whose room is taken off the page.)
        .padding(.bottom, -Self.beyondHeight - 120)
        #elseif os(iOS)
        // Under the tab bar as well.
        .padding(.bottom, -200)
        #endif
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: isLit ? key : nil) {
            guard isLit else { return }
            // One made already is there from the page's first frame.
            if over == nil, let ready = GlowStore.ready(key) {
                over = ready
                isUp = true
                GlowStore.isOn(ready, dark: key.dark)
                return
            }
            if over == nil { under = GlowStore.leftOn(dark: key.dark) }
            async let waiting: Void = standIn(for: key)
            if let next = await GlowStore.glow(key), !Task.isCancelled { show(next, dark: key.dark) }
            _ = await waiting
        }
    }

    /// The picture is slow to come: the profile's colour until it does, not a dark page.
    private func standIn(for key: GlowStore.Key) async {
        guard over == nil, under == nil, key.light != Light() else { return }
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled, over == nil else { return }
        if let plain = await GlowStore.glow(GlowStore.Key(light: Light(), tint: key.tint, dark: key.dark)), over == nil { show(plain, dark: key.dark) }
    }

    private func show(_ next: CGImage, dark: Bool) {
        guard next !== over else { return }
        GlowStore.isOn(next, dark: dark)
        under = isUp ? over : under
        over = next
        isUp = false
        withAnimation(.easeInOut(duration: 0.8)) { isUp = true }
    }

    private func shine(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(height: Self.height).frame(maxWidth: .infinity)
            #if os(macOS)
            .padding(.top, Self.beyondHeight)
            #endif
    }
}

extension View {
    /// The page's colour behind it, lit by something on it (or by the profile's colour). `isDown`: the lights are
    /// lower while a video plays.
    func houseLights(_ light: @autoclosure @escaping () -> Light = Light(), isDown: @autoclosure @escaping () -> Bool = false) -> some View {
        modifier(HouseLights(light: light, isDown: isDown))
    }
}

private struct HouseLights: ViewModifier {
    let light: () -> Light
    let isDown: () -> Bool
    @Environment(\.colorScheme) private var scheme
    #if os(tvOS)
    /// What the remote is on lights the page.
    @State private var lamp = RoomLamp()
    private var shining: () -> Light { { lamp.light ?? light() } }
    #else
    private var shining: () -> Light { light }
    #endif

    func body(content: Content) -> some View {
        content
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #else
            .environment(\.roomLamp, lamp)
            #endif
            // (A page with only a few words on it is as big as one with a list.)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Room(light: shining, isDown: isDown) }
            // (What's drawn in the page's own colour, over the page, follows it.)
            .backgroundStyle(Glow.base(dark: scheme == .dark))
    }
}
