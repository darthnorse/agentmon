import Foundation

/// The hub's origin: scheme, host and port, nothing else.
public struct HubAddress: Hashable, Sendable {
    public enum Problem: Error, Equatable {
        case invalid
        case insecure
    }

    public let url: URL

    public init(userInput: String, allowLocalHTTP: Bool) throws(Problem) {
        let text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = URLComponents(string: text.contains("://") ? text : "https://\(text)")
        guard let typed, let host = typed.encodedHost?.lowercased(), !host.isEmpty, !host.contains("%") else {
            throw .invalid
        }
        let scheme = typed.scheme?.lowercased()
        switch scheme {
        case "https": break
        case "http" where allowLocalHTTP && ["localhost", "127.0.0.1"].contains(host): break
        case "http": throw .insecure
        default: throw .invalid
        }

        var origin = URLComponents()
        origin.scheme = scheme
        origin.encodedHost = host
        origin.port = typed.port
        guard let url = origin.url else { throw .invalid }
        self.url = url
    }
}

extension HubAddress.Problem: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalid: "That is not a hub address."
        case .insecure: "The hub address must start with https."
        }
    }
}
