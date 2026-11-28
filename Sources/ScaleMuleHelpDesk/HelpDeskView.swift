import SwiftUI
import ScaleMuleCore

/// The app's colours for the help desk screen.
public struct HelpDeskStyle {
    /// The Send button, the person's own messages and the cursor.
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

/// Contact Support, the same in every app: a request form. The person
/// describes the problem in a large box and presses Send; the team answers in
/// its CoralMeet inbox and the answer shows on this screen, above the form.
/// Someone who is not signed in also types the address to answer.
///
/// An app gives the screen its colours, its team's name and, if it has one,
/// its support email address. Nothing else differs between apps: there is no
/// slot for an app's own content, so two apps cannot drift apart.
///
/// The screen sets no navigation title: give it one where you present it.
public struct HelpDeskView: View {
    @StateObject private var model: HelpDeskModel
    @FocusState private var focus: Field?
    private let teamName: String
    private let app: String
    private let style: HelpDeskStyle
    private let supportEmail: String?

    private enum Field { case email, message }
    private static var formAnchor: String { "helpDeskForm" }

    /// - Parameters:
    ///   - model: the conversation; see `HelpDeskModel`.
    ///   - teamName: who answers, as shown to the person: "Firehosy team".
    ///   - app: a short name for the app, such as `firehosy_ios`, passed to
    ///     the CoralMeet attribution.
    ///   - supportEmail: the team's email address, shown in one line under
    ///     the form as another way to write. Nil shows no such line.
    public init(
        model: @autoclosure @escaping () -> HelpDeskModel,
        teamName: String,
        app: String,
        style: HelpDeskStyle,
        supportEmail: String? = nil
    ) {
        _model = StateObject(wrappedValue: model())
        self.teamName = teamName
        self.app = app
        self.style = style
        self.supportEmail = supportEmail
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if model.isLoading {
                        ProgressView()
                            .tint(style.foreground.opacity(0.6))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else {
                        if model.thread.isEmpty {
                            heading
                        } else {
                            conversation
                        }
                        if model.canWrite {
                            form.id(Self.formAnchor)
                        }
                    }
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.thread.count) { _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.formAnchor, anchor: .bottom) }
            }
        }
        .background(style.background.ignoresSafeArea())
        .task { await model.watch() }
    }

    // MARK: - Pieces

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How can we help?")
                .font(.title2.weight(.bold))
                .foregroundColor(style.foreground)
                .accessibilityAddTraits(.isHeader)
            Text(headingSentence)
                .font(.body)
                .foregroundColor(style.foreground.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(model.canWrite ? "supportIntro" : "supportSignedOut")
        }
        .padding(.bottom, 22)
    }

    private var headingSentence: String {
        if model.signedIn { return "Tell the \(teamName) what happened. We answer here, usually within a day." }
        if model.asksForEmail { return "Tell the \(teamName) what happened. We answer by email, usually within a day." }
        return "Sign in to write to the \(teamName) here."
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Your messages")
                .font(.footnote.weight(.semibold))
                .foregroundColor(style.foreground.opacity(0.55))
                .padding(.bottom, 10)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(model.thread.enumerated()), id: \.element.id) { index, message in
                bubble(message, endsRun: index == model.thread.count - 1 || model.thread[index + 1].from != message.from)
            }
        }
        .padding(.bottom, 12)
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
                    Text(mine ? "You" : teamName)
                    if let date = message.sentAt { Text(date, style: .time) }
                }
                .font(.caption2)
                .foregroundColor(style.foreground.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(mine ? .leading : .trailing, 48)
        .padding(.bottom, endsRun ? 10 : 3)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.asksForEmail {
                label("Your email")
                emailField
                    .padding(.bottom, 16)
            }

            label(model.thread.isEmpty ? "Your message" : "Add a message")
            TextField("", text: $model.draft, prompt: Text("Describe the problem or question").foregroundColor(style.foreground.opacity(0.4)), axis: .vertical)
                .lineLimit(6...12)
                .focused($focus, equals: .message)
                .foregroundColor(style.foreground)
                .tint(style.accent)
                .padding(14)
                .background(style.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(style.foreground.opacity(focus == .message ? 0.45 : 0.18), lineWidth: 1))
                .accessibilityLabel(model.thread.isEmpty ? "Your message" : "Add a message")
                .accessibilityIdentifier("supportMessage")

            if model.draft.count > HelpDeskModel.maxLength - 200 {
                Text("\(model.draft.count) of \(HelpDeskModel.maxLength) characters")
                    .font(.caption)
                    .foregroundColor(model.draft.count > HelpDeskModel.maxLength ? .red : style.foreground.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 6)
            }

            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .accessibilityIdentifier("supportProblem")
            } else if let confirmation = model.confirmation {
                Label(confirmation, systemImage: "checkmark.circle.fill")
                    .font(.footnote)
                    .foregroundColor(style.foreground.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 12)
                    .accessibilityIdentifier("supportSent")
            }

            Button {
                focus = nil
                Task { await model.send() }
            } label: {
                ZStack {
                    if model.isSending {
                        ProgressView().tint(style.onAccent)
                    } else {
                        Text("Send")
                            .font(.headline)
                            .foregroundColor(model.canSend ? style.onAccent : style.foreground.opacity(0.45))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(model.canSend || model.isSending ? style.accent : style.foreground.opacity(0.14), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!model.canSend)
            .padding(.top, 16)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("supportSend")
        }
    }

    private var emailField: some View {
        TextField("", text: $model.replyEmail, prompt: Text(verbatim: "name@example.com").foregroundColor(style.foreground.opacity(0.4)))
            .focused($focus, equals: .email)
            .submitLabel(.next)
            .onSubmit { focus = .message }
            #if os(iOS)
            .keyboardType(.emailAddress)
            .textContentType(.emailAddress)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .foregroundColor(style.foreground)
            .tint(style.accent)
            .padding(14)
            .background(style.foreground.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(style.foreground.opacity(focus == .email ? 0.45 : 0.18), lineWidth: 1))
            .accessibilityLabel("Your email")
            .accessibilityIdentifier("supportReplyEmail")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundColor(style.foreground.opacity(0.55))
            .padding(.bottom, 8)
            .accessibilityHidden(true)
    }

    private var footer: some View {
        VStack(spacing: 14) {
            if let supportEmail, let mail = URL(string: "mailto:\(supportEmail)") {
                HStack(spacing: 4) {
                    Text("Or email")
                        .foregroundColor(style.foreground.opacity(0.55))
                    Link(destination: mail) { Text(verbatim: supportEmail) }
                        .foregroundColor(style.accent)
                        .accessibilityIdentifier("supportEmail")
                }
                .font(.footnote)
            }
            PoweredByCoralMeet(app: app, color: style.foreground.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 28)
    }
}

public extension HelpDeskModel {
    /// The conversation carried by `desk` (the app's own site). Signed out,
    /// the person writes as a guest and gives the address to answer.
    convenience init(desk: SupportDeskService, signedIn: Bool = true) {
        self.init(
            signedIn: signedIn,
            load: { await desk.messages() },
            send: { await desk.send($0) },
            sendAsGuest: { text, email in await desk.sendAsGuest(text, replyTo: email) }
        )
    }
}
