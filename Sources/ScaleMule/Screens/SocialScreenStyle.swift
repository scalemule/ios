#if os(iOS)
import SwiftUI
import ScaleMuleProfiles

/// Appearance shared by the social screens. Override it on any SwiftUI subtree.
public struct SocialScreenStyle {
    public var accent: Color
    public var onAccent: Color
    public var link: Color
    public var avatar: ProfilePhotoEditorStyle.Shape
    public var reactions: [String]

    public init(accent: Color = .white, onAccent: Color = .black, link: Color? = nil,
                avatar: ProfilePhotoEditorStyle.Shape = .circle,
                reactions: [String] = ["❤️", "👍", "😂", "🎉"]) {
        self.accent = accent
        self.onAccent = onAccent
        self.link = link ?? accent
        self.avatar = avatar
        var seen = Set<String>()
        self.reactions = reactions.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

private struct SocialStyleKey: EnvironmentKey {
    static let defaultValue = SocialScreenStyle()
}

public extension EnvironmentValues {
    var socialScreenStyle: SocialScreenStyle {
        get { self[SocialStyleKey.self] }
        set { self[SocialStyleKey.self] = newValue }
    }
}

public extension View {
    func socialScreenStyle(_ style: SocialScreenStyle) -> some View {
        environment(\.socialScreenStyle, style).environment(\.profileAvatarShape, style.avatar)
    }
}
#endif
