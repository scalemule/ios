#if os(iOS)
import SwiftUI


@available(iOS 17, *)
public struct PostActionRail<Share: View>: View {
    let isVideo: Bool
    let isOwner: Bool
    let liked: Bool
    let likeCount: Int
    let commentCount: Int
    let authorName: String
    let deleteWarning: String
    let onLike: () -> Void
    let onComments: () -> Void
    let share: () -> Share
    let onShare: () -> Void
    let gift: (() -> Void)?
    let save: (() -> Void)?
    let hide: (() -> Void)?
    let delete: (() -> Void)?
    let report: (() -> Void)?
    let block: (() -> Void)?
    @State private var confirmDelete = false
    @State private var confirmBlock = false

    public init(isVideo: Bool, isOwner: Bool, liked: Bool, likeCount: Int, commentCount: Int, authorName: String,
                deleteWarning: String = "Confirm that you want to remove this post.",
                onLike: @escaping () -> Void, onComments: @escaping () -> Void,
                onShare: @escaping () -> Void = {}, gift: (() -> Void)? = nil, save: (() -> Void)? = nil,
                hide: (() -> Void)? = nil, delete: (() -> Void)? = nil, report: (() -> Void)? = nil,
                block: (() -> Void)? = nil, @ViewBuilder share: @escaping () -> Share) {
        self.isVideo = isVideo
        self.isOwner = isOwner
        self.liked = liked
        self.likeCount = likeCount
        self.commentCount = commentCount
        self.authorName = authorName
        self.deleteWarning = deleteWarning
        self.onLike = onLike
        self.onComments = onComments
        self.onShare = onShare
        self.share = share
        self.gift = gift
        self.save = save
        self.hide = isOwner ? hide : nil
        self.delete = isOwner ? delete : nil
        self.report = isOwner ? nil : report
        self.block = isOwner ? nil : block
    }

    public var body: some View {
        VStack(spacing: 22) {
            PostActionButton(icon: liked ? "heart.fill" : "heart",
                         tint: liked ? .red : .white,
                         count: likeCount,
                         label: liked ? "Unlike" : "Like") {
                onLike()
            }

            Button { onComments() } label: {
                VStack(spacing: 0) {
                    PostActionIcon(icon: "bubble.right", tint: .white)
                    let count = commentCount
                    if count > 0 {
                        Text(SocialDisplayTime.count(count))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .shadow(radius: 4)
                    }
                }
            }
            .accessibilityLabel("Comments")
            .accessibilityValue(commentCount > 0 ? "\(commentCount) comments" : "")
            .accessibilityIdentifier("commentsButton")

            if gift != nil {
                Button { gift?() } label: {
                    VStack(spacing: 0) {
                        PostActionIcon(icon: "gift", tint: .white)
                        Text("Gifts").font(.caption.weight(.semibold)).foregroundStyle(.white).shadow(radius: 4)
                    }
                }
                    .accessibilityLabel(isOwner ? "Browse gifts" : "Send a gift to \(authorName)")
                    .accessibilityIdentifier("sendGiftButton")
            }

            Group {
                share()
            }
            .simultaneousGesture(TapGesture().onEnded { onShare() })
            .accessibilityLabel("Share")

            if save != nil || hide != nil || delete != nil || report != nil || block != nil {
                Menu {
                    if let save {
                        Button(isVideo ? "Save video" : "Save to Photos", systemImage: "square.and.arrow.down", action: save)
                    }
                    PostManagementButtons(isOwner: isOwner, noun: isVideo ? "video" : "photo", author: authorName,
                                          hide: hide, delete: delete.map { _ in { confirmDelete = true } },
                                          report: report, block: block.map { _ in { confirmBlock = true } })
                } label: {
                    PostActionIcon(icon: "ellipsis")
                }
                .accessibilityLabel(isVideo ? "Video options" : "Photo options")
            }
        }
        .confirmationDialog(isVideo ? "Delete this video?" : "Delete this photo?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteWarning)
        }
        .confirmationDialog("Block \(authorName)?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { block?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You won't see their photos. You can unblock them in Settings.")
        }
    }

}

/// Server capabilities decide which callbacks are available. Apps supply the confirmation
/// and service operation, including whether deletion means moving a post to Trash.
@available(iOS 17, *)
public struct PostManagementButtons: View {
    let isOwner: Bool
    let noun: String
    let author: String
    let deleteTitle: String
    let hide: (() -> Void)?
    let delete: (() -> Void)?
    let report: (() -> Void)?
    let block: (() -> Void)?

    public init(isOwner: Bool, noun: String = "post", author: String = "creator", deleteTitle: String? = nil,
                hide: (() -> Void)? = nil, delete: (() -> Void)? = nil,
                report: (() -> Void)? = nil, block: (() -> Void)? = nil) {
        self.isOwner = isOwner
        self.noun = noun
        self.author = author
        self.deleteTitle = deleteTitle ?? "Delete \(noun)"
        self.hide = hide
        self.delete = delete
        self.report = report
        self.block = block
    }

    public var body: some View {
        if isOwner {
            if let hide { Button("Hide \(noun)", systemImage: "eye.slash", action: hide) }
            if let delete { Button(deleteTitle, systemImage: "trash", role: .destructive, action: delete) }
        } else {
            if let report { Button("Report \(noun)", systemImage: "flag", action: report) }
            if let block { Button("Block \(author)", systemImage: "hand.raised.slash", role: .destructive, action: block) }
        }
    }
}

public struct PostActionIcon: View {
    public init(icon: String, tint: Color = .white) {
        self.icon = icon
        self.tint = tint
    }

    let icon: String
    let tint: Color

    public var body: some View {
        Image(systemName: icon)
            .font(.title2)
            .foregroundColor(tint)
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.32), in: Circle())
    }
}

private struct PostActionButton: View {
    let icon: String
    let tint: Color
    let count: Int
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                PostActionIcon(icon: icon, tint: tint)
                if count > 0 {
                    Text("\(count)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                        .shadow(radius: 4)
                }
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(count > 0 ? "\(count) likes" : "")
    }
}
#endif
