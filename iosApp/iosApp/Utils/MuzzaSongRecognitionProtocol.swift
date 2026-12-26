import Foundation

struct MuzzaRecognizedSong: Identifiable, Equatable, Codable {
    let title: String
    let artist: String?
    let album: String?
    let artworkURL: String?
    let youtubeVideoID: String?
    let googleID: String?
    let clipOffsetMilliseconds: UInt64?
    let songOffsetMilliseconds: UInt64?
    let score: Float?
    var artists: [MuzzaArtistMetadata]? = nil
    var albumMetadata: MuzzaAlbumMetadata? = nil

    var id: String { youtubeVideoID ?? googleID ?? "\(title)|\(artist ?? "")" }
}

enum MuzzaRecognitionResult: Equatable {
    case matches([MuzzaRecognizedSong])
    case noMatch
}

enum MuzzaSongRecognitionError: LocalizedError {
    case invalidAudioFormat
    case unsupportedAudioCodec
    case invalidResponse
    case service(String)

    var errorDescription: String? {
        switch self {
        case .invalidAudioFormat:
            return NSLocalizedString("Could not prepare audio for recognition.", comment: "")
        case .unsupportedAudioCodec:
            return NSLocalizedString("This iPhone cannot encode audio for song recognition.", comment: "")
        case .invalidResponse:
            return NSLocalizedString("The song recognition service returned an invalid response.", comment: "")
        case .service(let message):
            return message
        }
    }
}

enum MuzzaSongRecognitionProtocol {
    static let endpoint = URL(
        string: "https://speechs3proto2-pa.googleapis.com/speech.s3.S3StubbyClientConnectorService/S3Bidi"
    )!
    private static let apiKey = ["AIza", "SyDbHU30I", "-v5OpOJm1-u", "ff09-NJbd6I8InU"].joined()
    private static let androidPackage = "com.google.android.googlequicksearchbox"
    private static let androidCertificate = "58E1C4133F7441EC3D2C270270A14802DA47BA0E"

    static func requestBody(oggPages: [Data], language: String, country: String) -> Data {
        var body = Data()
        appendFrame(messageHeader(language: language, country: country), to: &body)
        for page in oggPages {
            appendFrame(messageAudio(page), to: &body)
        }
        appendFrame(messageEndOfAudio(), to: &body)
        return body
    }

    static func configure(_ request: inout URLRequest, language: String) {
        request.httpMethod = "POST"
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("trailers", forHTTPHeaderField: "TE")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue(androidPackage, forHTTPHeaderField: "x-android-package")
        request.setValue(androidCertificate, forHTTPHeaderField: "x-android-cert")
        request.setValue(language, forHTTPHeaderField: "accept-language")
    }

    static func parseResponse(_ data: Data) throws -> MuzzaRecognitionResult {
        var offset = 0
        while offset < data.count {
            guard data.count - offset >= 5 else { throw MuzzaSongRecognitionError.invalidResponse }
            let compressed = data[offset]
            let length = data[offset + 1..<offset + 5].reduce(UInt32(0)) {
                ($0 << 8) | UInt32($1)
            }
            offset += 5
            guard length <= 16 * 1024 * 1024, Int(length) <= data.count - offset else {
                throw MuzzaSongRecognitionError.invalidResponse
            }
            guard compressed == 0 else { throw MuzzaSongRecognitionError.invalidResponse }
            let message = data.subdata(in: offset..<(offset + Int(length)))
            offset += Int(length)
            switch try parseMessage(message) {
            case .matches(let songs): return .matches(songs)
            case .noMatch: return .noMatch
            case nil: continue
            }
        }
        return .noMatch
    }

    private static func messageHeader(language: String, country: String) -> Data {
        var writer = ProtoWriter()
        writer.string(1, "sound-search")
        writer.int(2, 1)
        writer.message(293000) { locale in
            locale.message(3) { nested in
                nested.string(1, language)
                nested.int(2, 2)
            }
        }
        writer.message(293100) { audioFormat in
            audioFormat.float(2, 16000)
            audioFormat.int(3, 10)
            audioFormat.int(4, 1)
        }
        writer.message(35351945) { speech in
            speech.message(1) { context in
                context.int(2, 0)
                context.string(4, language)
                context.string(7, country)
                context.int(13, 3)
            }
            speech.message(2) { source in
                source.int(1, 1)
                source.int(2, 9)
            }
            speech.int(3, 0)
            speech.string(10, "")
        }
        return writer.data
    }

    private static func messageAudio(_ chunk: Data) -> Data {
        var writer = ProtoWriter()
        writer.message(293101) { $0.bytes(1, chunk) }
        return writer.data
    }

