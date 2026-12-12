import AppKit
import ImageIO
import QuartzCore

/// Streams the frames of one animated WebP/GIF preview.
///
/// Decoded frames are what make a grid of GIFs expensive (a 200×150,
/// 41-frame preview is ~5 MB decoded), so a player never holds more than the
/// frame on screen and the next one: it keeps the *encoded* bytes and decodes
/// each frame, in order, on the animation clock's background queue just
/// before it is due. ImageIO decodes sequential frames of an animated WebP in
/// well under a millisecond at preview size.
final class PreviewPlayer {
    let id: String

    /// The layer whose `contents` receives frames. Main thread only.
    private(set) weak var target: CALayer?
    /// Main thread only: called once, when the first frame reaches the target.
    var onFirstFrame: (() -> Void)?
    /// Main thread only.
    private(set) var hasDisplayedFrame = false
    private(set) var lastFrame: CGImage?
    var lastUsed = CACurrentMediaTime()

    // Decode state, guarded by `lock`.
    private let lock = NSLock()
    private var source: CGImageSource?
    private var frameCount = 0
    private var delays: [Double] = []
    private var index = 0
    private var nextFrameTime: CFTimeInterval = 0
    private var pending: CGImage?
    private var maxPixelHeight: CGFloat = 400
    private var quality = 0

    init(id: String) { self.id = id }

    var isAnimated: Bool {
        lock.lock(); defer { lock.unlock() }
        return frameCount > 1
    }

    var hasSource: Bool {
        lock.lock(); defer { lock.unlock() }
        return source != nil
    }

    /// 0 = nothing, 1 = small preview, 2 = sharp preview.
    var loadedQuality: Int {
        lock.lock(); defer { lock.unlock() }
        return quality
    }

    // MARK: Main-thread API

