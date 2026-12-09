#if os(iOS)
import SwiftUI
import ScaleMuleCore

/// Embed in a signed-in host's NavigationStack. All rooms belong to that
/// host's application. Other publishers can link people to the owning app.
@MainActor
public struct CommunityDirectoryView: View {
    public let endpoint: URL
    public let app: ScaleMuleApp
    public let userId: String
    public let displayName: (String) -> String
    @State private var directory: CommunityDirectory?
    @State private var failed = false
    @State private var search = ""

    public init(endpoint: URL, app: ScaleMuleApp, userId: String, displayName: @escaping (String) -> String) {
        self.endpoint = endpoint
        self.app = app
        self.userId = userId
        self.displayName = displayName
    }

    public var body: some View {
        Group {
            if let directory {
                let rooms = directory.rooms
                let destinations = directory.destinations.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                let visible = rooms.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }
                List {
                    if visible.isEmpty && destinations.isEmpty {
                        Text(rooms.isEmpty && directory.destinations.isEmpty ? "No rooms are open yet." : "No matching rooms.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visible) { room in
                        NavigationLink(room.title) {
                            CommunityRoomView(room: room, app: app, userId: userId, displayName: displayName)
                                .id(userId + room.conversationId)
                        }
                    }
                    if !destinations.isEmpty {
                        Section("Other communities") {
                            ForEach(destinations) { destination in Link(destination.title, destination: destination.url) }
                        }
                    }
                }.searchable(text: $search, prompt: "Find a room")
            } else if failed {
                Button("Reload rooms") { Task { await load() } }
            } else { ProgressView("Loading rooms") }
        }.navigationTitle("Community rooms").task(id: endpoint) { await load() }.refreshable { await load() }
    }

    private func load() async {
        failed = false
        do {
            let result = try await CommunityDirectory.load(from: endpoint)
            try Task.checkCancellation()
            directory = result
        } catch {
            if !Task.isCancelled { directory = nil; failed = true }
        }
    }
}

/// An optional link to a public room hosted by a different application.
/// The owning website handles its own sign-in and membership.
@MainActor
public struct CommunityRoomWebLink<Label: View>: View {
    private let directory: URL
    private let slug: String
    private let label: () -> Label
    @State private var website: URL?

    public init(directory: URL, slug: String, @ViewBuilder label: @escaping () -> Label) {
        self.directory = directory
        self.slug = slug
        self.label = label
    }

    public var body: some View {
        Group {
            if let website { Link(destination: website, label: label) }
            else { Color.clear.frame(height: 0).accessibilityHidden(true) }
        }.task(id: directory.absoluteString + "#" + slug) {
            website = nil
            let catalog = try? await CommunityDirectory.load(from: directory)
            if !Task.isCancelled { website = catalog?.rooms.first { $0.slug == slug }?.webURL }
        }
    }
}
#endif
