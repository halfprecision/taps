import Foundation

struct MultipartBody: Sendable {
    let boundary: String
    let data: Data

    var contentType: String {
        "multipart/form-data; boundary=\(boundary)"
    }

    init(filename: String, mimeType: String, data fileData: Data, chatId: String?) {
        let boundary = "taps-\(UUID().uuidString)"
        var body = Data()
        if let chatId {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"chatId\"\r\n\r\n".utf8))
            body.append(Data(chatId.utf8))
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data(
            "Content-Disposition: form-data; name=\"file\"; filename=\"\(Self.escapeFilename(filename))\"\r\n".utf8
        ))
        body.append(Data("Content-Type: \(Self.safeMimeType(mimeType))\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        self.boundary = boundary
        self.data = body
    }

    static func escapeFilename(_ filename: String) -> String {
        // By scalar, because Swift treats CR LF as one character.
        var escaped = String.UnicodeScalarView()
        for scalar in filename.unicodeScalars {
            switch scalar {
            case "\"":
                escaped.append(contentsOf: "%22".unicodeScalars)
            case "\r":
                escaped.append(contentsOf: "%0D".unicodeScalars)
            case "\n":
                escaped.append(contentsOf: "%0A".unicodeScalars)
            default:
                escaped.append(scalar)
            }
        }
        return String(escaped)
    }

    static func safeMimeType(_ mimeType: String) -> String {
        guard !mimeType.isEmpty else {
            return "application/octet-stream"
        }
        for scalar in mimeType.unicodeScalars {
            let value = scalar.value
            let isLetter = (value >= 65 && value <= 90) || (value >= 97 && value <= 122)
            let isDigit = value >= 48 && value <= 57
            let isAllowedPunctuation = value == 47
                || value == 46
                || value == 43
                || value == 45
                || value == 59
                || value == 61
                || value == 32
            if !isLetter && !isDigit && !isAllowedPunctuation {
                return "application/octet-stream"
            }
        }
        return mimeType
    }
}
