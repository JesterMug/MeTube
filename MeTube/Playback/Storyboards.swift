import CoreGraphics
import Foundation

/// Preview frames for scrubbing, cut out of YouTube's sprite sheets. Sheets load on demand (a few
/// at a time, the one under the playhead first) and are cached by `ImageCache`, so dragging along
/// the bar shows each frame as soon as its sheet is there.
@MainActor @Observable
final class StoryboardFrames {
    let storyboard: Storyboard
    /// Bumped when a sheet arrives, so views showing a frame redraw.
    private(set) var loaded = 0
    @ObservationIgnored private var requested: Set<Int> = []

    init(_ storyboard: Storyboard) { self.storyboard = storyboard }

    /// The preview frame near `seconds`, or nil until its sheet has arrived (a request is started).
    func frame(at seconds: Double, duration: Double) -> CGImage? {
        let index = storyboard.frameIndex(at: seconds, duration: duration)
        let sheet = index / storyboard.framesPerSheet
        guard let url = storyboard.sheetURL(sheet) else { return nil }
        let pixels = max(storyboard.width * storyboard.columns, storyboard.height * storyboard.rows)
        if let image = ImageCache.shared.cached(url, maxPixels: pixels) {
            return crop(image, index: index % storyboard.framesPerSheet)
        }
        if requested.insert(sheet).inserted {
            Task {
                let found = await ImageCache.shared.image(for: url, maxPixels: pixels)
                loaded += 1
                // (Asked for again if it's let go of to make room for other pictures.)
                guard found == nil else { requested.remove(sheet); return }
                // Didn't come: asked for again if it's still wanted in a few seconds.
                try? await Task.sleep(for: .seconds(3))
                requested.remove(sheet)
            }
        }
        return nil
    }

    private func crop(_ sheet: CGImage, index: Int) -> CGImage? {
        guard storyboard.columns > 0, storyboard.rows > 0 else { return nil }
        // The sheet may be downscaled when cached; cut in proportion to its real size.
        let cellWidth = CGFloat(sheet.width) / CGFloat(storyboard.columns)
        let cellHeight = CGFloat(sheet.height) / CGFloat(storyboard.rows)
        let column = index % storyboard.columns, row = index / storyboard.columns
        return sheet.cropping(to: CGRect(x: CGFloat(column) * cellWidth, y: CGFloat(row) * cellHeight,
                                         width: cellWidth, height: cellHeight).integral)
    }
}