    private static func messageEndOfAudio() -> Data {
        var writer = ProtoWriter()
        writer.int(3, 1)
        return writer.data
    }

    private static func appendFrame(_ message: Data, to body: inout Data) {
        body.append(0)
        var length = UInt32(message.count).bigEndian
        withUnsafeBytes(of: &length) { body.append(contentsOf: $0) }
        body.append(message)
    }

    private enum ParsedMessage {
        case matches([MuzzaRecognizedSong])
        case noMatch
    }

    private static func parseMessage(_ data: Data) throws -> ParsedMessage? {
        let top = try ProtoReader(data)
        if let detail = top.bytes(6) {
            let fields = try ProtoReader(detail)
            let message = fields.bytes(4).flatMap { String(data: $0, encoding: .utf8) } ?? "error"
            throw MuzzaSongRecognitionError.service(message)
        }
        if let speech = top.bytes(35351945) {
            let speechFields = try ProtoReader(speech)
            if let resultBytes = speechFields.bytes(1) {
                let result = try ProtoReader(resultBytes)
                let songs = try result.allBytes(1).compactMap(parseSong)
                if !songs.isEmpty { return .matches(songs) }
                if result.int(2) == 1 { return .noMatch }
            }
        }
        if top.int(1) == 1 { return nil }
        return nil
    }

