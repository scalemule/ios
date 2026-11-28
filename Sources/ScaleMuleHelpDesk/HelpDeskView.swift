import SwiftUI
import ScaleMuleCore

/// The app's colours for the help desk screen.
public struct HelpDeskStyle {
    /// The person's own messages, the send button and the cursor.
    public var accent: Color
    /// Text on top of `accent`.
    public var onAccent: Color
    public var background: Color
    /// Text on top of `background`.
    public var foreground: Color

    public init(accent: Color, onAccent: Color, background: Color = .black, foreground: Color = .white) {
        self.accent = accent
        self.onAccent = onAccent
        self.background = background
        self.foreground = foreground
    }
}

/// A conversation with the app's team: the person writes here, the team
/// answers in its CoralMeet inbox and the answer shows here. The screen is
/// the same in every app; an app gives it its colours, its team's name and,
/// in `extra`, any other way to reach the team (an email address, a web page).
///
/// The screen sets no navigation title: give it one where you present it.
public struct HelpDeskView<Extra: View>: View {
    @StateObject private var model: HelpDeskModel
    @FocusState private var writing: Bool
    private let teamName: String
    private let app: String
    private let style: HelpDeskStyle
    private let signedOutNote: String
    private let extra: Extra

    private static var bottom: String { "helpDeskBottom" }

    /// - Parameters:
    ///   - model: the conversation; see `HelpDeskModel`.
    ///   - teamName: who answers, as shown to the person: "Firehosy team".
    ///   - app: a short name for the app, such as `firehosy_ios`, passed to
    ///     the CoralMeet attribution.
    ///   - signedOutNote: what to say instead of the message box when nobody
    ///     is signed in. The default asks the person to sign in.
    ///   - extra: other ways to reach the team, shown under the conversation.
    public init(
        model: @autoclosure @escaping () -> HelpDeskModel,
        teamName: String,
        app: String,
        style: HelpDeskStyle,
        signedOutNote: String? = nil,
        @ViewBuilder extra: () -> Extra
    ) {
        _model = StateObject(wrappedValue: model())
        self.teamName = teamName
        self.app = app
        self.style = style
        self.signedOutNote = signedOutNote ?? "Sign in to write to the \(teamName) here."
        self.extra = extra()
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        if model.thread.isEmpty {
                            intro
                        } else {
                            ForEach(Array(model.thread.enumerated()), id: \.element.id) { index, message in
                                bubble(message, endsRun: index == model.thread.count - 1 || model.thread[index + 1].from != message.from)
                            }
                        }
                        if let problem = model.problem {
                            Label(problem, systemImage: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundColor(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 10)
                                .accessibilityIdentifier("supportProblem")
                        }
                        extra
                        PoweredByCoralMeet(app: app, color: style.foreground.opacity(0.55))
                            .padding(.vertical, 16)
                        Color.clear.frame(height: 1).id(Self.bottom)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.thread.count) { _ in
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
                }
            }
            // Writing here needs an account: the app's site checks who is asking.
            if model.signedIn { composer }
        }
        .background(style.background.ignoresSafeArea())
        .task { await model.watch() }
    }

    // MARK: - Pieces

    private var intro: some View {
        VStack(spacing: 10) {
            if model.isLoading {
                ProgressView().tint(style.foreground.opacity(0.6)).padding(.top, 48)
            } else {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 40))
                    .foregroundColor(style.accent)
                    .padding(.top, 36)
                    .accessibilityHidden(true)
                Text("How can we help?")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(style.foreground)
                    .accessibilityAddTraits(.isHeader)
                Text(model.signedIn ? "Write to the \(teamName). We answer here, usually within a day." : signedOutNote)
                    .font(.subheadline)
                    .foregroundColor(style.foreground.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier(model.signedIn ? "supportIntro" : "supportSignedOut")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.bottom, 28)
    }

    private func bubble(_ message: SupportDeskMessage, endsRun: Bool) -> some View {
        let mine = message.from == .you
        return VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
            Text(message.text)
                .font(.body)
                .foregroundColor(mine ? style.onAccent : style.foreground)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(mine ? style.accent : style.foreground.opacity(0.13), in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                .textSelection(.enabled)
                .accessibilityIdentifier(mine ? "supportMyMessage" : "supportTeamMessage")
            if endsRun {
                HStack(spacing: 4) {
                    if !mine { Text(teamName) }
                    if let date = message.sentAt { Text(date, style: .time) }
                }
                .font(.caption2)
                .foregroundColor(style.foreground.opacity(0.4))
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 56)
        .padding(.bottom, endsRun ? 10 : 3)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $model.draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($writing)
                .foregroundColor(style.foreground)
                .tint(style.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(style.foreground.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .accessibilityIdentifier("supportMessage")
            Button {
                Task { await model.send() }
            } label: {
                if model.isSending {
                    ProgressView().tint(style.accent).frame(width: 34, height: 34)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(model.canSend ? style.accent : style.foreground.opacity(0.25))
                }
            }
            .disabled(!model.canSend)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("supportSend")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(style.background)
    }
}

public extension HelpDeskView where Extra == EmptyView {
    /// The help desk with no other way to reach the team under it.
    init(model: @autoclosure @escaping () -> HelpDeskModel, teamName: String, app: String, style: HelpDeskStyle, signedOutNote: String? = nil) {
        self.init(model: model(), teamName: teamName, app: app, style: style, signedOutNote: signedOutNote) { EmptyView() }
    }
}

public extension HelpDeskModel {
    /// The conversation carried by `desk` (the app's own site).
    convenience init(desk: SupportDeskService, signedIn: Bool = true) {
        self.init(signedIn: signedIn, load: { await desk.messages() }, send: { await desk.send($0) })
    }
}
