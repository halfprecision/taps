import SwiftUI
import TapsCore

struct PhoneSidebar: View {
    let app: AppModel
    let session: SessionModel
    let width: CGFloat
    let externalOffset: CGFloat
    let isPhoneLayout: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Color.clear
                    .frame(width: width, height: geometry.size.height)
                    .tapsGlass(.phoneSidebar, cornerRadius: 0)
                    .offset(x: externalOffset)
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
                .offset(x: externalOffset)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                close()
            }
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

    private func close() {
        withAnimation(Motion.sheet.animation(reduceMotion: reduceMotion)) {
            app.navigation.isSidebarOpen = false
        }
    }
}
