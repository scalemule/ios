#if canImport(UIKit) && !os(watchOS)
import AVFoundation
import SwiftUI
import UIKit

/// The video of an ad. It plays once, without sound, while at least half of
/// it is in sight, and stops when it is not. Where the person asked for less
/// motion, or for no videos that start by themselves, it waits to be started.
/// One that cannot be played is the ad's picture and nothing more.
struct AdVideo: View {
    let video: TapCactusAd.Video
    let picture: TapCactusAd.Picture
    let ads: TapCactus
    let milestone: (TapCactus.Event) -> Void
    @State private var wanted = AdVideo.mayStart
    @State private var state = Playback.waiting

    enum Playback { case waiting, playing, ended, failed }

    /// Nothing moves by itself for a person who does not want it.
    @MainActor static var mayStart: Bool { !UIAccessibility.isReduceMotionEnabled && UIAccessibility.isVideoAutoplayEnabled }

    /// Keep portrait captions and actions inside the player.
    static func shape(_ video: TapCactusAd.Video) -> CGFloat { CGFloat(video.width) / CGFloat(video.height) }

    var body: some View {
        ZStack {
            Color(uiColor: .tertiarySystemFill)
            PlayerSurface(url: video.url, wanted: wanted, permitted: ads.permitted, milestone: milestone) { state = $0; if $0 == .ended || $0 == .failed { wanted = false } }
            if state != .playing { Picture(url: picture.url, ads: ads) }
        }
        .aspectRatio(Self.shape(video), contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
        .overlay(alignment: .bottomTrailing) {
            if state != .failed { control }
        }
    }

    private var control: some View {
        Button { wanted.toggle() } label: {
            Image(systemName: wanted ? "pause.fill" : state == .ended ? "arrow.counterclockwise" : "play.fill")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.6), in: Circle())
                // As large as a finger.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(wanted ? "Pause the ad’s video" : state == .ended ? "Play the ad’s video again" : "Play the ad’s video")
    }
}

struct PlayerSurface: UIViewRepresentable {
    let url: URL
    let wanted: Bool
    let permitted: TapCactus.Permission
    let milestone: (TapCactus.Event) -> Void
    let say: (AdVideo.Playback) -> Void

    func makeUIView(context: Context) -> PlayerView { PlayerView(url: url, permitted: permitted, milestone: milestone, say: say) }
    func updateUIView(_ view: PlayerView, context: Context) {
        view.say = say
        view.wanted = wanted
    }
    static func dismantleUIView(_ view: PlayerView, coordinator: ()) { view.end() }
}

final class PlayerView: SightView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var say: (AdVideo.Playback) -> Void
    var wanted = false { didSet { if wanted != oldValue { look() } } }
    private let url: URL
    private let permitted: TapCactus.Permission
    private var player: AVPlayer?
    private var timer: Timer?
    private var told = AdVideo.Playback.waiting
    private var ended: (any NSObjectProtocol)?

    private var progress = VideoProgress()
    private let milestone: (TapCactus.Event) -> Void

    init(url: URL, permitted: @escaping TapCactus.Permission, milestone: @escaping (TapCactus.Event) -> Void, say: @escaping (AdVideo.Playback) -> Void) {
        self.permitted = permitted
        self.milestone = milestone
        self.url = url
        self.say = say
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        (layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil else { player?.pause(); return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Whether it should be playing now: wanted, and at least half of it in sight.
    static func plays(wanted: Bool, share: Double) -> Bool { wanted && share >= 0.5 }

    private func look() {
        guard permitted() else { end(); return }
        if told == .failed { return }
        if player?.currentItem?.status == .failed { return tell(.failed) }
        guard Self.plays(wanted: wanted, share: onScreen()) else {
            player?.pause()
            return
        }
        // Nothing is fetched before the video is first in sight.
        let player = self.player ?? make()
        if told == .ended {
            player.seek(to: .zero)
            tell(.waiting)
        }
        if player.rate == 0 { player.play() }
        if player.timeControlStatus == .playing, (layer as? AVPlayerLayer)?.isReadyForDisplay == true {
            progress.sample(seconds: player.currentTime().seconds,
                            duration: player.currentItem?.duration.seconds ?? .nan).forEach(milestone)
        }
        // The picture stays until the first moving one is there.
        if told != .playing, (layer as? AVPlayerLayer)?.isReadyForDisplay == true { tell(.playing) }
    }

    private func make() -> AVPlayer {
        // A video without sound must not stop the person's music. Only where the app left the system's own setting.
        let sound = AVAudioSession.sharedInstance()
        if sound.category == .soloAmbient { try? sound.setCategory(.ambient) }
        // Not on a connection the person asked to spare.
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: [AVURLAssetAllowsConstrainedNetworkAccessKey: false]))
        item.preferredForwardBufferDuration = 5
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tell(.ended) }
        }
        (layer as? AVPlayerLayer)?.player = player
        self.player = player
        return player
    }

    private func tell(_ now: AdVideo.Playback) {
        if now == .ended || now == .failed {
            if window != nil, onScreen() >= 0.5, wanted {
                progress.finish(failed: now == .failed).forEach(milestone)
            }
        }
        told = now
        // Not at once: this may run while the view that listens is being drawn.
        DispatchQueue.main.async { [say] in say(now) }
    }

    func end() {
        timer?.invalidate()
        timer = nil
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = nil
        player?.pause()
        (layer as? AVPlayerLayer)?.player = nil
        player = nil
    }
}
#endif
