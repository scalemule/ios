import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The CoralMeet mark, shipped with the SDK so it shows without a network
/// call. It is CoralMeet's own artwork
/// (cdn-public.scalemule.com/coralmeet/v1/coralmeet-mark.svg); do not recolour it.
public enum CoralMeetMark {
    static let fileURL = Bundle.module.url(forResource: "coralmeet-mark", withExtension: "png")

    /// Width divided by height of the mark.
    public static let aspectRatio: CGFloat = 178.0 / 194.0

    public static var image: Image? {
        guard let fileURL else { return nil }
        #if canImport(UIKit)
        return UIImage(contentsOfFile: fileURL.path).map { Image(uiImage: $0) }
        #elseif canImport(AppKit)
        return NSImage(contentsOf: fileURL).map { Image(nsImage: $0) }
        #else
        return nil
        #endif
    }
}

/// "Powered by CoralMeet", with the mark, as a link to coralmeet.com. Put it
/// under any screen whose conversations CoralMeet carries.
public struct PoweredByCoralMeet: View {
    private let app: String
    private let surface: String
    private let color: Color

    /// - Parameters:
    ///   - app: a short name for the app showing it, such as `firehosy_ios`.
    ///     It is sent to coralmeet.com as the campaign, so CoralMeet can see
    ///     where its visitors come from.
    ///   - surface: where in the app it is shown.
    ///   - color: the colour of the words; the mark keeps its own colours.
    public init(app: String, surface: String = "help_desk", color: Color = .secondary) {
        self.app = app
        self.surface = surface
        self.color = color
    }

    /// The address the attribution opens.
    public static func link(app: String, surface: String) -> URL {
        var parts = URLComponents(string: "https://www.coralmeet.com/")!
        parts.queryItems = [
            URLQueryItem(name: "utm_source", value: "powered_by"),
            URLQueryItem(name: "utm_medium", value: "ios_app"),
            URLQueryItem(name: "utm_campaign", value: app),
            URLQueryItem(name: "utm_content", value: surface),
        ]
        return parts.url ?? URL(string: "https://www.coralmeet.com/")!
    }

    public var body: some View {
        Link(destination: Self.link(app: app, surface: surface)) {
            HStack(spacing: 6) {
                if let mark = CoralMeetMark.image {
                    mark
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(CoralMeetMark.aspectRatio, contentMode: .fit)
                        .frame(height: 16)
                        .accessibilityHidden(true)
                }
                (Text("Powered by ") + Text("CoralMeet").fontWeight(.semibold))
                    .font(.caption)
                    .foregroundColor(color)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Powered by CoralMeet")
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("poweredByCoralMeet")
    }
}
