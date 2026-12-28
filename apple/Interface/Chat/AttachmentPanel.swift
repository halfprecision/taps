import CoreGraphics
import SwiftUI
import TapsCore

struct LocalImageThumbnail: View {
    let data: Data
    let side: CGFloat
    var cornerRadius: CGFloat = Radius.row

    @Environment(\.style) private var style
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Group {
            if let image = AttachmentThumbnail.make(
                data: data,
                maxPixel: Int(max(1, side * max(1, displayScale)))
            ) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
            } else {
                ZStack {
                    style.selected.color
                    Icon(symbol: .photos, size: GeometryTokens.rowIconSize)
                        .foregroundStyle(style.quiet.color)
                }
                .frame(width: side, height: side)
            }
        }
        .clipShape(TokenShape(spec: ContinuousShapeSpec(radius: cornerRadius)))
        .accessibilityHidden(true)
    }
}

struct AttachmentPanel: View {
    let workspace: Workspace
    let model: ChatModel
    let onClose: () -> Void

    private enum Section: Equatable {
        case menu
        case photos
        case files
    }

    @Environment(\.style) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var section: Section = .menu

    private var samples: [LocalSample] {
        workspace.localSamples()
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            style.scrim.color
                .contentShape(Rectangle())
                .onTapGesture {
                    onClose()
                }
                .accessibilityHidden(true)
            panel
                .padding(.horizontal, Spacing.md)
                .padding(.bottom, Spacing.xs)
        }
        .onKeyPress(.escape) {
            if section == .menu {
                onClose()
            } else {
                section = .menu
            }
            return .handled
        }
        .accessibilityAction(.escape) {
            if section == .menu {
                onClose()
            } else {
                section = .menu
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch section {
            case .menu:
                menuContent
            case .photos:
                photosContent
            case .files:
                filesContent
            }
        }
        .padding(.vertical, Spacing.sm)
        .frame(maxWidth: 440, alignment: .leading)
        .background(style.group.color, in: TokenShape(spec: .card()))
        .overlay {
            if style.increasedContrast {
                TokenShape(spec: .card())
                    .stroke(style.line.color, lineWidth: style.hairlineWidth)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var menuContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: GeometryTokens.iconToText) {
                Icon(
                    symbol: .camera,
                    size: GeometryTokens.rowIconSize,
                    scalesWithText: false
                )
                .foregroundStyle(style.quiet.color)
                VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                    Text("Camera")
                        .font(TypeStyle.body)
                        .foregroundStyle(style.ink.color)
                    Text("Not in this demo")
                        .font(TypeStyle.second)
                        .foregroundStyle(style.quiet.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.md)
            .frame(minHeight: GeometryTokens.rowOneLine)
            .accessibilityElement(children: .combine)

            BrowseRow(action: { section = .photos }) {
                menuRowContent(symbol: .photos, title: "Photos")
            }
            BrowseRow(action: { section = .files }) {
                menuRowContent(symbol: .file, title: "Files")
            }
        }
    }

    private func menuRowContent(symbol: IconSymbol, title: String) -> some View {
        HStack(spacing: GeometryTokens.iconToText) {
            Icon(
                symbol: symbol,
                size: GeometryTokens.rowIconSize,
                scalesWithText: false
            )
            .foregroundStyle(style.quiet.color)
            Text(title)
                .font(TypeStyle.body)
                .foregroundStyle(style.ink.color)
            Spacer(minLength: Spacing.xs)
            Icon(
                symbol: .forward,
                size: GeometryTokens.arrowIcon,
                weight: .semibold,
                scalesWithText: false
            )
            .foregroundStyle(style.quiet.color)
        }
        .padding(.horizontal, Spacing.md)
    }

    private var photosContent: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            sectionHeader(title: "Sample photos")
            let photos = samples.filter { $0.kind == .photo }
            if photos.isEmpty {
                Text("No sample pictures here.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 96), spacing: Spacing.xs)],
                    alignment: .leading,
                    spacing: Spacing.sm
                ) {
                    ForEach(photos) { sample in
                        Button {
                            stage(sample)
                        } label: {
                            VStack(alignment: .leading, spacing: Spacing.xxs) {
                                LocalImageThumbnail(
                                    data: sample.draft.data,
                                    side: 96,
                                    cornerRadius: Radius.row
                                )
                                Text(sample.title)
                                    .font(TypeStyle.meta)
                                    .foregroundStyle(style.ink.color)
                                    .lineLimit(1)
                            }
                            .frame(width: 96, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressButtonStyle(style: style, reduceMotion: reduceMotion, ringShape: .card))
                        .accessibilityLabel(sample.title)
                        .accessibilityHint(sample.subtitle)
                    }
                }
                .padding(.horizontal, Spacing.md)
            }
        }
    }

    private var filesContent: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            sectionHeader(title: "Sample files")
            let files = samples.filter { $0.kind == .file }
            if files.isEmpty {
                Text("No sample files here.")
                    .font(TypeStyle.second)
                    .foregroundStyle(style.quiet.color)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
            } else {
                ForEach(files) { sample in
                    BrowseRow(action: { stage(sample) }) {
                        HStack(spacing: GeometryTokens.iconToText) {
                            Icon(
                                symbol: .file,
                                size: GeometryTokens.rowIconSize,
                                scalesWithText: false
                            )
                            .foregroundStyle(style.quiet.color)
                            VStack(alignment: .leading, spacing: GeometryTokens.titleToSecond) {
                                Text(sample.title)
                                    .font(TypeStyle.body)
                                    .foregroundStyle(style.ink.color)
                                Text(sample.subtitle)
                                    .font(TypeStyle.second)
                                    .foregroundStyle(style.quiet.color)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, Spacing.md)
                    }
                }
            }
        }
    }

    private func sectionHeader(title: String) -> some View {
        HStack {
            TextAction(title: "Back") {
                section = .menu
            }
            Spacer(minLength: Spacing.xs)
            Text(title)
                .font(TypeStyle.second)
                .foregroundStyle(style.quiet.color)
                .lineLimit(1)
            Spacer(minLength: Spacing.xs)
            Color.clear
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Spacing.xs)
    }

    private func stage(_ sample: LocalSample) {
        model.stage(.success(sample.draft))
        onClose()
    }
}