    func attach(to layer: CALayer, pixelHeight: CGFloat) {
        target = layer
        lastUsed = CACurrentMediaTime()
        lock.lock()
        maxPixelHeight = max(pixelHeight, 64)
        lock.unlock()
        if let lastFrame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = lastFrame
            CATransaction.commit()
        }
        if hasSource { AnimationClock.shared.add(self) }
    }

    func detach(from layer: CALayer) {
        guard target === layer else { return }
        target = nil
        lastUsed = CACurrentMediaTime()
        AnimationClock.shared.remove(self)
    }

    /// Hands the player encoded image bytes. Safe from any thread; does the
    /// (slow, one-off) seek for a mid-animation quality upgrade right here,
    /// so call it off the main thread.
    func load(_ data: Data, quality newQuality: Int) {
        guard let newSource = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return }
        let count = CGImageSourceGetCount(newSource)
        guard count > 0 else { return }
        let newDelays = (0..<count).map { Self.delay(of: newSource, at: $0) }

        lock.lock()
        guard newQuality > quality else { lock.unlock(); return }
        let height = maxPixelHeight
        lock.unlock()

        // First load: start at frame 0. Upgrade (small preview → sharp one):
        // keep the animation where it is instead of snapping back to the
        // start. Random access into an animated WebP costs a decode of every
        // frame before it, so seek here, outside the lock and off the clock,
        // then re-check where playback has got to and catch up.
        var resumeAt = -1
        var first: CGImage?
        for _ in 0..<4 {
            lock.lock()
            var wanted = 0
            if source != nil, frameCount > 0 {
                wanted = count == frameCount ? index : Int(Double(index) / Double(frameCount) * Double(count))
                wanted = min(max(wanted, 0), count - 1)
            }
            lock.unlock()
            if wanted == resumeAt { break }
            first = Self.render(newSource, at: wanted, maxPixelHeight: height)
            resumeAt = wanted
        }
        guard let first, resumeAt >= 0 else { return }

        lock.lock()
        guard newQuality > quality else { lock.unlock(); return }
        source = newSource
        frameCount = count
        delays = newDelays
        quality = newQuality
        index = (resumeAt + 1) % count
        nextFrameTime = CACurrentMediaTime() + newDelays[resumeAt]
        pending = first
        lock.unlock()

        DispatchQueue.main.async {
            self.commit()
            if self.target != nil { AnimationClock.shared.add(self) }
        }
    }

    /// Gives back the decoder and encoded bytes but keeps the frame on
    /// screen, so a long-hidden panel costs little and still reappears with
    /// its pictures in place. `load` brings the animation back.
    func unload() {
        AnimationClock.shared.remove(self)
        lock.lock()
        source = nil
        frameCount = 0
        delays = []
        index = 0
        pending = nil
        quality = 0
        lock.unlock()
    }

    // MARK: Clock API

    /// Background: decodes the next frame if it is due. Returns true when a
    /// frame is waiting to be committed.
    func advance(now: CFTimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let source, frameCount > 1, now >= nextFrameTime else { return false }
        guard let image = Self.render(source, at: index, maxPixelHeight: maxPixelHeight) else {
            nextFrameTime = now + 0.1
            return false
        }
        pending = image
        let delay = delays[index]
        // Stay on the animation's own timeline unless we have fallen behind.
        nextFrameTime = (now - nextFrameTime > 0.25) ? now + delay : nextFrameTime + delay
        index = (index + 1) % frameCount
        return true
    }

    /// Main thread: puts the waiting frame on screen. The caller wraps this
    /// in a CATransaction with actions disabled.
    func commit() {
        lock.lock()
        let image = pending
        pending = nil
        lock.unlock()
        guard let image else { return }
        lastFrame = image
        guard let target else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        target.contents = image
        CATransaction.commit()
        if !hasDisplayedFrame {
            hasDisplayedFrame = true
            onFirstFrame?()
            onFirstFrame = nil
        }
    }

    // MARK: Decoding

    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return 0.1
        }
        var delay: Double?
        if let webp = properties[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            delay = (webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double)
                ?? (webp[kCGImagePropertyWebPDelayTime] as? Double)
        } else if let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            delay = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif[kCGImagePropertyGIFDelayTime] as? Double)
        }
        // Browsers treat "as fast as possible" delays as 100 ms; so do we.
        guard let delay, delay > 0.011 else { return 0.1 }
        return delay
    }

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Decodes one frame into a plain BGRA bitmap, scaled down if the source
    /// is larger than the cell needs. Drawing forces the decode to happen
    /// here rather than lazily on the main thread at commit time.
    private static func render(_ source: CGImageSource, at index: Int, maxPixelHeight: CGFloat) -> CGImage? {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        var width = image.width
        var height = image.height
        if CGFloat(height) > maxPixelHeight * 1.15 {
            let scale = maxPixelHeight / CGFloat(height)
            width = max(Int((CGFloat(width) * scale).rounded()), 1)
            height = max(Int(maxPixelHeight.rounded()), 1)
        }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// One timer drives every visible preview. Each tick it decodes the frames
/// that are due in parallel on a background queue, then commits them to
/// their layers in a single main-thread transaction. If the main thread has
/// not consumed the previous batch yet, the tick is skipped, so a busy UI
/// slows the animation down instead of queueing work up.
final class AnimationClock {
    static let shared = AnimationClock()

    private let queue = DispatchQueue(label: "com.jimmymarsanico.Zing.animation", qos: .userInitiated)
    private var players: [ObjectIdentifier: PreviewPlayer] = [:]
    private var timer: DispatchSourceTimer?
    private var commitPending = false
    private var paused = false

    /// Frames committed since launch; used by the timing tools.
    private(set) var committedFrames = 0

    func add(_ player: PreviewPlayer) {
        queue.async {
            self.players[ObjectIdentifier(player)] = player
            self.updateTimer()
        }
    }

    func remove(_ player: PreviewPlayer) {
        queue.async {
            self.players[ObjectIdentifier(player)] = nil
            self.updateTimer()
        }
    }

    /// Stops all decoding while the panel is hidden.
    func setPaused(_ paused: Bool) {
        queue.async {
            self.paused = paused
            self.updateTimer()
        }
    }

    private func updateTimer() {
        let shouldRun = !paused && !players.isEmpty
        if shouldRun, timer == nil {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(16), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        } else if !shouldRun, let timer {
            timer.cancel()
            self.timer = nil
        }
    }

    private func tick() {
        guard !commitPending else { return }
        let now = CACurrentMediaTime()
        let active = Array(players.values)
        guard !active.isEmpty else { return }

        var ready = [Bool](repeating: false, count: active.count)
        ready.withUnsafeMutableBufferPointer { buffer in
            let results = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: active.count) { i in
                results[i] = active[i].advance(now: now)
            }
        }
        let due = zip(active, ready).filter(\.1).map(\.0)
        guard !due.isEmpty else { return }

        commitPending = true
        DispatchQueue.main.async {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for player in due { player.commit() }
            CATransaction.commit()
            self.committedFrames += due.count
            self.queue.async { self.commitPending = false }
        }
    }
}
