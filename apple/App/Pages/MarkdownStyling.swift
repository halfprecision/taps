import Foundation
import SwiftUI
import TapsCore
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@MainActor
enum MarkdownColors {
    #if os(iOS)
    static var textPrimary: UIColor {
        UIColor(Palette.textPrimary.color)
    }

    static var textSecondary: UIColor {
        UIColor(Palette.textSecondary.color)
    }

    static var textHint: UIColor {
        UIColor(Palette.textHint.color)
    }

    static var action: UIColor {
        UIColor(Palette.action.color)
    }
    #elseif os(macOS)
    static var textPrimary: NSColor {
        NSColor(Palette.textPrimary.color)
    }

    static var textSecondary: NSColor {
        NSColor(Palette.textSecondary.color)
    }

    static var textHint: NSColor {
        NSColor(Palette.textHint.color)
    }

    static var action: NSColor {
        NSColor(Palette.action.color)
    }
    #endif
}

@MainActor
enum MarkdownFonts {
    #if os(iOS)
    static func body() -> UIFont {
        UIFont.preferredFont(forTextStyle: .body)
    }

    static func bold() -> UIFont {
        let base = body()
        let descriptor = base.fontDescriptor.withSymbolicTraits(.traitBold) ?? base.fontDescriptor
        return UIFont(descriptor: descriptor, size: 0)
    }

    static func italic() -> UIFont {
        let base = body()
        let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) ?? base.fontDescriptor
        return UIFont(descriptor: descriptor, size: 0)
    }

    static func code() -> UIFont {
        let base = UIFont.monospacedSystemFont(ofSize: 16, weight: .regular)
        return UIFontMetrics(forTextStyle: .callout).scaledFont(for: base)
    }

    static func heading() -> UIFont {
        let base = UIFont.systemFont(ofSize: 20, weight: .semibold)
        return UIFontMetrics(forTextStyle: .title3).scaledFont(for: base)
    }
    #elseif os(macOS)
    static func body() -> NSFont {
        NSFont.preferredFont(forTextStyle: .body)
    }

    static func bold() -> NSFont {
        NSFontManager.shared.convert(body(), toHaveTrait: .boldFontMask)
    }

    static func italic() -> NSFont {
        NSFontManager.shared.convert(body(), toHaveTrait: .italicFontMask)
    }

    static func code() -> NSFont {
        let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func heading() -> NSFont {
        let base = NSFont.preferredFont(forTextStyle: .title3)
        return NSFont.systemFont(ofSize: base.pointSize, weight: .semibold)
    }
    #endif
}

@MainActor
enum MarkdownStyler {
    static func baseAttributes() -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        return [
            .font: MarkdownFonts.body(),
            .foregroundColor: MarkdownColors.textPrimary,
            .paragraphStyle: paragraph,
        ]
    }

    static func apply(to storage: NSTextStorage, text: String) {
        let storageLength = storage.length
        guard storageLength > 0 else {
            return
        }
        let full = NSRange(location: 0, length: storageLength)
        let spans = MarkdownMarks.spans(in: text)
        let headingFont = MarkdownFonts.heading()
        let boldFont = MarkdownFonts.bold()
        let italicFont = MarkdownFonts.italic()
        let codeFont = MarkdownFonts.code()
        // A heading's span comes right before the spans inside it.
        var lastHeadingEnd = 0
        storage.beginEditing()
        storage.setAttributes(baseAttributes(), range: full)
        for span in spans {
            guard span.range.location >= 0,
                  span.range.location < storageLength else {
                continue
            }
            let length = min(span.range.length, storageLength - span.range.location)
            guard length > 0 else {
                continue
            }
            let range = NSRange(location: span.range.location, length: length)
            let inHeading = NSMaxRange(range) <= lastHeadingEnd
            switch span.kind {
            case .mark:
                storage.addAttribute(
                    .foregroundColor,
                    value: MarkdownColors.textHint,
                    range: range
                )
            case .heading:
                lastHeadingEnd = NSMaxRange(range)
                storage.addAttribute(
                    .font,
                    value: headingFont,
                    range: range
                )
                storage.addAttribute(
                    .foregroundColor,
                    value: MarkdownColors.textPrimary,
                    range: range
                )
            case .bold:
                storage.addAttribute(
                    .font,
                    value: inHeading ? headingFont : boldFont,
                    range: range
                )
            case .italic:
                storage.addAttribute(
                    .font,
                    value: inHeading ? headingFont : italicFont,
                    range: range
                )
            case .code, .codeBlock:
                storage.addAttribute(
                    .font,
                    value: codeFont,
                    range: range
                )
                storage.addAttribute(
                    .foregroundColor,
                    value: MarkdownColors.textPrimary,
                    range: range
                )
            case .quote:
                storage.addAttribute(
                    .foregroundColor,
                    value: MarkdownColors.textSecondary,
                    range: range
                )
            case .link:
                storage.addAttribute(
                    .foregroundColor,
                    value: MarkdownColors.action,
                    range: range
                )
                storage.addAttribute(
                    .underlineStyle,
                    value: NSUnderlineStyle.single.rawValue,
                    range: range
                )
            }
        }
        storage.endEditing()
    }
}
