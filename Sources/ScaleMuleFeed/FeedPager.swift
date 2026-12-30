#if canImport(UIKit)
import SwiftUI
import UIKit

/// Priority order within a fixed preparation budget. Media feeds warm the two adjacent
/// pages first, giving the user's direction of travel the first slot at each distance.
public enum FeedLookahead: Sendable {
    case forwardOnly
    case bothDirections
    /// Reserve the immediately preceding page for a reversal, then favor the direction of travel.
    case directionOfTravel

    public func items<Element>(in items: [Element], at index: Int, limit: Int, movingBackward: Bool = false) -> [Element] {
        guard items.indices.contains(index), limit > 0 else { return [] }
        if self == .forwardOnly { return Array(items.dropFirst(index + 1).prefix(limit)) }
        if self == .directionOfTravel {
            let step = movingBackward ? -1 : 1
            var result = [Element]()
            func append(_ offset: Int) {
                let neighbor = index + offset
                if result.count < limit, items.indices.contains(neighbor) { result.append(items[neighbor]) }
            }
            append(step)
            append(-step)
            for direction in [step, -step] {
                var offset = 2 * direction
                while result.count < limit, items.indices.contains(index + offset) {
                    append(offset)
                    offset += direction
                }
            }
            return result
        }
        var result = [Element]()
        var distance = 1
        while distance < items.count && result.count < limit {
            let step = movingBackward ? -distance : distance
            for neighbor in [index + step, index - step] where items.indices.contains(neighbor) && result.count < limit {
                result.append(items[neighbor])
            }
            distance += 1
        }
        return result
    }
}

/// A full-screen, vertically paging feed (TikTok, Reels, Shorts) built on
/// `UICollectionView`: only the cells near the screen exist and they are
/// reused, so memory stays flat however far people scroll. SwiftUI draws
/// each post (`content`); the pager says which post is on screen and which
/// come next, so an app can preload them (`PhotoPrefetcher`,
/// `VideoPreloader`).
///
/// With `maximumZoom` above 1, people can pinch the post on screen larger;
/// it follows their fingers and springs back when they let go. The post is
/// only drawn larger (nothing is loaded or laid out again), and no pinch
/// recognizer exists when it is off. Posts read
/// `@Environment(\.feedPostIsZoomed)` to hide what lies over the picture.
///
/// SwiftUI environment objects do not reach the cells (they live in
/// UIKit); pass what a post needs into `content`, or attach
/// `.environmentObject` there.
public struct FeedPager<Item: Identifiable, Content: View>: UIViewControllerRepresentable where Item.ID: Hashable & Sendable {
    public var items: [Item]
    /// The post on screen. Set it to scroll there (for example to the top).
    @Binding public var activeID: Item.ID?
    /// How many posts past the one on screen `onUpcoming` reports.
    public var lookaheadPolicy: FeedLookahead
    public var lookahead: Int
    /// `onNearEnd` is called this many posts before the end, so the next
    /// page is there before anyone reaches it.
    public var loadMoreDistance: Int
    /// Above 1, a pinch enlarges the post on screen up to this many times
    /// until the fingers lift. 1 (the default): no pinching.
    public var maximumZoom: CGFloat
    /// Called when the posts after the one on screen change (nearest first).
    public var onUpcoming: ([Item]) -> Void
    /// Synchronous handoff before the preload window moves past this item.
    public var onActiveChanged: (Item?) -> Void
    /// Called when the post on screen is within `loadMoreDistance` of the end.
    public var onNearEnd: () -> Void
    /// Pull to refresh, when given.
    public var onRefresh: (() async -> Void)?
    /// Called once when a pinch that enlarged a post ends (usage analytics).
    public var onZoom: (Item) -> Void
    /// A settled user drag to a different page. Excludes refresh, initial
    /// rendering, transient midpoint crossings and programmatic scrolling.
    public var onPageTurn: (Item, Item) -> Void
    /// A post; `isActive` is true while it is the one on screen.
    public var content: (Item, Bool) -> Content

