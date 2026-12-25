import Foundation

/// KoTube's own pictures, drawn for it: covers for playlists, and pictures for profiles.
enum CoverArt: String, CaseIterable, Identifiable {
    case cover2, cover4, cover3, cover0, cover1
    case alps, dunes, ocean, aurora, forest, planet, reef, arches
    case vinyl, keys, pottery, chess, studio, concert, city

    var id: String { rawValue }

    var name: String {
        switch self {
        case .cover0: "Red Waves"
        case .cover1: "Green Waves"
        case .cover2: "Violet Waves"
        case .cover3: "Amber Waves"
        case .cover4: "Blue Waves"
        case .alps: "Fjord"
        case .dunes: "Dunes"
        case .ocean: "Open Sea"
        case .aurora: "Northern Lights"
        case .forest: "Fog"
        case .planet: "Rings"
        case .reef: "Whale"
        case .arches: "Arches"
        case .vinyl: "Record"
        case .keys: "Piano"
        case .pottery: "Pots"
        case .chess: "King"
        case .studio: "Glass"
        case .concert: "Lights"
        case .city: "Rain"
        }
    }

    static let groups: [(name: String, art: [CoverArt])] = [
        ("Waves", [.cover2, .cover4, .cover3, .cover0, .cover1]),
        ("Places", [.alps, .dunes, .ocean, .aurora, .forest, .planet, .reef, .arches]),
        ("Things", [.vinyl, .keys, .pottery, .chess, .studio, .concert, .city]),
    ]

    /// One of the waves, the same each time for the same name.
    static func wave(for name: String) -> CoverArt {
        let waves = groups[0].art
        return waves[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % waves.count]
    }

    var data: Data? { file.flatMap { try? Data(contentsOf: $0) } }

    var file: URL? { Bundle.main.url(forResource: "art-\(rawValue)", withExtension: "jpg") }
}
