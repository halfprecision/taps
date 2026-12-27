import Foundation

public enum ChatExporter: Sendable {
    public static func markdown(
        title: String,
        messages: [Message]
    ) -> String {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmedTitle.isEmpty ? "Untitled chat" : trimmedTitle

        var byID: [String: Message] = [:]
        for message in messages {
            byID[message.id] = message
        }
        let ordered = byID.values.sorted { lhs, rhs in
            if lhs.seq != rhs.seq {
                return lhs.seq < rhs.seq
            }
            return lhs.id < rhs.id
        }

        var messageBlocks: [String] = []
        for message in ordered {
            let sections = visibleSections(for: message)
            guard !sections.isEmpty else {
                continue
            }
            let roleHeading: String
            switch message.role {
            case .user:
                roleHeading = "## User"
            case .assistant:
                roleHeading = "## Assistant"
            }
            messageBlocks.append(roleHeading + "\n\n" + sections.joined(separator: "\n\n"))
        }

        guard !messageBlocks.isEmpty else {
            return "# \(displayTitle)\n"
        }
        return "# \(displayTitle)\n\n"
            + messageBlocks.joined(separator: "\n\n")
            + "\n"
    }

    public static func markdownFile(
        title: String,
        messages: [Message]
    ) -> ExportedFile {
        let text = markdown(title: title, messages: messages)
        return ExportedFile(
            filename: ExportFilename.sanitized(title: title, extension: "md", fallback: "chat"),
            data: Data(text.utf8),
            contentTypeIdentifier: PageExporter.markdownUTI
        )
    }

    private static func visibleSections(for message: Message) -> [String] {
        var textParts: [String] = []
        var attachmentLines: [String] = []
        var approvalLines: [String] = []

        for block in message.blocks {
            switch block {
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    textParts.append(trimmed)
                }
            case .image(let reference):
                attachmentLines.append(attachmentLine(
                    kind: "Image",
                    reference: reference
                ))
            case .file(let reference):
                attachmentLines.append(attachmentLine(
                    kind: "File",
                    reference: reference
                ))
            case .approval(_, let title, let state, _, let outcome, let choice):
                let name = sanitizeText(title, fallback: "Approval")
                var statusParts: [String] = []
                if let outcome {
                    statusParts.append(sanitizeText(outcome, fallback: state.rawValue))
                } else {
                    statusParts.append(state.rawValue)
                }
                if let choice {
                    let cleanedChoice = sanitizeText(choice, fallback: "")
                    if !cleanedChoice.isEmpty {
                        statusParts.append(cleanedChoice)
                    }
                }
                approvalLines.append(
                    "> Approval: \(name) (\(statusParts.joined(separator: ", ")))"
                )
            case .toolCall, .toolResult, .status, .unknown:
                continue
            }
        }

        var sections: [String] = []
        if !textParts.isEmpty {
            sections.append(textParts.joined(separator: "\n\n"))
        }
        sections.append(contentsOf: attachmentLines)
        sections.append(contentsOf: approvalLines)
        return sections
    }

    private static func attachmentLine(
        kind: String,
        reference: AttachmentReference
    ) -> String {
        let name = sanitizeText(reference.filename, fallback: "attachment")
        if reference.sizeBytes > 0 {
            return "- [\(kind): \(name) (\(formatSize(reference.sizeBytes)))]"
        }
        return "- [\(kind): \(name)]"
    }

    private static func sanitizeText(_ text: String, fallback: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.value == 0x0A || scalar.value == 0x0D || scalar.value == 0x7F {
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                continue
            }
            scalars.append(scalar)
        }
        let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func formatSize(_ bytes: Int) -> String {
        guard bytes > 0 else {
            return ""
        }
        if bytes < 1024 {
            return "\(bytes) B"
        }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1024.0
        var unitIndex = 0
        while value >= 1024, unitIndex < units.count - 1 {
            value /= 1024.0
            unitIndex += 1
        }
        let tenths = Int((value * 10).rounded())
        let unit = units[unitIndex]
        if tenths % 10 == 0 {
            return "\(tenths / 10) \(unit)"
        }
        return "\(tenths / 10).\(tenths % 10) \(unit)"
    }
}
