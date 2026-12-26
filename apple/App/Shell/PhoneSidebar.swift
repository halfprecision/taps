import SwiftUI
#if os(iOS)
import UIKit
#endif
import TapsCore

struct PhoneSidebar: View {
    let app: AppModel
    let session: SessionModel
    let width: CGFloat
    let externalOffset: CGFloat
    let isPhoneLayout: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(width: width, height: geometry.size.height)
                    .tapsGlass(.phoneSidebar, cornerRadius: 0)
                    .offset(x: externalOffset + dragOffset)
                SidebarContent(
                    app: app,
                    session: session,
                    showsSections: false,
                    showsMainRows: true,
                    showsShortcuts: false,
                    isMacLayout: false,
                    isPhoneLayout: isPhoneLayout,
                    topPadding: 24,
                    onNavigate: {
                        close()
                    }
                )
                .frame(width: width)
                .frame(height: geometry.size.height, alignment: .top)
                .offset(x: externalOffset + dragOffset)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                close()
            }
            .simultaneousGesture(dragGesture)
        }
        .onAppear {
            dismissKeyboard()
        }
        .onKeyPress(.escape) {
            close()
            return .handled
        }
        .accessibilityAction(.escape) {
            close()
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                if value.translation.width < 0 {
                    dragOffset = value.translation.width
                }
            }
            .onEnded { value in
                if value.translation.width < -width * 0.35
                    || value.predictedEndTranslation.width < -width * 0.5 {
                    close()
                } else {
                    withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private func close() {
        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
            dragOffset = 0
            app.navigation.isSidebarOpen = false
        }
    }

    private func dismissKeyboard() {
        #if os(iOS)
        _ = UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        #endif
    }
}
