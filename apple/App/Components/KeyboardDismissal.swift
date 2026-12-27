import SwiftUI
#if os(iOS)
import UIKit
#endif

@MainActor
func dismissKeyboard() {
    #if os(iOS)
    _ = UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil,
        from: nil,
        for: nil
    )
    #endif
}

extension View {
    @MainActor
    @ViewBuilder
    func dismissesKeyboard() -> some View {
        #if os(iOS)
        self
            .scrollDismissesKeyboard(.interactively)
            .gesture(TapGesture().onEnded { _ in dismissKeyboard() })
        #else
        self
        #endif
    }
}
