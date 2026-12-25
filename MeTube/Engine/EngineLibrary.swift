import Compression
import CryptoKit
import Foundation

/// Where the running youtubei.js comes from: the copy built into the app, or a newer release the app
/// downloaded from npm itself and verified (see `EngineUpdater`).
struct EngineLibrary: Equatable, Sendable {
    let version: String
    let url: URL
    let isBuiltIn: Bool
    /// From the Apple-hosted engine pack (see `EnginePack`).
    var isPack = false

    // MARK: Locations

    static var builtIn: EngineLibrary? {
        guard let url = bundledURL, let version = version(ofScriptAt: url) else { return nil }
        return EngineLibrary(version: version, url: url, isBuiltIn: true)
    }

    private static var bundledURL: URL? {
        if let url = Bundle.main.url(forResource: "youtubei", withExtension: "js") { return url }
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: "youtubei", withExtension: "js")
        #else
        return nil
        #endif
    }

    /// Downloaded releases live next to the library store (Caches on Apple TV, which re-downloads if purged).
    static var directory: URL {
        #if os(tvOS)
        let base = URL.cachesDirectory
        #else
        let base = URL.applicationSupportDirectory
        #endif
        return base.appending(path: "MeTube/Engine", directoryHint: .isDirectory)
    }

    static func downloadedURL(for version: String) -> URL { directory.appending(path: "youtubei-\(version).js") }

    /// The newest usable library: the engine pack's or a verified download, whichever is newer than
    /// the built-in copy (the pack's wins a tie: it was tested with the engine it came with).
    static func preferred(state: EngineUpdater.State) -> EngineLibrary? {
        let downloaded = preferredDownload(state: state)
        guard let pack = EnginePack.current?.library else { return downloaded }
        if let downloaded, isNewer(downloaded.version, than: pack.version) { return downloaded }
        return pack
    }

    private static func preferredDownload(state: EngineUpdater.State) -> EngineLibrary? {
        let builtIn = builtIn
        if let active = state.activeVersion, state.rejected[active] == nil,
           builtIn.map({ isNewer(active, than: $0.version) }) ?? true {
            let url = downloadedURL(for: active)
            if FileManager.default.fileExists(atPath: url.path) {
                return EngineLibrary(version: active, url: url, isBuiltIn: false)
            }
        }
        return builtIn
    }

    /// The first line of a converted script is `// youtubei.js <version>`.
    static func version(ofScriptAt url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url), let head = try? handle.read(upToCount: 64) else { return nil }
        let line = String(decoding: head, as: UTF8.self).split(separator: "\n").first ?? ""
        guard line.hasPrefix("// youtubei.js ") else { return nil }
        return String(line.dropFirst("// youtubei.js ".count))
    }

    // MARK: Versions

    /// Numeric comparison of dotted versions ("18.10.0" > "18.9.1"); pre-release suffixes are ignored.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: "-").first.map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: npm

    struct Release: Decodable {
        let version: String
        let dist: Dist
        struct Dist: Decodable {
            let tarball: URL
            let integrity: String
        }
    }

    enum LibraryError: LocalizedError {
        case integrity, notGzip, bundleMissing, exportsMissing
        var errorDescription: String? {
            switch self {
            case .integrity: "The download didn't match npm's checksum."
            case .notGzip: "The download wasn't a gzip archive."
            case .bundleMissing: "The release has no browser bundle."
            case .exportsMissing: "The browser bundle has an unexpected format."
            }
        }
    }

    /// `latest`, or a specific version.
    static func release(_ tag: String = "latest") async throws -> Release {
        guard let url = URL(string: "https://registry.npmjs.org/youtubei.js/")?.appending(path: tag) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, response) = try await PrivateNetwork.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// Downloads a release, checks npm's SHA-512 integrity, and returns its browser bundle as a classic script.
    static func download(_ release: Release) async throws -> String {
        let (archive, _) = try await PrivateNetwork.session.data(from: release.dist.tarball)
        let expected = release.dist.integrity
        guard expected.hasPrefix("sha512-"),
              Data(SHA512.hash(data: archive)).base64EncodedString() == expected.dropFirst("sha512-".count) else {
            throw LibraryError.integrity
        }
        guard let bundle = try file(named: "package/bundle/browser.js", in: archive) else { throw LibraryError.bundleMissing }
        return try classicScript(from: String(decoding: bundle, as: UTF8.self), version: release.version)
    }

    /// Same conversion as engine/scripts/make-lib.mjs: run the ES-module bundle inside a function and
    /// publish its exports on `globalThis.__youtubei`.
    static func classicScript(from source: String, version: String) throws -> String {
        guard let start = source.range(of: "\nexport {", options: .backwards),
              let end = source.range(of: "};", range: start.upperBound..<source.endIndex) else { throw LibraryError.exportsMissing }
        let entries = source[start.upperBound..<end.lowerBound]
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let props: [String] = entries.compactMap { entry in
            let parts = entry.components(separatedBy: " as ").map { $0.trimmingCharacters(in: .whitespaces) }
            let local = parts[0], exported = parts.count > 1 ? parts[1] : parts[0]
            return exported == "default" ? nil : "\"\(exported)\": \(local)"
        }
        guard props.contains(where: { $0.hasPrefix("\"Innertube\"") }) else { throw LibraryError.exportsMissing }
        let body = String(source[..<start.lowerBound]) + String(source[end.upperBound...])
            .replacingOccurrences(of: #"//# sourceMappingURL=.*"#, with: "", options: .regularExpression)
        return "// youtubei.js \(version)\n(function () {\n\(body)\nglobalThis.__youtubei = { \(props.joined(separator: ", ")), version: \"\(version)\" };\n})();\n"
    }

    // MARK: Archive helpers

    /// One file of a gzipped ustar archive (an npm release). It's read through a piece at a time and only as far as the file: whole,
    /// a release is ten times the size of the one file wanted. Nil when it isn't there, or is cut off.
    static func file(named name: String, in archive: Data) throws -> Data? {
        var at = try deflated(in: archive), end = archive.endIndex - 8
        if end < at { end = at }
        // (Apple's `.zlib` is headerless DEFLATE, RFC 1951: what's between gzip's header and its checksum.)
        let unpacked = try InputFilter(.decompress, using: .zlib) { count -> Data? in
            guard at < end else { return nil }
            let next = min(at + count, end)
            defer { at = next }
            return archive[at..<next]
        }
        /// The next `count` bytes, or as many as there are.
        func read(_ count: Int) throws -> [UInt8] {
            var bytes: [UInt8] = []
            while bytes.count < count, let piece = try unpacked.readData(ofLength: min(count - bytes.count, 65_536)), !piece.isEmpty { bytes.append(contentsOf: piece) }
            return bytes
        }
        func skip(_ count: Int) throws {
            var left = count
            while left > 0, let piece = try unpacked.readData(ofLength: min(left, 65_536)), !piece.isEmpty { left -= piece.count }
        }

        var longName: String?
        while true {
            let header = try read(512)
            guard header.count == 512 else { return nil }
            func string(_ range: Range<Int>) -> String { String(decoding: header[range].prefix { $0 != 0 }, as: UTF8.self) }
            let rawName = string(0..<100), prefix = string(345..<500), type = header[156]
            if rawName.isEmpty { return nil }
            let size = max(0, Int(string(124..<136).trimmingCharacters(in: .whitespaces), radix: 8) ?? 0)
            let padding = (512 - size % 512) % 512
            let path = longName ?? (prefix.isEmpty ? rawName : prefix + "/" + rawName)
            longName = nil
            if type == UInt8(ascii: "L") || type == UInt8(ascii: "x") {
                // The next one's name, too long for its own header: GNU's way, or pax's.
                let kept = min(size, 1 << 20), bytes = try read(kept)
                longName = type == UInt8(ascii: "L") ? String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self) : paxValue("path", in: Data(bytes))
                try skip(size - kept + padding)
            } else if path == name, type == 0 || type == UInt8(ascii: "0") {
                let bytes = try read(size)
                return bytes.count == size ? Data(bytes) : nil
            } else {
                try skip(size + padding)
            }
        }
    }

    /// Where the packed data starts: past gzip's header.
    private static func deflated(in archive: Data) throws -> Data.Index {
        let start = archive.startIndex, last = archive.endIndex
        guard archive.count > 18, archive[start] == 0x1f, archive[start + 1] == 0x8b, archive[start + 2] == 8 else { throw LibraryError.notGzip }
        let flags = archive[start + 3]
        var at = start + 10
        if flags & 0x04 != 0 {                                                         // FEXTRA
            guard at + 1 < last else { throw LibraryError.notGzip }
            at += 2 + Int(archive[at]) + Int(archive[at + 1]) << 8
        }
        if flags & 0x08 != 0 { while at < last, archive[at] != 0 { at += 1 }; at += 1 }  // FNAME
        if flags & 0x10 != 0 { while at < last, archive[at] != 0 { at += 1 }; at += 1 }  // FCOMMENT
        if flags & 0x02 != 0 { at += 2 }                                               // FHCRC
        // A header that runs past the data (a damaged or hostile archive) is an error, not a crash.
        guard at <= last - 8 else { throw LibraryError.notGzip }
        return at
    }

    private static func paxValue(_ key: String, in data: Data) -> String? {
        for record in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let space = record.firstIndex(of: " ") else { continue }
            let pair = record[record.index(after: space)...]
            if pair.hasPrefix(key + "=") { return String(pair.dropFirst(key.count + 1)) }
        }
        return nil
    }
}
