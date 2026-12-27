import Foundation

public struct ConnectorEditDraft: Equatable, Sendable {
    private let original: Connector
    public var name: String
    public var address: String
    public var newKey: String
    public var removesKey: Bool

    public init(connector: Connector) {
        self.original = connector
        self.name = connector.name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.address = connector.url ?? ""
        self.newKey = ""
        self.removesKey = false
    }

    public var isStdio: Bool {
        original.transport == .stdio
    }

    public var headers: [ConnectorKeyPreview] {
        original.headers ?? []
    }

    public var keyHeader: ConnectorKeyPreview? {
        headers.first { $0.name.lowercased() == "authorization" }
    }

    public var keyPreview: String? {
        keyHeader?.preview
    }

    public var keyHeaderName: String {
        keyHeader?.name ?? ConnectorService.authorizationHeader
    }

    public var otherHeaders: [ConnectorKeyPreview] {
        headers.filter { $0.name.lowercased() != "authorization" }
    }

    public var hasSavedKey: Bool {
        keyHeader != nil
    }

    public var normalizedNewKey: String {
        ConnectorValidation.normalizedKey(newKey)
    }

    public func problem() -> String? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let nameProblem = ConnectorValidation.nameProblem(trimmedName) {
            return nameProblem
        }
        if isStdio {
            return nil
        }
        let trimmedAddress = ConnectorValidation.normalizedAddress(address)
        if let addressProblem = ConnectorValidation.addressProblem(trimmedAddress) {
            return addressProblem
        }
        let key = normalizedNewKey
        if !key.isEmpty && !ConnectorValidation.isPrintableASCII(key) {
            return "The key must contain only printable ASCII characters."
        }
        let originChanged = ConnectorValidation.origin(of: original.url ?? "")
            != ConnectorValidation.origin(of: trimmedAddress)
        if originChanged && !headers.isEmpty {
            if !otherHeaders.isEmpty {
                return "This connector has more headers. Remove it and add it again to change your server."
            }
            if hasSavedKey && !removesKey && key.isEmpty {
                return "Enter the key again when you change the server."
            }
        }
        return nil
    }

    public func patch() -> ConnectorPatch {
        var patch = ConnectorPatch()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalName = original.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName != originalName {
            patch.name = trimmedName
        }
        if isStdio {
            return patch
        }
        let trimmedAddress = ConnectorValidation.normalizedAddress(address)
        let originalAddress = original.url ?? ""
        if trimmedAddress != originalAddress {
            patch.url = trimmedAddress
        }
        let key = normalizedNewKey
        let originChanged = ConnectorValidation.origin(of: originalAddress)
            != ConnectorValidation.origin(of: trimmedAddress)
        if originChanged && !headers.isEmpty {
            var entries: [String: String?] = [:]
            for header in headers {
                if header.name.lowercased() == "authorization" {
                    if removesKey || key.isEmpty {
                        entries.updateValue(nil, forKey: header.name)
                    } else {
                        entries[header.name] = "Bearer \(key)"
                    }
                } else {
                    entries.updateValue(nil, forKey: header.name)
                }
            }
            patch.headers = .merge(entries)
        } else if removesKey {
            if hasSavedKey {
                patch.headers = .merge([keyHeaderName: nil])
            }
        } else if !key.isEmpty {
            patch.headers = .merge([keyHeaderName: "Bearer \(key)"])
        }
        return patch
    }
}
