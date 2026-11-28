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
        let tar = try gunzip(archive)
        guard let bundle = file(named: "package/bundle/browser.js", inTar: tar) else { throw LibraryError.bundleMissing }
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

    /// gzip → raw DEFLATE (Apple's `.zlib` algorithm is headerless DEFLATE, RFC 1951).
    static func gunzip(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { throw LibraryError.notGzip }
        let flags = bytes[3]
        var pos = 10
        if flags & 0x04 != 0 {                                                               // FEXTRA
            guard pos + 1 < bytes.count else { throw LibraryError.notGzip }
            pos += 2 + Int(bytes[pos]) + Int(bytes[pos + 1]) << 8
        }
        if flags & 0x08 != 0 { while pos < bytes.count, bytes[pos] != 0 { pos += 1 }; pos += 1 }  // FNAME
        if flags & 0x10 != 0 { while pos < bytes.count, bytes[pos] != 0 { pos += 1 }; pos += 1 }  // FCOMMENT
        if flags & 0x02 != 0 { pos += 2 }                                                    // FHCRC
        // A header that runs past the data (a damaged or hostile archive) is an error, not a crash.
        guard pos <= bytes.count - 8 else { throw LibraryError.notGzip }
        let deflated = Data(bytes[pos..<(bytes.count - 8)])
        return try (deflated as NSData).decompressed(using: .zlib) as Data
    }

    /// Finds one file in a ustar archive (npm tarballs).
    static func file(named name: String, inTar tar: Data) -> Data? {
        let bytes = [UInt8](tar)
        var pos = 0
        func string(_ range: Range<Int>) -> String {
            String(decoding: bytes[range].prefix { $0 != 0 }, as: UTF8.self)
        }
        var longName: String?
        while pos + 512 <= bytes.count {
            let header = pos
            let rawName = string(header..<header + 100)
            if rawName.isEmpty { break }
            let sizeText = string(header + 124..<header + 136).trimmingCharacters(in: .whitespaces)
            let size = max(0, Int(sizeText, radix: 8) ?? 0)
            let type = bytes[header + 156]
            let prefix = string(header + 345..<header + 500)
            let dataStart = header + 512
            var path = longName ?? (prefix.isEmpty ? rawName : prefix + "/" + rawName)
            longName = nil
            if type == UInt8(ascii: "L") {  // GNU long name for the next entry
                longName = string(dataStart..<min(dataStart + size, bytes.count))
            } else if type == UInt8(ascii: "x"), let paxPath = paxValue("path", in: Data(bytes[dataStart..<min(dataStart + size, bytes.count)])) {
                longName = paxPath
            } else if path == name, type == 0 || type == UInt8(ascii: "0") {
                return Data(bytes[dataStart..<min(dataStart + size, bytes.count)])
            }
            path = ""
            pos = dataStart + (size + 511) / 512 * 512
        }
        return nil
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
