#if os(iOS)
import SwiftUI

/// Optional, local feedback. Selection is never sent as a click, impression or tracking signal.
public struct TapCactusRelevancePicker: View {
    @Binding private var selection: Int?
    public init(selection: Binding<Int?>) { _selection = selection }

    public var body: some View {
        VStack(spacing: 8) {
            ForEach(1...5, id: \.self) { n in
                Button {
                    selection = selection == n ? nil : n
                } label: {
                    HStack {
                        Text(["Not at all", "A little", "Moderately", "Very", "Extremely"][n-1])
                        Spacer()
                        Image(systemName: selection == n ? "checkmark.circle.fill" : "circle")
                    }.padding(.horizontal, 14).frame(minHeight: 48)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityAddTraits(selection == n ? .isSelected : [])
            }
        }
    }
}
#endif
