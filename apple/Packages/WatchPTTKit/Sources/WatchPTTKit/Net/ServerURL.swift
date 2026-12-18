import Foundation

/// Server base URL handling.
public enum ServerURL {
    /// Placeholder default server (replace before a release).
    public static let defaultString = "https://ptt.example.com"

    /// Normalizes user input to a base URL:
    /// - adds `https://` when no scheme is given
    /// - accepts `https` everywhere and `http` only for loopback hosts
    ///   (the server requires TLS, PROTOCOL header)
    /// - removes a trailing slash, rejects query, fragment and credentials
    public static func normalize(_ input: String) -> URL? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        guard components.query == nil, components.fragment == nil,
              components.user == nil, components.password == nil
        else { return nil }
        switch scheme {
        case "https":
            break
        case "http":
            guard isLoopback(host) else { return nil }
        default:
            return nil
        }
        components.scheme = scheme
        components.host = host
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url
    }

    static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host == "[::1]" || host.hasPrefix("127.")
    }

    /// `base` + relative API path (e.g. `v1/me`), keeping a base path prefix.
    public static func endpoint(_ base: URL, _ path: String) -> URL {
        var url = base
        for component in path.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    /// The radio WebSocket URL `wss://<host>/v1/radio` (PROTOCOL 9).
    public static func webSocketURL(for base: URL) -> URL? {
        guard var components = URLComponents(url: endpoint(base, "v1/radio"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: return nil
        }
        return components.url
    }

    /// The display form of a base URL (scheme + host + path, no trailing slash).
    public static func display(_ url: URL) -> String {
        var s = url.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}
