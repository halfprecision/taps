import Foundation

public enum ExportFilename: Sendable {
    public static func sanitized(
        title: String,
        extension fileExtension: String,
        fallback: String = "untitled",
        maxSlugLength: Int = 80
    ) -> String {
        let limit = max(1, maxSlugLength)
        var value = Self.slug(from: title, maxLength: limit)
        if value.isEmpty {
            value = Self.slug(from: fallback, maxLength: limit)
        }
        if value.isEmpty {
            value = Self.slug(from: "untitled", maxLength: limit)
        }
        if value.isEmpty {
            value = "untitled"
        }
        let ext = sanitizedExtension(fileExtension)
        return ext.isEmpty ? value : "\(value).\(ext)"
    }

    private static func slug(from text: String, maxLength: Int) -> String {
        // Replace NUL and other control characters before folding so Foundation's
        // string folding cannot truncate at an embedded NUL byte.
        var cleanedScalars = String.UnicodeScalarView()
        cleanedScalars.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                cleanedScalars.append(" ")
            } else {
                cleanedScalars.append(scalar)
            }
        }
        let trimmed = String(cleanedScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        let locale = Locale(identifier: "en_US_POSIX")
        let folded = trimmed
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: locale)
            .lowercased(with: locale)
        var scalars = String.UnicodeScalarView()
        var pendingSeparator = false
        for scalar in folded.unicodeScalars {
            if isASCIIAlphanumeric(scalar) {
                if pendingSeparator && !scalars.isEmpty {
                    scalars.append(contentsOf: "-".unicodeScalars)
                }
                pendingSeparator = false
                scalars.append(scalar)
            } else {
                pendingSeparator = true
            }
        }
        var result = String(scalars)
        if result.count > maxLength {
            result = String(result.prefix(maxLength))
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        return result
    }

    private static func sanitizedExtension(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix(".") {
            trimmed.removeFirst()
        }
        let locale = Locale(identifier: "en_US_POSIX")
        let lowered = trimmed.lowercased(with: locale)
        var scalars = String.UnicodeScalarView()
        for scalar in lowered.unicodeScalars where isASCIIAlphanumeric(scalar) {
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 97 && scalar.value <= 122)
    }
}
