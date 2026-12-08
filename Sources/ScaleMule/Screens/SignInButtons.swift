#if os(iOS)
import SwiftUI
import AuthenticationServices

public enum SignInProvider: String, CaseIterable { case email, phone, google, apple }

public struct SignInButtons<Footer: View>: View {
    @Environment(\.socialScreenStyle) private var style
    private let providers: Set<SignInProvider>
    private let signInIdentifier: String
    private let onLoginTapped: () -> Void
    private let onSignUpTapped: () -> Void
    private let onGoogleTapped: () -> Void
    private let onAppleRequest: (ASAuthorizationAppleIDRequest) -> Void
    private let onAppleCompletion: (Result<ASAuthorization, Error>) -> Void
    private let isSigningIn: Bool
    private let lastUsed: SignInProvider?
    private let errorMessage: String?
    private let footer: () -> Footer

    public init(providers: Set<SignInProvider> = Set(SignInProvider.allCases), lastUsed: SignInProvider? = nil, isSigningIn: Bool = false, errorMessage: String? = nil,
                signInIdentifier: String = "signIn", onLogin: @escaping () -> Void, onRegister: @escaping () -> Void, onGoogle: @escaping () -> Void,
                onAppleRequest: @escaping (ASAuthorizationAppleIDRequest) -> Void,
                onAppleCompletion: @escaping (Result<ASAuthorization, Error>) -> Void,
                @ViewBuilder footer: @escaping () -> Footer = { EmptyView() }) {
        self.providers = providers
        self.signInIdentifier = signInIdentifier
        self.lastUsed = lastUsed
        self.isSigningIn = isSigningIn
        self.errorMessage = errorMessage
        self.onLoginTapped = onLogin
        self.onSignUpTapped = onRegister
        self.onGoogleTapped = onGoogle
        self.onAppleRequest = onAppleRequest
        self.onAppleCompletion = onAppleCompletion
        self.footer = footer
    }

    public var body: some View {
        VStack(spacing: 12) {
            if providers.contains(.apple) {
                // Apple's own button (App Review), through Ledvery like Google.
                SignInWithAppleButton(.continue, onRequest: onAppleRequest, onCompletion: onAppleCompletion)
                    .signInWithAppleButtonStyle(.white)
                    .frame(height: 56)
                    .clipShape(Capsule())
                    .disabled(isSigningIn)
                    .accessibilityIdentifier("continueWithApple")
                    .lastUsedTag(lastUsed == .apple)
            }

            if providers.contains(.google) {
                // Google through Ledvery: one account across every ScaleMule app
                Button(action: onGoogleTapped) {
                    HStack(spacing: 10) {
                        if isSigningIn {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: Color(red: 0.26, green: 0.52, blue: 0.96)))
                        } else {
                            Image(systemName: "g.circle.fill")
                                .font(.title3)
                        }
                        Text("Continue with Google")
                            .font(.headline)
                    }
                    .foregroundColor(Color(red: 0.26, green: 0.52, blue: 0.96))
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(Color.white)
                    .cornerRadius(28)
                }
                .disabled(isSigningIn)
                .accessibilityIdentifier("continueWithGoogle")
                .lastUsedTag(lastUsed == .google)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
                    .accessibilityIdentifier("entryError")
            }

            if (providers.contains(.apple) || providers.contains(.google)) && (providers.contains(.email) || providers.contains(.phone)) {
                // Divider
                HStack {
                    Rectangle().fill(Color.white.opacity(0.3)).frame(height: 1)
                    Text("or").font(.subheadline).foregroundColor(.white.opacity(0.5)).padding(.horizontal, 12)
                    Rectangle().fill(Color.white.opacity(0.3)).frame(height: 1)
                }
                .padding(.vertical, 4)
            }

            if providers.contains(.email) || providers.contains(.phone) {
                // Create Account
                Button(action: onSignUpTapped) {
                    Text("Create Account")
                        .font(.headline)
                        .foregroundColor(style.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(style.accent)
                        .cornerRadius(28)
                }

                .disabled(isSigningIn)
                .accessibilityIdentifier("createAccount")

                // Sign In
                Button(action: onLoginTapped) {
                    Text("Sign In")
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.black.opacity(0.3))
                        .cornerRadius(28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 28)
                                .stroke(Color.white.opacity(0.9), lineWidth: 2)
                        )
                }
                .disabled(isSigningIn)
                .accessibilityIdentifier(signInIdentifier)
                .accessibilityHint("Sign in with your email address or phone number.")
                .lastUsedTag(lastUsed == .email || lastUsed == .phone)
            }
            footer()
        }
    }
}

private struct LastUsedTag: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if shown {
                    Text("Last used")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .fixedSize()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.black, in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.7), lineWidth: 1))
                        .offset(x: -14, y: -10)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(shown ? "Last used" : "")
    }
}

private extension View {
    func lastUsedTag(_ shown: Bool) -> some View { modifier(LastUsedTag(shown: shown)) }
}
#endif
