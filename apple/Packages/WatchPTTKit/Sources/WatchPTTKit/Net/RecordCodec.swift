import Foundation

/// Record framing of the HTTPS fallback transport (PROTOCOL 9.6):
/// `record = type(1) ‖ length(4, uint32 BE) ‖ body(length)`.
public enum RecordType: UInt8, Sendable {
    /// JSON control message (UTF-8).
    case json = 0x01
    /// Audio frame (PROTOCOL 9.4).
    case audio = 0x02
}

public struct Record: Equatable, Sendable {
    public var type: RecordType
    public var body: Data

    public init(type: RecordType, body: Data) {
        self.type = type
        self.body = body
    }

    public static let headerLength = 5

    /// Serialized record.
    public var encoded: Data {
        var out = Data(capacity: Self.headerLength + body.count)
        out.append(type.rawValue)
        let length = UInt32(body.count)
        out.append(UInt8(length >> 24))
        out.append(UInt8((length >> 16) & 0xff))
        out.append(UInt8((length >> 8) & 0xff))
        out.append(UInt8(length & 0xff))
        out.append(body)
        return out
    }

    /// Serializes a sequence of records (body of `POST …/up`).
    public static func encode(_ records: [Record]) -> Data {
        var out = Data()
        for record in records { out.append(record.encoded) }
        return out
    }

    /// A JSON control record for a client message.
    public static func control(_ message: ClientMessage) throws -> Record {
        Record(type: .json, body: try message.jsonData())
    }
}

/// Incremental parser for the streamed `GET …/down` response. Chunks may
/// split records at any byte.
public struct RecordStreamDecoder: Sendable {
    public enum DecodeError: Error, Equatable, Sendable {
        case unknownType(UInt8)
        case recordTooLarge(UInt32)
    }

    /// Upper bound for one record body (the server limits frames to 1500
    /// bytes and JSON messages are small).
    public let maxBodyLength: UInt32
    private var buffer = Data()

    public init(maxBodyLength: UInt32 = 65_536) {
        self.maxBodyLength = maxBodyLength
    }

    /// Bytes waiting for the rest of a record.
    public var pendingByteCount: Int { buffer.count }

    /// Feeds received bytes and returns every complete record.
    public mutating func feed(_ chunk: Data) throws -> [Record] {
        buffer.append(chunk)
        var records: [Record] = []
        var offset = buffer.startIndex
        while buffer.endIndex - offset >= Record.headerLength {
            let typeByte = buffer[offset]
            guard let type = RecordType(rawValue: typeByte) else { throw DecodeError.unknownType(typeByte) }
            let length = UInt32(buffer[offset + 1]) << 24
                | UInt32(buffer[offset + 2]) << 16
                | UInt32(buffer[offset + 3]) << 8
                | UInt32(buffer[offset + 4])
            guard length <= maxBodyLength else { throw DecodeError.recordTooLarge(length) }
            let bodyStart = offset + Record.headerLength
            let bodyEnd = bodyStart + Int(length)
            guard bodyEnd <= buffer.endIndex else { break }
            records.append(Record(type: type, body: Data(buffer[bodyStart..<bodyEnd])))
            offset = bodyEnd
        }
        if offset > buffer.startIndex {
            buffer = Data(buffer[offset...])
        }
        return records
    }

    /// Discards partial data (new `down` request).
    public mutating func reset() {
        buffer.removeAll()
    }
}
