#if os(iOS)
import SwiftUI
import ScaleMuleCore
import ScaleMuleSocial
import ScaleMuleMediaPosts
import ScaleMuleProfiles

public enum SocialReportReason: String, CaseIterable, Identifiable {
    case illegal
    case child
    case sexual
    case violence
    case harassment
    case hate
    case privacy
    case spam
    case other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .illegal: return "Something illegal"
        case .child: return "Puts a child at risk"
        case .sexual: return "Nudity or sexual content"
        case .violence: return "Violence or gore"
        case .harassment: return "Bullying or harassment"
        case .hate: return "Hate or threats"
        case .privacy: return "Shows someone's private information"
        case .spam: return "Spam or junk"
        case .other: return "Something else"
        }
    }
}

@available(iOS 17, *)
public struct PostCommentsScreen<Route: Hashable>: View {
    @Environment(\.socialScreenStyle) private var style
    private let viewer: AuthUser?
    private let viewerName: String?
    private let route: (String, String) -> Route
    private let reportComment: (SocialComment, SocialReportReason) async -> String?

    public init(model: CommentsModel, post: MediaPost, viewer: AuthUser?, viewerName: String? = nil,
                profileRoute: @escaping (String, String) -> Route,
                report: @escaping (SocialComment, SocialReportReason) async -> String?) {
        self.model = model
        self.post = post
        self.viewer = viewer
        self.viewerName = viewerName ?? viewer?.fullName ?? viewer?.username
        self.route = profileRoute
        self.reportComment = report
    }
    @ObservedObject var model: CommentsModel
    let post: MediaPost

    @State private var draft = ""
    @State private var replyingTo: SocialComment?
    @State private var reporting: SocialComment?
    @State private var notice: String?
    @State private var justSent: String?
    @FocusState private var writing: Bool

    /// Answers sit under the comment they answer, oldest first.
    private var rows: [(comment: SocialComment, isReply: Bool)] {
        let ids = Set(model.comments.map(\.id))
        let replies = Dictionary(grouping: model.comments.filter { $0.parentCommentId.map(ids.contains) ?? false }) { $0.parentCommentId ?? "" }
        var list: [(SocialComment, Bool)] = []
        for comment in model.comments where !(comment.parentCommentId.map(ids.contains) ?? false) {
            list.append((comment, false))
            let answers = (replies[comment.id] ?? []).sorted { ($0.createdDate ?? .distantPast) < ($1.createdDate ?? .distantPast) }
            list.append(contentsOf: answers.map { ($0, true) })
        }
        return list
    }

    public var body: some View {
        VStack(spacing: 0) {
            if model.comments.isEmpty {
                Spacer()
                if !model.hasLoaded {
                    ProgressView().tint(.white)
                } else if let error = model.errorMessage {
                    VStack(spacing: 12) {
                        Text(error).foregroundColor(.white.opacity(0.7)).multilineTextAlignment(.center)
                        Button("Try again") { Task { await model.load() } }.tint(style.link)
                    }
                    .padding(24)
                } else {
                    VStack(spacing: 6) {
                        Text("No comments yet").font(.headline).foregroundColor(.white)
                        Text("Be the first to say something.").font(.subheadline).foregroundColor(.white.opacity(0.6))
                    }
                    .accessibilityIdentifier("noComments")
                }
                Spacer()
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            ForEach(rows, id: \.comment.id) { row in
                                commentRow(row.comment, isReply: row.isReply)
                                    .id(row.comment.id)
                                    .onAppear {
                                        if row.comment.id == model.comments.last?.id { Task { await model.loadMore() } }
                                    }
                            }
                            if model.isLoading { ProgressView().tint(.white).frame(maxWidth: .infinity) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    // Comments are listed oldest first: show the one just written.
                    .onChange(of: justSent) { _, id in
                        guard let id else { return }
                        withAnimation { scroll.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
            composer
        }
        .alert("Comment", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(notice ?? "") }
        .confirmationDialog("Why are you reporting this comment?", isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } }), titleVisibility: .visible) {
            ForEach(SocialReportReason.allCases) { reason in
                Button(reason.title) { report(reason) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func commentRow(_ comment: SocialComment, isReply: Bool) -> some View {
        let profile = model.people[comment.userId]
        let name = model.isMine(comment) ? (viewerName ?? "You") : (profile?.firstName ?? profile?.username ?? "Someone")
        let photo = model.isMine(comment) ? viewer?.avatarURL : profile?.avatarURL
        return HStack(alignment: .top, spacing: 10) {
            NavigationLink(value: route(comment.userId, name)) {
                ProfileAvatarView(url: photo, name: name, size: isReply ? 28 : 36, background: style.accent, foreground: style.onAccent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(name)'s profile")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(.footnote.weight(.semibold)).foregroundColor(.white.opacity(0.75))
                    if comment.userId == post.authorId {
                        Text("Author")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(style.onAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(style.accent, in: Capsule())
                    }
                    Text(SocialDisplayTime.ago(comment.createdDate)).font(.caption).foregroundColor(.white.opacity(0.45))
                }
                Text(comment.content)
                    .font(.body)
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button("Reply") {
                    // An answer to an answer joins the same thread.
                    replyingTo = isReply ? model.comments.first { $0.id == comment.parentCommentId } ?? comment : comment
                    writing = true
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(.white.opacity(0.6))
                .padding(.top, 1)
            }
            Spacer(minLength: 0)
            Menu {
                if model.canDelete(comment) {
                    Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.delete(comment) } }
                }
                if !model.isMine(comment) {
                    Button("Report", systemImage: "flag") { reporting = comment }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundColor(.white.opacity(0.5))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Comment options")
        }
        .padding(.leading, isReply ? 46 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("commentRow")
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let replyingTo {
                HStack {
                    Text("Replying to \(model.isMine(replyingTo) ? "yourself" : (model.people[replyingTo.userId]?.firstName ?? model.people[replyingTo.userId]?.username ?? "Someone"))")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.7))
                    Spacer()
                    Button { self.replyingTo = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundColor(.white.opacity(0.5))
                    }
                    .accessibilityLabel("Stop replying")
                }
            }
            if let error = model.errorMessage, !model.comments.isEmpty {
                Text(error).font(.caption).foregroundColor(.red).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Add a comment…", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($writing)
                    .foregroundColor(.white)
                    .tint(style.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityIdentifier("commentField")
                Button {
                    send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 34))
                        .foregroundColor(canSend ? style.accent : .white.opacity(0.25))
                }
                .disabled(!canSend)
                .accessibilityLabel("Post comment")
                .accessibilityIdentifier("sendComment")
            }
            if draft.count > CommentsModel.maxLength - 200 {
                Text("\(draft.count) / \(CommentsModel.maxLength)")
                    .font(.caption2)
                    .foregroundColor(draft.count > CommentsModel.maxLength ? .red : .white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.35))
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.count <= CommentsModel.maxLength && !model.isSending
    }

    private func send() {
        let text = draft, parent = replyingTo
        Task {
            let known = Set(model.comments.map(\.id))
            if await model.send(text, replyingTo: parent) {
                draft = ""
                replyingTo = nil
                justSent = model.comments.first { !known.contains($0.id) }?.id
            }
        }
    }

    private func report(_ reason: SocialReportReason) {
        guard let comment = reporting else { return }
        reporting = nil
        Task {
            if let error = await reportComment(comment, reason) {
                notice = error
            } else {
                model.hide(comment)
                notice = "Thanks. We'll review that comment."
            }
        }
    }
}
#endif
