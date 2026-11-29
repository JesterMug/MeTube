import Foundation

/// The AAC sound in an HLS audio segment, as a plain ADTS stream: the frames one after another, which
/// Core Audio reads as an `.aac` file. Segments are self-contained, so each is read on its own and the
/// results joined. YouTube's audio renditions are "packed audio" (an ID3 tag carrying the segment's
/// timestamp, then the ADTS frames as they are); an MPEG transport stream is read too, in case.
enum TransportStream {
    private static let packetSize = 188

    /// The ADTS audio in a segment; empty when there's none (or it's neither form).
    static func adtsAudio(in data: Data) -> Data {
        if data.starts(with: [0x49, 0x44, 0x33]) || data.starts(with: [0xFF]) { return packedAudio(data) }
        return transportStreamAudio(data)
    }

    /// Packed audio: any ID3 tags first (10 bytes, the size as four 7-bit bytes, 10 more with a
    /// footer), then ADTS frames.
    private static func packedAudio(_ data: Data) -> Data {
        var start = data.startIndex
        while data.count - (start - data.startIndex) >= 10, data[start] == 0x49, data[start + 1] == 0x44, data[start + 2] == 0x33 {
            let size = (Int(data[start + 6]) << 21) | (Int(data[start + 7]) << 14) | (Int(data[start + 8]) << 7) | Int(data[start + 9])
            start += 10 + size + (data[start + 5] & 0x10 != 0 ? 10 : 0)
        }
        guard start < data.endIndex, data[start] == 0xFF, start + 1 < data.endIndex, data[start + 1] & 0xF0 == 0xF0 else { return Data() }
        return data[start...]
    }

    private static func transportStreamAudio(_ data: Data) -> Data {
        guard data.count >= packetSize, data.first == 0x47 else { return Data() }
        var audio = Data()
        audio.reserveCapacity(data.count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var pmtPID: Int?
            var audioPID: Int?
            var offset = 0
            while offset + packetSize <= bytes.count {
                defer { offset += packetSize }
                guard bytes[offset] == 0x47 else { continue }
                let startsUnit = bytes[offset + 1] & 0x40 != 0
                let pid = Int(bytes[offset + 1] & 0x1F) << 8 | Int(bytes[offset + 2])
                let control = (bytes[offset + 3] >> 4) & 0x3
                guard control & 0x1 != 0 else { continue }  // no payload
                var start = offset + 4
                if control & 0x2 != 0 { start += 1 + Int(bytes[offset + 4]) }  // adaptation field
                let end = offset + packetSize
                guard start < end else { continue }

                if pid == 0, startsUnit {
                    // The program association table: where the program map table is.
                    let table = start + 1 + Int(bytes[start])
                    guard table + 12 <= end else { continue }
                    pmtPID = Int(bytes[table + 10] & 0x1F) << 8 | Int(bytes[table + 11])
                } else if pid == pmtPID, startsUnit, audioPID == nil {
                    // The program map table: the first ADTS AAC stream (type 0x0F).
                    let table = start + 1 + Int(bytes[start])
                    guard table + 12 <= end else { continue }
                    let sectionEnd = min(end, table + 3 + (Int(bytes[table + 1] & 0x0F) << 8 | Int(bytes[table + 2])) - 4)
                    var entry = table + 12 + (Int(bytes[table + 10] & 0x0F) << 8 | Int(bytes[table + 11]))
                    while entry + 5 <= sectionEnd {
                        let type = bytes[entry]
                        let streamPID = Int(bytes[entry + 1] & 0x1F) << 8 | Int(bytes[entry + 2])
                        if type == 0x0F { audioPID = streamPID; break }
                        entry += 5 + (Int(bytes[entry + 3] & 0x0F) << 8 | Int(bytes[entry + 4]))
                    }
                } else if pid == audioPID {
                    var payload = start
                    if startsUnit {
                        // A PES header first: 9 bytes and the optional fields it says it has.
                        guard payload + 9 <= end, bytes[payload] == 0, bytes[payload + 1] == 0, bytes[payload + 2] == 1 else { continue }
                        payload += 9 + Int(bytes[payload + 8])
                    }
                    if payload < end { audio.append(UnsafeBufferPointer(rebasing: bytes[payload..<end])) }
                }
            }
        }
        return audio
    }
}
