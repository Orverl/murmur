import AVFoundation
import Observation

@MainActor @Observable
final class PlayerController {
    let player = AVPlayer()
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    /// Index of the segment under the playhead. Changes a few times a minute, unlike `currentTime`,
    /// so the transcript list observes this and stays still between segment changes.
    private(set) var activeIndex: Int?
    @ObservationIgnored var segmentStarts: [Double] = [] { didSet { updateActive() } }
    var rate: Float = 1 {
        didSet { if isPlaying { player.rate = rate } }
    }

    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var loadedURL: URL?

    func load(_ url: URL) {
        guard url != loadedURL, FileManager.default.fileExists(atPath: url.path) else { return }
        loadedURL = url
        let asset = AVURLAsset(url: url)
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        currentTime = 0
        Task {
            if let d = try? await asset.load(.duration).seconds, d.isFinite { duration = d }
        }
        if observer == nil {
            observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.currentTime = time.seconds.isFinite ? time.seconds : 0
                    let playing = self.player.timeControlStatus != .paused
                    if playing != self.isPlaying { self.isPlaying = playing }
                    if let d = self.player.currentItem?.duration.seconds, d.isFinite, d != self.duration { self.duration = d }
                    self.updateActive()
                }
            }
        }
    }

    func toggle() {
        if isPlaying {
            player.pause()
        } else {
            if duration > 0, currentTime >= duration - 0.2 { seek(to: 0) }
            player.playImmediately(atRate: rate)
        }
        isPlaying.toggle()
    }

    func seek(to seconds: Double, play: Bool = false) {
        currentTime = seconds
        updateActive()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if play, !isPlaying {
            player.playImmediately(atRate: rate)
            isPlaying = true
        }
    }

    func skip(_ delta: Double) {
        seek(to: min(max(0, currentTime + delta), max(duration, 0)))
    }

    private func updateActive() {
        guard currentTime > 0, !segmentStarts.isEmpty else {
            if activeIndex != nil { activeIndex = nil }
            return
        }
        var lo = 0, hi = segmentStarts.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if segmentStarts[mid] <= currentTime + 0.05 { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        if found != activeIndex { activeIndex = found }
    }

    func stop() {
        player.pause()
        isPlaying = false
    }
}
