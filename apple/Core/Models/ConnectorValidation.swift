import Foundation

enum ConnectorValidation {
    static func normalizedAddress(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedKey(_ text: String) -> String {
        var key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.lowercased().hasPrefix("bearer ") {
            key = String(key.dropFirst("bearer ".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return key
    }

    static func isPrintableASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x20 && scalar.value <= 0x7E
        }
    }

    static func addressProblem(_ text: String) -> String? {
        let trimmed = normalizedAddress(text)
        guard !trimmed.isEmpty else {
            return "Enter the address."
        }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            let lowered = trimmed.lowercased()
            if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") {
                return "Enter an address with a host."
            }
            return "Enter an http or https address."
        }
        guard let host = components.host,
              !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }) else {
            return "Enter an address with a host."
        }
        if components.user != nil || components.password != nil {
            return "Remove the user name and password from the address."
        }
        if trimmed.contains("?") || trimmed.contains("#")
            || components.query != nil || components.fragment != nil {
            return "Remove the query or fragment from the address."
        }
        return nil
    }

    static func keyProblem(_ text: String, required: Bool) -> String? {
        let key = normalizedKey(text)
        if key.isEmpty {
            return required ? "Enter the key." : nil
        }
        if !isPrintableASCII(key) {
            return "The key must contain only printable ASCII characters."
        }
        return nil
    }

    static func nameProblem(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Enter a name."
        }
        if trimmed.count > 100 {
            return "Keep the name to 100 characters or fewer."
        }
        return nil
    }

    static func host(of address: String) -> String? {
        let trimmed = normalizedAddress(address)
        guard let host = URLComponents(string: trimmed)?.host,
              !host.isEmpty else {
            return nil
        }
        return host.lowercased()
    }

    static func origin(of address: String) -> String? {
        let trimmed = normalizedAddress(address)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }
}
