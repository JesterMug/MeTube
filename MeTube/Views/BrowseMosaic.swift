#if !os(tvOS)
import SwiftUI

/// Tiles of different sizes packed into a grid with no gaps between them. Each says how many columns and rows it takes.
struct Mosaic: SwiftUI.Layout {
    var columns: Int
    var rowHeight: CGFloat
    var spacing: CGFloat

    struct Span: LayoutValueKey { static let defaultValue = (across: 1, down: 1) }

    private func places(_ subviews: Subviews) -> (frames: [(column: Int, row: Int, across: Int, down: Int)], rows: Int) {
        var taken = Set<Int>(), frames: [(Int, Int, Int, Int)] = [], rows = 0
        for view in subviews {
            let span = view[Span.self], across = min(span.across, columns)
            var cell = 0
            while true {
                let column = cell % columns, row = cell / columns
                var cells: [Int] = []
                for down in 0..<span.down { for over in 0..<across { cells.append((row + down) * columns + column + over) } }
                if column + across <= columns, taken.isDisjoint(with: cells) {
                    taken.formUnion(cells)
                    frames.append((column, row, across, span.down))
                    rows = max(rows, row + span.down)
                    break
                }
                cell += 1
            }
        }
        // (Nothing left empty at the end of a row: the tile before the gap takes it.)
        for index in frames.indices {
            while frames[index].0 + frames[index].2 < columns {
                let next = frames[index].0 + frames[index].2
                let gap = (0..<frames[index].3).map { (frames[index].1 + $0) * columns + next }
                guard taken.isDisjoint(with: gap) else { break }
                taken.formUnion(gap)
                frames[index].2 += 1
            }
        }
        return (frames, rows)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = CGFloat(places(subviews).rows)
        let height: CGFloat = rows * rowHeight + (rows - 1) * spacing
        return CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: max(0, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = (bounds.width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        for (view, at) in zip(subviews, places(subviews).frames) {
            let across = CGFloat(at.across), down = CGFloat(at.down)
            let width: CGFloat = column * across + spacing * (across - 1), height: CGFloat = rowHeight * down + spacing * (down - 1)
            let x: CGFloat = bounds.minX + CGFloat(at.column) * (column + spacing), y: CGFloat = bounds.minY + CGFloat(at.row) * (rowHeight + spacing)
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: width, height: height))
        }
    }
}

/// Browse's tiles: For You with the first few picks fanned out, and each topic as a picture of its own.
struct BrowseGrid: View {
    private let model = BrowseModel.shared
    @State private var width: CGFloat = 0
    /// With the text size, or a topic's name would be cut off.
    @ScaledMetric(relativeTo: .headline) private var textScale: CGFloat = 1

    /// The sizes the topics take in turn, so no two rows are alike.
    private static let wide: [(Int, Int)] = [(1, 1), (1, 1), (2, 1), (1, 2), (1, 1), (1, 1), (1, 1), (2, 1), (1, 1), (1, 1)]
    private static let narrow: [(Int, Int)] = [(1, 3), (1, 2), (1, 3), (1, 2), (1, 2), (1, 3), (1, 3), (1, 2), (1, 2), (1, 3)]

    var body: some View {
        let isWide = width >= 640
        Mosaic(columns: isWide ? (width >= 840 ? 4 : 3) : 2, rowHeight: (isWide ? 160 : 50) * min(max(1, textScale), 1.9), spacing: isWide ? 18 : 12) {
            ForEach(model.tiles.enumerated(), id: \.element.id) { place, tile in
                let isFirst = tile.destination == .forYou
                let shapes = isWide ? Self.wide : Self.narrow
                let shape = isFirst ? (2, isWide ? 2 : 3) : shapes[max(0, place - 1) % shapes.count]
                NavigationLink(value: Route.browse(tile.destination)) { BrowseTileView(tile: tile, isWide: isWide) }
                    .buttonStyle(.pressable)
                    .hoverLift()
                    .layoutValue(key: Mosaic.Span.self, value: (across: shape.0, down: shape.1))
            }
            if model.isFinding {
                FindingTopicsTile()
                    .layoutValue(key: Mosaic.Span.self, value: (across: 1, down: isWide ? 1 : 2))
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

struct BrowseTileView: View {
    let tile: BrowseModel.Tile
    let isWide: Bool
    private static let shape = RoundedRectangle(cornerRadius: Corner.panel, style: .continuous)

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if tile.destination == .forYou { forYou } else { topic }
        }
        .foregroundStyle(.white)
        .clipShape(Self.shape)
        .contentShape(Self.shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.title)
        .accessibilityAddTraits(.isButton)
    }

    private var topic: some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle().fill(tile.color.mix(with: .black, by: 0.22).gradient)
                .overlay {
                    if let artwork = tile.artwork {
                        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(artwork.id)/hq720.jpg"), maxPixels: 900,
                                    fallback: URL(string: thumbnailURL(for: artwork.id)), trimsBars: true) { Color.clear }
                            .scaledToFill()
                    }
                }
                .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.74), location: 1)], startPoint: .top, endPoint: .bottom) }
                .clipped()
            Text(tile.title)
                .font(isWide ? .title2.weight(.bold) : .headline)
                .lineLimit(2).minimumScaleFactor(0.75)
                .multilineTextAlignment(.leading)
                .shadow(color: .black.opacity(0.5), radius: 5, y: 1)
                .padding(16)
        }
    }

    private var forYou: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(red: 0.94, green: 0.34, blue: 0.29), Color(red: 0.56, green: 0.16, blue: 0.38), Color(red: 0.17, green: 0.09, blue: 0.31)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            PictureFan(videos: tile.fan, width: isWide ? 270 : 142)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.trailing, isWide ? 34 : 14).padding(.top, isWide ? 18 : 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(tile.title).font(isWide ? .largeTitle.weight(.bold) : .title2.weight(.bold)).tracking(-0.6)
                Text("New uploads picked by what you watch most").font(isWide ? .subheadline : .footnote).foregroundStyle(.white.opacity(0.88)).lineLimit(2)
            }
            .padding(isWide ? 22 : 16)
            .frame(maxWidth: isWide ? .infinity : 190, alignment: .leading)
        }
    }
}
#endif