    public init(
        items: [Item],
        activeID: Binding<Item.ID?>,
        lookahead: Int = 4,
        lookaheadPolicy: FeedLookahead = .forwardOnly,
        loadMoreDistance: Int = 8,
        maximumZoom: CGFloat = 1,
        onUpcoming: @escaping ([Item]) -> Void = { _ in },
        onActiveChanged: @escaping (Item?) -> Void = { _ in },
        onNearEnd: @escaping () -> Void = {},
        onRefresh: (() async -> Void)? = nil,
        onZoom: @escaping (Item) -> Void = { _ in },
        onPageTurn: @escaping (Item, Item) -> Void = { _, _ in },
        @ViewBuilder content: @escaping (Item, Bool) -> Content
    ) {
        self.items = items
        _activeID = activeID
        self.lookaheadPolicy = lookaheadPolicy
        self.lookahead = lookahead
        self.loadMoreDistance = loadMoreDistance
        self.maximumZoom = maximumZoom
        self.onUpcoming = onUpcoming
        self.onActiveChanged = onActiveChanged
        self.onNearEnd = onNearEnd
        self.onRefresh = onRefresh
        self.onZoom = onZoom
        self.onPageTurn = onPageTurn
        self.content = content
    }

    public func makeUIViewController(context: Context) -> FeedPagerController<Item, Content> {
        FeedPagerController(pager: self)
    }

    public func updateUIViewController(_ controller: FeedPagerController<Item, Content>, context: Context) {
        controller.update(self)
    }
}

// Activity is SwiftUI state, not a collection snapshot change. Reconfiguring
// cells on every scroll threshold prevents UIKit from promptly recycling them.
@MainActor
private final class FeedActivity<ID: Hashable>: ObservableObject {
    @Published var activeID: ID?
    /// The post being pinched larger; changes only when a pinch starts or ends.
    @Published var zoomedID: ID?
}

private struct FeedPostContent<Item: Identifiable, Content: View>: View where Item.ID: Hashable {
    let item: Item
    @ObservedObject var activity: FeedActivity<Item.ID>
    let content: (Item, Bool) -> Content

    var body: some View {
        content(item, item.id == activity.activeID)
            .environment(\.feedPostIsZoomed, item.id == activity.zoomedID)
    }
}

/// The UIKit side of `FeedPager`.
@MainActor
public final class FeedPagerController<Item: Identifiable, Content: View>: UIViewController, UICollectionViewDelegate, UIGestureRecognizerDelegate, FeedPagerZooming where Item.ID: Hashable & Sendable {
    private var pager: FeedPager<Item, Content>
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, Item.ID>!
    private var itemsByID: [Item.ID: Item] = [:]
    private var order: [Item.ID] = []
    private var active: Item.ID?
    private var dragStart: Item.ID?
    private let activity = FeedActivity<Item.ID>()
    private var movingBackward = false
    private var justReversed = false
    private var lastUpcoming: [Item.ID] = []
    private var lastPublishedActive: Item.ID?
    private var pinch: UIPinchGestureRecognizer?
    private var zoom: Zoom?
    private var zoomCount = 0

    /// A post being pinched larger.
    private struct Zoom {
        let id: Item.ID
        let cell: UICollectionViewCell
        /// The point first pinched, from the post's centre.
        let anchor: CGPoint
        /// Where the fingers were when they had not moved the post yet.
        var origin: CGPoint
        var translation: CGPoint = .zero
        var touches: Int
        var scaleBase: CGFloat = 1
        var scale: CGFloat = 1
        var largest: CGFloat = 1
    }

    init(pager: FeedPager<Item, Content>) {
        self.pager = pager
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override public func viewDidLoad() {
        super.viewDidLoad()
        let layout = UICollectionViewCompositionalLayout { _, _ in
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1))
            let item = NSCollectionLayoutItem(layoutSize: size)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [item])
            return NSCollectionLayoutSection(group: group)
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.isPagingEnabled = true
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.showsVerticalScrollIndicator = false
        collectionView.backgroundColor = .black
        collectionView.scrollsToTop = false
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "feedPager"
        view.addSubview(collectionView)

