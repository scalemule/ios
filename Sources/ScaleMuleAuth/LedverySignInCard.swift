#if os(iOS)
import AuthenticationServices
import SwiftUI

/// A shared chooser for the application's enabled methods. The containing screen
/// owns its existing navigation, error handling, link challenge and verified session.
public struct LedverySignInCard: View {
    @Environment(\.colorScheme) private var scheme
    private let enabled: Set<LedveryMethod>
    private let rows: [LedveryMethod]
    private let last: LedveryMethod?
    private let busy: Bool
    private let contactIdentifier: String
    private let contact: (LedveryMethod) -> Void
    private let social: (LedveryUpstream) -> Void
    private let appleRequest: (ASAuthorizationAppleIDRequest) -> Void
    private let appleCompletion: (Result<ASAuthorization, Error>) -> Void

    /// Pass the registered subset for this app. The contact callback receives the
    /// initial tab. The social callback receives Facebook or Google for the system sheet.
    public init(
        enabled: Set<LedveryMethod>, preferences: LedverySignInPreferences,
        lastUsed: LedveryMethod? = nil, contactIdentifier: String = "continueWithContact",
        isSigningIn: Bool = false, onContact: @escaping (LedveryMethod) -> Void,
        onSocial: @escaping (LedveryUpstream) -> Void,
        onAppleRequest: @escaping (ASAuthorizationAppleIDRequest) -> Void,
        onAppleCompletion: @escaping (Result<ASAuthorization, Error>) -> Void
    ) {
        self.enabled = enabled
        let now = Date()
        var choices = preferences.choices(enabled: enabled, now: now)
        if let lastUsed, enabled.contains(lastUsed), lastUsed == .email || lastUsed == .phone,
           let index = choices.firstIndex(where: { $0 == .email || $0 == .phone }) {
            choices[index] = lastUsed
        }
        self.rows = choices
        self.last = lastUsed ?? preferences.lastUsed(now: now)
        self.contactIdentifier = contactIdentifier
        self.busy = isSigningIn
        self.contact = onContact
        self.social = onSocial
        self.appleRequest = onAppleRequest
        self.appleCompletion = onAppleCompletion
    }

    private var ink: Color {
        scheme == .dark ? .white : Color(red: 0.08, green: 0.14, blue: 0.25)
    }

    private var brand: Color {
        scheme == .dark ? .white : Color(red: 0.043, green: 0.204, blue: 0.467)
    }

    private var badge: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock").font(.caption.weight(.medium))
            Text("Secured by").font(.footnote.weight(.medium))
            Image("Ledvery-logo", bundle: .module)
                .resizable().scaledToFit().foregroundStyle(brand).frame(width: 91, height: 36)
        }
        .foregroundStyle(ink.opacity(0.82))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Secured by Ledvery")
        .accessibilityIdentifier("poweredByLedvery")
    }

    public var body: some View {
        VStack(spacing: 10) {
            badge
            if rows.isEmpty {
                Text("Sign-in options are unavailable. Please try again.")
                    .font(.callout).multilineTextAlignment(.center)
            }
            ForEach(rows, id: \.self) { method in
                row(method)
                    .accessibilityValue(last == method ? "Last used" : "")
                    .overlay(alignment: .topTrailing) {
                        if last == method {
                            Text("Last used").font(.caption2.weight(.semibold))
                                .padding(.vertical, 3).padding(.horizontal, 8)
                                .foregroundStyle(brand)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                                .overlay(Capsule().stroke(brand.opacity(0.2)))
                                .offset(x: -10, y: -9)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
            }
        }
        .disabled(busy)
        .padding(.horizontal, 14).padding(.top, 3).padding(.bottom, 16)
        .background(brand.opacity(scheme == .dark ? 0.065 : 0.045), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(brand.opacity(0.18)))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func row(_ method: LedveryMethod) -> some View {
        switch method {
        case .apple:
            SignInWithAppleButton(.continue, onRequest: appleRequest, onCompletion: appleCompletion)
                .signInWithAppleButtonStyle(scheme == .dark ? .white : .black)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("continueWithApple")
        case .facebook:
            choice("Continue with Facebook", icon: "Ledvery-facebook", identifier: "continueWithFacebook") {
                social(.facebook)
            }
        case .google:
            choice("Continue with Google", icon: "Ledvery-google", identifier: "continueWithGoogle") {
                social(.google)
            }
        case .email, .phone:
            let both = enabled.contains(.email) && enabled.contains(.phone)
            let label: LocalizedStringKey = both ? "Use phone or email" : (method == .phone ? "Use phone" : "Use email")
            choice(label, icon: nil, identifier: contactIdentifier) { contact(method) }
        }
    }

    private func choice(_ title: LocalizedStringKey, icon: String?, identifier: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon {
                    Image(icon, bundle: .module).resizable().scaledToFit()
                        .frame(width: 20, height: 20).accessibilityHidden(true)
                } else {
                    Image(systemName: "person.fill").accessibilityHidden(true)
                }
                Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(ink)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(brand.opacity(0.14)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }
}
#endif
