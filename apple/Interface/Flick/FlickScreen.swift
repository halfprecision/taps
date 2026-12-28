import CoreGraphics
import Foundation
import SwiftUI
import TapsCore

struct FlickScreen: View {
    let workspace: Workspace

    @Environment(\.style) private var style
    @Environment(\.placeNavigation) private var placeNavigation
    @State private var preview = FlickPreview()
    @State private var squishToken = 0

    private var look: FlickLook {
        workspace.flick.look
    }

    var body: some View {
        ScreenFrame(
            title: "Flick",
            surface: placeNavigation.surface,
            leading: AnyView(leadingControl)
        ) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    previewSection
                    FlickChoiceSection(
                        title: "Colour",
                        options: colorOptions
                    )
                    FlickChoiceSection(
                        title: "Texture",
                        options: textureOptions
                    )
                    FlickChoiceSection(
                        title: "Ears",
                        options: earOptions
                    )
                    FlickChoiceSection(
                        title: "Mood",
                        options: moodOptions
                    )
                    FlickChoiceSection(
                        title: "Detail",
                        options: detailOptions
                    )
                    FlickChoiceSection(
                        title: "Preview a state",
                        options: previewOptions
                    )
                    TextAction(title: "Restore defaults") {
                        preview.clear()
                        workspace.flick.restoreDefaults()
                    }
                    .padding(.top, Spacing.lg)
                }
                .padding(.horizontal, GeometryTokens.textEdge)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.xl)
                .readingColumn()
            }
        }
        .onDisappear {
            preview.clear()
        }
    }

    @ViewBuilder
    private var leadingControl: some View {
        if placeNavigation.canPop {
            RoundAction(
                symbol: .back,
                label: "Back",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.pop()
            }
        } else if placeNavigation.presentation == .sheet {
            RoundAction(
                symbol: .close,
                label: "Close",
                surface: placeNavigation.actionSurface
            ) {
                placeNavigation.close()
            }
        }
    }

    private var previewSection: some View {
        VStack(spacing: Spacing.xs) {
            Button {
                squishToken += 1
            } label: {
                FlickView(
                    look: look,
                    state: preview.displayedState,
                    width: 200,
                    externalEvent: .squish,
                    externalEventToken: squishToken
                )
                .frame(width: 200, height: 200)
            }
            .buttonStyle(PlainFocusButtonStyle(shape: .row))
            .accessibilityLabel(
                "Flick preview, \(look.color.title), \(look.mood.title)"
            )
            .accessibilityHint("Tap to squish")
            if let note = preview.note {
                Text(note)
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.bottom, Spacing.xs)
    }

    private var colorOptions: [FlickChoiceItem] {
        FlickColor.allCases.map { color in
            FlickChoiceItem(
                id: "color-\(color.rawValue)",
                title: color.title,
                selected: look.color == color,
                swatch: color
            ) {
                workspace.flick.setColor(color)
            }
        }
    }

    private var textureOptions: [FlickChoiceItem] {
        FlickTexture.allCases.map { texture in
            FlickChoiceItem(
                id: "texture-\(texture.rawValue)",
                title: texture.title,
                selected: look.texture == texture,
                swatch: nil
            ) {
                workspace.flick.setTexture(texture)
            }
        }
    }

    private var earOptions: [FlickChoiceItem] {
        FlickEars.allCases.map { ears in
            FlickChoiceItem(
                id: "ears-\(ears.rawValue)",
                title: ears.title,
                selected: look.ears == ears,
                swatch: nil
            ) {
                workspace.flick.setEars(ears)
            }
        }
    }

    private var moodOptions: [FlickChoiceItem] {
        FlickMood.allCases.map { mood in
            FlickChoiceItem(
                id: "mood-\(mood.rawValue)",
                title: mood.title,
                selected: look.mood == mood,
                swatch: nil
            ) {
                workspace.flick.setMood(mood)
            }
        }
    }

    private var detailOptions: [FlickChoiceItem] {
        FlickDetail.allCases.map { detail in
            FlickChoiceItem(
                id: "detail-\(detail.rawValue)",
                title: detail.title,
                selected: look.detail == detail,
                swatch: nil
            ) {
                workspace.flick.setDetail(detail)
            }
        }
    }

    private var previewOptions: [FlickChoiceItem] {
        FlickPreview.buttonStates.map { state in
            let selected: Bool
            if state == .idle {
                selected = preview.state == nil
            } else {
                selected = preview.state == state
            }
            return FlickChoiceItem(
                id: "preview-\(state.rawValue)",
                title: state.title,
                selected: selected,
                swatch: nil
            ) {
                selectPreview(state)
            }
        }
    }

    private func selectPreview(_ state: FlickState) {
        preview.select(state)
    }
}

private struct FlickChoiceItem: Identifiable {
    let id: String
    let title: String
    let selected: Bool
    let swatch: FlickColor?
    let action: () -> Void
}

private struct FlickChoiceSection: View {
    let title: String
    let options: [FlickChoiceItem]

    @Environment(\.style) private var style
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 140), spacing: Spacing.xs)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GroupLabel(title: title)
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(options) { option in
                        choiceButton(option)
                    }
                }
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.xs) {
                    ForEach(options) { option in
                        choiceButton(option)
                    }
                }
            }
        }
    }

    private func choiceButton(_ option: FlickChoiceItem) -> some View {
        Button(action: option.action) {
            HStack(spacing: Spacing.xs) {
                if let swatch = option.swatch {
                    Circle()
                        .fill(
                            FlickPalette.bodyFill(
                                for: swatch,
                                scheme: style.scheme
                            ).color
                        )
                        .frame(width: 16, height: 16)
                        .overlay {
                            Circle()
                                .stroke(
                                    style.line.color,
                                    lineWidth: style.hairlineWidth
                                )
                        }
                        .accessibilityHidden(true)
                }
                Text(option.title)
                    .font(TypeStyle.body)
                    .foregroundStyle(style.ink.color)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: Spacing.xs)
                if option.selected {
                    Icon(
                        symbol: .selected,
                        size: GeometryTokens.rowIconSize,
                        scalesWithText: false
                    )
                    .foregroundStyle(style.ink.color)
                }
            }
            .padding(.horizontal, Spacing.xxs)
            .frame(
                maxWidth: .infinity,
                minHeight: GeometryTokens.minimumTouch,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainFocusButtonStyle(shape: .row))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(option.title)
        .accessibilityAddTraits(option.selected ? .isSelected : [])
    }
}
