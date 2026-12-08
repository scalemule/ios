#if os(iOS)
import SwiftUI


extension View {
    @ViewBuilder
    func screenMaterial<S: Shape>(in shape: S) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.thinMaterial, in: shape)
        }
        #else
        background(.thinMaterial, in: shape)
        #endif
    }
}
#endif