    private static func parseSong(_ data: Data) throws -> MuzzaRecognizedSong? {
        let song = try ProtoReader(data)
        guard let metadataData = song.bytes(3) else { return nil }
        let metadata = try ProtoReader(metadataData)
        func text(_ field: Int) -> String? {
            metadata.bytes(field).flatMap { String(data: $0, encoding: .utf8) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
        let clip = try song.bytes(7).map(ProtoReader.init)?.int(1)
        let position = try song.bytes(8).map(ProtoReader.init)?.int(1)
        let scoreBits = song.fixed32(1)
        let score = scoreBits.map { Float(bitPattern: $0) }
            .flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
        guard let title = text(2) else { return nil }
        return MuzzaRecognizedSong(
            title: title,
            artist: text(1),
            album: text(3),
            artworkURL: text(9),
            youtubeVideoID: text(22),
            googleID: text(21),
            clipOffsetMilliseconds: clip,
            songOffsetMilliseconds: position,
            score: score
        )
    }
}

private struct ProtoWriter {
    private(set) var data = Data()

    mutating func int(_ field: Int, _ value: UInt64) {
        varint(UInt64(field << 3))
        varint(value)
    }

    mutating func string(_ field: Int, _ value: String) {
        bytes(field, Data(value.utf8))
    }

    mutating func bytes(_ field: Int, _ value: Data) {
        varint(UInt64((field << 3) | 2))
        varint(UInt64(value.count))
        data.append(value)
    }

    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var nested = ProtoWriter()
        build(&nested)
        bytes(field, nested.data)
    }

    mutating func float(_ field: Int, _ value: Float) {
        varint(UInt64((field << 3) | 5))
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private mutating func varint(_ value: UInt64) {
        var remaining = value
        while remaining >= 0x80 {
            data.append(UInt8(remaining & 0x7f) | 0x80)
            remaining >>= 7
        }
        data.append(UInt8(remaining))
    }
}

private struct ProtoField {
    let number: Int
    let wireType: Int
    let value: UInt64
    let bytes: Data?
}

private struct ProtoReader {
    private let fields: [ProtoField]

    init(_ data: Data) throws {
        let bytes = Array(data)
        var offset = 0
        var parsed: [ProtoField] = []
        func readVarint() throws -> UInt64 {
            var value: UInt64 = 0
            var shift = 0
            while offset < bytes.count, shift < 70 {
                let byte = bytes[offset]
                offset += 1
                value |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            throw MuzzaSongRecognitionError.invalidResponse
        }
        while offset < bytes.count {
            let tag = try readVarint()
            let number = Int(tag >> 3)
            let wire = Int(tag & 7)
            guard number > 0 else { throw MuzzaSongRecognitionError.invalidResponse }
            switch wire {
            case 0:
                parsed.append(ProtoField(number: number, wireType: wire, value: try readVarint(), bytes: nil))
            case 1:
                guard bytes.count - offset >= 8 else { throw MuzzaSongRecognitionError.invalidResponse }
                var value: UInt64 = 0
                for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (8 * i) }
                offset += 8
                parsed.append(ProtoField(number: number, wireType: wire, value: value, bytes: nil))
            case 2:
                let length = try readVarint()
                guard length <= UInt64(bytes.count - offset) else {
                    throw MuzzaSongRecognitionError.invalidResponse
                }
                let value = Data(bytes[offset..<(offset + Int(length))])
                offset += Int(length)
                parsed.append(ProtoField(number: number, wireType: wire, value: 0, bytes: value))
            case 5:
                guard bytes.count - offset >= 4 else { throw MuzzaSongRecognitionError.invalidResponse }
                var value: UInt32 = 0
                for i in 0..<4 { value |= UInt32(bytes[offset + i]) << (8 * i) }
                offset += 4
                parsed.append(ProtoField(number: number, wireType: wire, value: UInt64(value), bytes: nil))
            default:
                throw MuzzaSongRecognitionError.invalidResponse
            }
        }
        fields = parsed
    }

    func int(_ number: Int) -> UInt64? {
        fields.first { $0.number == number && $0.wireType == 0 }?.value
    }

    func bytes(_ number: Int) -> Data? {
        fields.first { $0.number == number && $0.wireType == 2 }?.bytes
    }

    func allBytes(_ number: Int) -> [Data] {
        fields.filter { $0.number == number && $0.wireType == 2 }.compactMap(\.bytes)
    }

    func fixed32(_ number: Int) -> UInt32? {
        fields.first { $0.number == number && $0.wireType == 5 }.map { UInt32(truncatingIfNeeded: $0.value) }
    }
}

struct MuzzaOggOpusWriter {
    private var sequence: UInt32 = 0
    private var pending: [Data] = []
    private var pendingGranule: UInt64 = 0
    private let serial: UInt32
    private let packetsPerPage: Int

    init(serial: UInt32 = UInt32.random(in: 1...UInt32.max), packetsPerPage: Int = 10) {
        self.serial = serial
        self.packetsPerPage = packetsPerPage
    }

    mutating func headerPages() -> Data {
        var head = Data("OpusHead".utf8)
        head.append(contentsOf: [1, 1])
        head.append(contentsOf: leBytes(312, count: 2))
        head.append(contentsOf: leBytes(16_000, count: 4))
        head.append(contentsOf: leBytes(0, count: 2))
        head.append(0)
        var tags = Data("OpusTags".utf8)
        let vendor = Data("Muzza".utf8)
        tags.append(contentsOf: leBytes(UInt64(vendor.count), count: 4))
        tags.append(vendor)
        tags.append(contentsOf: leBytes(0, count: 4))
        return page([head], granule: 0, flags: 2) + page([tags], granule: 0, flags: 0)
    }

    mutating func writePacket(_ packet: Data, granulePosition: UInt64) throws -> [Data] {
        let segmentCount = pending.reduce(0) { $0 + $1.count / 255 + 1 } + packet.count / 255 + 1
        var pages: [Data] = []
        if segmentCount > 255, !pending.isEmpty { pages.append(flush(flags: 0)) }
        pending.append(packet)
        pendingGranule = granulePosition
        if pending.count >= packetsPerPage { pages.append(flush(flags: 0)) }
        return pages
    }

    mutating func finish() -> Data {
        if pending.isEmpty { return page([], granule: pendingGranule, flags: 4) }
        return flush(flags: 4)
    }

    private mutating func flush(flags: UInt8) -> Data {
        let result = page(pending, granule: pendingGranule, flags: flags)
        pending.removeAll(keepingCapacity: true)
        return result
    }

    private mutating func page(_ packets: [Data], granule: UInt64, flags: UInt8) -> Data {
        var lacing: [UInt8] = []
        for packet in packets {
            lacing.append(contentsOf: repeatElement(255, count: packet.count / 255))
            lacing.append(UInt8(packet.count % 255))
        }
        precondition(lacing.count <= 255)
        var page = Data("OggS".utf8)
        page.append(contentsOf: [0, flags])
        page.append(contentsOf: leBytes(granule, count: 8))
        page.append(contentsOf: leBytes(UInt64(serial), count: 4))
        page.append(contentsOf: leBytes(UInt64(sequence), count: 4))
        sequence &+= 1
        page.append(contentsOf: [0, 0, 0, 0, UInt8(lacing.count)])
        page.append(contentsOf: lacing)
        for packet in packets { page.append(packet) }
        let crc = oggCRC(page)
        for i in 0..<4 { page[22 + i] = UInt8((crc >> (8 * i)) & 0xff) }
        return page
    }

    private func leBytes(_ value: UInt64, count: Int) -> [UInt8] {
        (0..<count).map { UInt8((value >> (8 * $0)) & 0xff) }
    }

    private func oggCRC(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            crc ^= UInt32(byte) << 24
            for _ in 0..<8 {
                crc = (crc & 0x8000_0000) != 0 ? (crc << 1) ^ 0x04c11db7 : crc << 1
            }
        }
        return crc
    }
}