        let registration = UICollectionView.CellRegistration<FeedPagerCell, Item.ID> { [weak self] cell, _, id in
            guard let self, let item = self.itemsByID[id] else { return }
            let activity = self.activity, content = self.pager.content
            cell.contentConfiguration = UIHostingConfiguration {
                // A new identity per post: a reused cell never keeps the
                // previous post's state (its picture or its player).
                FeedPostContent(item: item, activity: activity, content: content).id(id)
            }
            .margins(.all, 0)
        }
        dataSource = UICollectionViewDiffableDataSource<Int, Item.ID>(collectionView: collectionView) { collectionView, indexPath, id in
            collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: id)
        }
        if pager.onRefresh != nil { addRefreshControl() }
        updatePinch()
        apply(pager.items)
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        endZoom(animated: false)
    }

    func update(_ pager: FeedPager<Item, Content>) {
        self.pager = pager
        guard isViewLoaded else { return }
        if pager.onRefresh != nil, collectionView.refreshControl == nil { addRefreshControl() }
        updatePinch()
        apply(pager.items)
        if let wanted = pager.activeID, wanted != active, wanted != lastPublishedActive,
           let index = order.firstIndex(of: wanted) {
            endZoom(animated: false)
            collectionView.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
            setActive(wanted)
        }
    }

    private func apply(_ items: [Item]) {
        var seen = Set<Item.ID>()
        let unique = items.filter { seen.insert($0.id).inserted }
        let ids = unique.map(\.id)
        itemsByID = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0) })
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item.ID>()
        snapshot.appendSections([0])
        snapshot.appendItems(ids)
        let sameOrder = ids == order
        // An enlarged post stays put only while the list around it does.
        if !sameOrder { endZoom(animated: false) }
        order = ids
        if sameOrder {
            // Do not carry reconfiguration identifiers from older snapshots.
            let visible = collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
            snapshot.reconfigureItems(visible)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        if active == nil || !ids.contains(active!) {
            setActive(currentID() ?? ids.first)
        } else {
            reportUpcoming()
        }
    }

    private func currentID() -> Item.ID? {
        let height = collectionView.bounds.height
        guard height > 0, !order.isEmpty else { return nil }
        let index = Int((collectionView.contentOffset.y / height).rounded())
        return order[max(0, min(index, order.count - 1))]
    }

    private func setActive(_ id: Item.ID?) {
        guard id != active else { return }
        if pager.lookaheadPolicy != .forwardOnly, let old = active.flatMap(order.firstIndex(of:)),
           let new = id.flatMap(order.firstIndex(of:)) {
            let backward = new < old
            justReversed = abs(new - old) == 1 && backward != movingBackward
            movingBackward = backward
        } else {
            justReversed = false
            movingBackward = false
        }
        active = id
        activity.activeID = id
        pager.onActiveChanged(id.flatMap { itemsByID[$0] })
        if pager.activeID != id {
            // Not during a SwiftUI update.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active == id else { return }
                self.lastPublishedActive = id
                self.pager.activeID = id
            }
        }
        reportUpcoming()
    }

    private func reportUpcoming() {
        guard let active, let index = order.firstIndex(of: active) else { return }
        // A fast drag can cross the paging midpoint twice before settling.
        // Keep some runway on both sides until a second page confirms the turn.
        let policy: FeedLookahead = pager.lookaheadPolicy == .directionOfTravel && justReversed ? .bothDirections : pager.lookaheadPolicy
        let next = policy.items(in: order, at: index, limit: pager.lookahead, movingBackward: movingBackward)
        if next != lastUpcoming {
            lastUpcoming = next
            pager.onUpcoming(next.compactMap { itemsByID[$0] })
        }
        if index >= order.count - 1 - pager.loadMoreDistance { pager.onNearEnd() }
    }

    // MARK: - Scrolling

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        dragStart = currentID()
    }

    private func settleDrag() {
        defer { dragStart = nil }
        let current = currentID()
        setActive(current)
        guard let previous = dragStart, let current, previous != current,
              let from = itemsByID[previous], let to = itemsByID[current],
              collectionView.refreshControl?.isRefreshing != true else { return }
        pager.onPageTurn(from, to)
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard dataSource != nil else { return }
        setActive(currentID())
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        settleDrag()
    }

    public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        setActive(currentID())
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settleDrag() }
    }

    // MARK: - Pinch to enlarge

    /// The recognizer exists only for a pager that allows pinching.
    private func updatePinch() {
        let wanted = pager.maximumZoom > 1
        if wanted, pinch == nil {
            let recognizer = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            recognizer.delegate = self
            collectionView.addGestureRecognizer(recognizer)
            pinch = recognizer
        }
        pinch?.isEnabled = wanted
    }

    public func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard recognizer === pinch else { return true }
        // Not while the feed is still gliding to a post or reloading.
        return active != nil && !collectionView.isDecelerating && collectionView.refreshControl?.isRefreshing != true
    }

    public func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Two fingers also scroll; the pinch takes over when it starts.
        recognizer === pinch
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            beginZoom(at: recognizer.location(in: view), touches: recognizer.numberOfTouches)
        case .changed:
            updateZoom(scale: recognizer.scale, at: recognizer.location(in: view), touches: recognizer.numberOfTouches)
        case .ended, .cancelled, .failed:
            endZoom(animated: true)
        default:
            break
        }
    }

    /// `point` is between the fingers, in this controller's view.
    func beginZoom(at point: CGPoint, touches: Int = 2) {
        guard zoom == nil, pager.maximumZoom > 1, let active, let index = order.firstIndex(of: active) else { return }
        // The feed rests on this post while it is enlarged.
        let pan = collectionView.panGestureRecognizer
        if pan.isEnabled { pan.isEnabled = false; pan.isEnabled = true }
        collectionView.isScrollEnabled = false
        let page = CGPoint(x: 0, y: CGFloat(index) * collectionView.bounds.height)
        if collectionView.contentOffset != page { collectionView.setContentOffset(page, animated: false) }
        guard let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)) else {
            collectionView.isScrollEnabled = true
            return
        }
        let inCell = view.convert(point, to: cell)
        let anchor = CGPoint(x: inCell.x - cell.bounds.midX, y: inCell.y - cell.bounds.midY)
        zoomCount += 1
        cell.layer.removeAnimation(forKey: FeedPagerCell.zoomAnimationKey)
        cell.clipsToBounds = true
        zoom = Zoom(id: active, cell: cell, anchor: anchor, origin: point, touches: touches)
        activity.zoomedID = active
    }

    /// `scale` is the pinch recognizer's own, 1 when the pinch began.
    func updateZoom(scale raw: CGFloat, at point: CGPoint, touches: Int = 2) {
        guard var zoom else { return }
        if touches != zoom.touches {
            // A finger lifted or came back: the middle jumps, the post does not.
            zoom.origin = CGPoint(x: point.x - zoom.translation.x, y: point.y - zoom.translation.y)
            zoom.touches = touches
        }
        zoom.translation = CGPoint(x: point.x - zoom.origin.x, y: point.y - zoom.origin.y)
        zoom.scale = FeedZoomGeometry.clamped(raw: raw, base: &zoom.scaleBase, maximum: pager.maximumZoom)
        zoom.largest = max(zoom.largest, zoom.scale)
        self.zoom = zoom
        let transform = FeedZoomGeometry.transform(scale: zoom.scale, anchor: zoom.anchor, translation: zoom.translation)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Drawn larger by the compositor. Its views keep their frames, so
        // nothing is laid out, loaded or decoded again.
        zoom.cell.layer.sublayerTransform = CATransform3DMakeAffineTransform(transform)
        CATransaction.commit()
    }

    func endZoom(animated: Bool) {
        guard let zoom else { return }
        self.zoom = nil
        collectionView.isScrollEnabled = true
        let cell = zoom.cell, layer = zoom.cell.layer, count = zoomCount
        let from = layer.sublayerTransform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
        let settled: () -> Void = { [weak self, weak cell] in
            // Unless it is being pinched again already.
            guard let self, self.zoomCount == count else { return }
            cell?.clipsToBounds = false
            // What lies over the picture returns once it is back in place,
            // not while it is still shrinking.
            self.activity.zoomedID = nil
        }
        if animated, !UIAccessibility.isReduceMotionEnabled, !CATransform3DIsIdentity(from) {
            let spring = CASpringAnimation(keyPath: "sublayerTransform")
            spring.fromValue = NSValue(caTransform3D: from)
            spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            spring.stiffness = 400
            spring.damping = 40
            spring.duration = spring.settlingDuration
            CATransaction.begin()
            CATransaction.setCompletionBlock(settled)
            layer.add(spring, forKey: FeedPagerCell.zoomAnimationKey)
            CATransaction.commit()
        } else {
            layer.removeAnimation(forKey: FeedPagerCell.zoomAnimationKey)
            settled()
        }
        if zoom.largest > 1.05, let item = itemsByID[zoom.id] { pager.onZoom(item) }
    }

    // MARK: - Refresh

    private func addRefreshControl() {
        let control = UIRefreshControl()
        control.tintColor = .white
        control.addTarget(self, action: #selector(refresh), for: .valueChanged)
        collectionView.refreshControl = control
    }

    @objc private func refresh() {
        Task { [weak self] in
            await self?.pager.onRefresh?()
            self?.collectionView.refreshControl?.endRefreshing()
        }
    }
}
#endif
