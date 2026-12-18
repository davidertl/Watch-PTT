import Foundation
@testable import WatchPTTKit

enum TestSupport {
    /// Repository root, derived from this file's location
    /// (apple/Packages/WatchPTTKit/Tests/WatchPTTKitTests/TestSupport.swift).
    static var repositoryRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url
    }

    /// The binding audio frame test vectors (docs/test-vectors.json).
    static var testVectorsURL: URL {
        repositoryRoot.appendingPathComponent("docs").appendingPathComponent("test-vectors.json")
    }
}

extension Array where Element == UInt8 {
    init(hex: String) {
        precondition(hex.count % 2 == 0, "odd hex length")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = bytes
    }

    var hex: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

/// Parses JSON text into a comparable Foundation object.
func jsonObject(_ data: Data) -> NSDictionary {
    (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary ?? [:]
}

func jsonObject(_ text: String) -> NSDictionary {
    jsonObject(Data(text.utf8))
}

/// Records requests and returns canned responses.
final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [HTTPRequest] = []
    private var responses: [HTTPResponse] = []

    init(_ responses: [HTTPResponse] = []) {
        self.responses = responses
    }

    var requests: [HTTPRequest] {
        lock.lock()
        defer { lock.unlock() }
        return _requests
    }

    func enqueue(status: Int = 200, json: String, headers: [String: String] = [:]) {
        lock.lock()
        responses.append(HTTPResponse(status: status, headers: headers, body: Data(json.utf8)))
        lock.unlock()
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try next(request)
    }

    private func next(_ request: HTTPRequest) throws -> HTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        _requests.append(request)
        guard !responses.isEmpty else { throw APIError.transport("no canned response") }
        return responses.removeFirst()
    }
}
