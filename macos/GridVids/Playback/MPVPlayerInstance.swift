import CoreGraphics
import Foundation

private func mpvPlayerSWUpdateCallback(_ ctx: UnsafeMutableRawPointer?) {
    guard let ctx else { return }
    let player = Unmanaged<MPVPlayerInstance>.fromOpaque(ctx).takeUnretainedValue()
    player.scheduleFrameRender()
}

/// Thread-safe wrapper around a single `libmpv` playback instance (`mpv_handle`) + its own
/// `MPV_RENDER_API_TYPE_SW` render context (created BEFORE `loadfile` so `vo=libmpv` is active).
/// Decodes AV1, HEVC, H.264, VP9, MKV, WebM, etc. and delivers `CGImage` frames directly to `CALayer`.
final class MPVPlayerInstance: @unchecked Sendable {
    private let stateLock = NSLock()
    private let renderQueue = DispatchQueue(label: "com.gridvids.mpv.frame", qos: .userInteractive)
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private var handle: OpaquePointer?
    private var renderContext: OpaquePointer?
    private var isDestroyed = false
    private var isRenderScheduled = false
    private var targetSize: CGSize
    private var isLowRes: Bool

    private(set) var latestFrame: CGImage?
    private(set) var hasVideoFrame = false

    private var frameHandlers: [UUID: (CGImage) -> Void] = [:]

    let urlString: String
    private(set) var aspectRatio: CGFloat = 16.0 / 9.0
    private(set) var durationSeconds: Double = 0

    init?(urlString: String, isMuted: Bool, rate: Float = 1.0, isLowRes: Bool = false) {
        self.urlString = urlString
        self.isLowRes = isLowRes
        self.targetSize = isLowRes ? CGSize(width: 384, height: 216) : CGSize(width: 720, height: 406)

        guard let ctx = mpv_create() else {
            print("[GridVids/mpv] mpv_create() returned nil (ensure setlocale LC_NUMERIC=C)")
            return nil
        }

        // Core embedded rendering & playback options
        mpv_set_option_string(ctx, "vo", "libmpv")
        mpv_set_option_string(ctx, "hwdec", "auto-safe")
        mpv_set_option_string(ctx, "loop-file", "inf")
        mpv_set_option_string(ctx, "panscan", "1.0")
        mpv_set_option_string(ctx, "sid", "no")
        mpv_set_option_string(ctx, "osd-level", "0")
        mpv_set_option_string(ctx, "keep-open", "yes")
        mpv_set_option_string(ctx, "hr-seek", "no")
        mpv_set_option_string(ctx, "demuxer-max-bytes", isLowRes ? "16MiB" : "32MiB")
        mpv_set_option_string(ctx, "demuxer-max-back-bytes", "4MiB")
        mpv_set_option_string(ctx, "vd-lavc-threads", isLowRes ? "2" : "4")
        mpv_set_option_string(ctx, "audio-display", "no")
        mpv_set_option_string(ctx, "mute", isMuted ? "yes" : "no")
        mpv_set_option_string(ctx, "speed", String(format: "%.2f", rate))
        mpv_set_option_string(ctx, "pause", "yes")
        mpv_set_option_string(ctx, "terminal", "no")
        mpv_set_option_string(ctx, "msg-level", "all=error")

        if mpv_initialize(ctx) < 0 {
            print("[GridVids/mpv] mpv_initialize() failed")
            mpv_terminate_destroy(ctx)
            return nil
        }

        // CRITICAL: Create the render context BEFORE calling `loadfile`, otherwise mpv drops the video track.
        var rCtx: OpaquePointer?
        let apiType = MPV_RENDER_API_TYPE_SW
        let renderStatus: Int32 = apiType.withCString { apiPtr in
            var params: [mpv_render_param] = [
                mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(mutating: apiPtr)),
                mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
            ]
            return mpv_render_context_create(&rCtx, ctx, &params)
        }

        guard renderStatus >= 0, let createdRenderCtx = rCtx else {
            print("[GridVids/mpv] mpv_render_context_create(SW) failed: \(renderStatus)")
            mpv_terminate_destroy(ctx)
            return nil
        }

        self.handle = ctx
        self.renderContext = createdRenderCtx

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        mpv_render_context_set_update_callback(createdRenderCtx, mpvPlayerSWUpdateCallback, selfPtr)
    }

    deinit {
        destroy()
    }

    private func rawHandle() -> OpaquePointer? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isDestroyed ? nil : handle
    }

    func setFrameHandler(id: UUID, _ handler: ((CGImage) -> Void)?) {
        stateLock.lock()
        if let handler {
            frameHandlers[id] = handler
        } else {
            frameHandlers.removeValue(forKey: id)
        }
        let cached = latestFrame
        stateLock.unlock()

        if let handler, let cached {
            DispatchQueue.main.async {
                handler(cached)
            }
        }
    }

    func updateRenderSize(pointsSize: CGSize) {
        let w = max(120, pointsSize.width)
        let h = max(80, pointsSize.height)
        let maxDim: CGFloat = isLowRes ? 420 : 800
        let scale = min(1.25, maxDim / max(w, h))
        let pw = max(64, Int((w * scale).rounded()) & ~1)
        let ph = max(64, Int((h * scale).rounded()) & ~1)

        stateLock.lock()
        targetSize = CGSize(width: pw, height: ph)
        stateLock.unlock()
    }

    /// Loads the media file, waits for metadata/track readiness, and seeks to a random start position.
    func loadAndPrepare(
        totalInstances: Int = 1,
        instanceIndex: Int = 0,
        maxWaitSeconds: Double = 8.0
    ) async -> Bool {
        guard let ctx = rawHandle() else { return false }

        let cmdResult: Int32 = urlString.withCString { urlPtr in
            "loadfile".withCString { loadPtr in
                var args: [UnsafePointer<CChar>?] = [loadPtr, urlPtr, nil]
                return mpv_command(ctx, &args)
            }
        }
        guard cmdResult >= 0 else { return false }

        // Poll mpv events on a detached task until MPV_EVENT_FILE_LOADED (or failure/timeout)
        let loaded = await Task.detached(priority: .userInitiated) { [weak self] () -> Bool in
            let deadline = Date().addingTimeInterval(maxWaitSeconds)
            while Date() < deadline && !Task.isCancelled {
                guard let self, let h = self.rawHandle() else { return false }
                guard let event = mpv_wait_event(h, 0.05) else { continue }
                let eventID = event.pointee.event_id
                if eventID == MPV_EVENT_FILE_LOADED {
                    return true
                }
                if eventID == MPV_EVENT_END_FILE || eventID == MPV_EVENT_SHUTDOWN {
                    return false
                }
            }
            return false
        }.value

        guard loaded, !Task.isCancelled, let h = rawHandle() else {
            return false
        }

        // Read duration & aspect ratio
        var dur: Double = 0
        if mpv_get_property(h, "duration", MPV_FORMAT_DOUBLE, &dur) >= 0, dur.isFinite, dur > 0 {
            self.durationSeconds = dur
        }

        var aspect: Double = 0
        if mpv_get_property(h, "video-params/aspect", MPV_FORMAT_DOUBLE, &aspect) >= 0, aspect.isFinite, aspect > 0 {
            self.aspectRatio = min(max(CGFloat(aspect), 0.35), 3.0)
        } else {
            var w: Int64 = 0
            var vh: Int64 = 0
            if mpv_get_property(h, "width", MPV_FORMAT_INT64, &w) >= 0,
               mpv_get_property(h, "height", MPV_FORMAT_INT64, &vh) >= 0,
               w > 0, vh > 0 {
                self.aspectRatio = min(max(CGFloat(w) / CGFloat(vh), 0.35), 3.0)
            }
        }

        // Random keyframe-aligned start offset
        let startSeconds = RandomStartCalculator.startSeconds(
            duration: durationSeconds,
            totalInstances: totalInstances,
            instanceIndex: instanceIndex
        )
        let safeStart = durationSeconds > 3.0 ? min(startSeconds, durationSeconds - 2.0) : 0
        if safeStart > 0.25 {
            let posStr = String(format: "%.2f", safeStart)
            posStr.withCString { posPtr in
                "seek".withCString { seekPtr in
                    "absolute+keyframes".withCString { modePtr in
                        var args: [UnsafePointer<CChar>?] = [seekPtr, posPtr, modePtr, nil]
                        _ = mpv_command(h, &args)
                    }
                }
            }
        }

        // Drain mpv events asynchronously so the event queue never fills up during playback
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        mpv_set_wakeup_callback(h, { ctx in
            guard let ctx else { return }
            let instance = Unmanaged<MPVPlayerInstance>.fromOpaque(ctx).takeUnretainedValue()
            instance.drainEventsAsync()
        }, selfPtr)

        return true
    }

    private func drainEventsAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self, let h = self.rawHandle() else { return }
            while let event = mpv_wait_event(h, 0) {
                if event.pointee.event_id == MPV_EVENT_NONE || event.pointee.event_id == MPV_EVENT_SHUTDOWN {
                    break
                }
            }
        }
    }

    func scheduleFrameRender() {
        stateLock.lock()
        if isDestroyed || isRenderScheduled || renderContext == nil {
            stateLock.unlock()
            return
        }
        isRenderScheduled = true
        stateLock.unlock()

        renderQueue.async { [weak self] in
            self?.renderNextFrame()
        }
    }

    private func renderNextFrame() {
        stateLock.lock()
        isRenderScheduled = false
        guard !isDestroyed, let rCtx = renderContext else {
            stateLock.unlock()
            return
        }
        let size = targetSize
        stateLock.unlock()

        let flags = mpv_render_context_update(rCtx)
        guard (flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue)) != 0 else {
            return
        }

        let width = max(64, Int(size.width))
        let height = max(64, Int(size.height))
        let stride = ((width * 4) + 63) & ~63
        var buffer = Data(count: stride * height)
        var dims: [Int32] = [Int32(width), Int32(height)]
        var strideVal = size_t(stride)

        let renderStatus: Int32 = buffer.withUnsafeMutableBytes { rawBuf in
            guard let basePtr = rawBuf.baseAddress else { return -1 }
            return "bgr0".withCString { fmtPtr in
                dims.withUnsafeMutableBufferPointer { dimsPtr in
                    withUnsafeMutablePointer(to: &strideVal) { stridePtr in
                        var params: [mpv_render_param] = [
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(dimsPtr.baseAddress!)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(mutating: fmtPtr)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(stridePtr)),
                            mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: basePtr),
                            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil)
                        ]
                        return mpv_render_context_render(rCtx, &params)
                    }
                }
            }
        }

        guard renderStatus >= 0,
              let provider = CGDataProvider(data: buffer as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: stride,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return
        }

        stateLock.lock()
        guard !isDestroyed else {
            stateLock.unlock()
            return
        }
        latestFrame = cgImage
        hasVideoFrame = true
        let handlers = Array(frameHandlers.values)
        stateLock.unlock()

        if !handlers.isEmpty {
            DispatchQueue.main.async {
                for handler in handlers {
                    handler(cgImage)
                }
            }
        }
    }

    func play() {
        guard let h = rawHandle() else { return }
        var flag: Int32 = 0
        mpv_set_property_async(h, 0, "pause", MPV_FORMAT_FLAG, &flag)
    }

    func pause() {
        guard let h = rawHandle() else { return }
        var flag: Int32 = 1
        mpv_set_property_async(h, 0, "pause", MPV_FORMAT_FLAG, &flag)
    }

    func setMuted(_ muted: Bool) {
        guard let h = rawHandle() else { return }
        var flag: Int32 = muted ? 1 : 0
        mpv_set_property_async(h, 0, "mute", MPV_FORMAT_FLAG, &flag)
    }

    func setVolume(_ volume: Float) {
        guard let h = rawHandle() else { return }
        var vol = Double(min(max(volume, 0), 1)) * 100.0
        mpv_set_property_async(h, 0, "volume", MPV_FORMAT_DOUBLE, &vol)
    }

    func setRate(_ rate: Float) {
        guard let h = rawHandle() else { return }
        var speed = Double(rate)
        mpv_set_property_async(h, 0, "speed", MPV_FORMAT_DOUBLE, &speed)
    }

    var currentTimeSeconds: Double {
        guard let h = rawHandle() else { return 0 }
        var pos: Double = 0
        if mpv_get_property(h, "time-pos", MPV_FORMAT_DOUBLE, &pos) >= 0, pos.isFinite, pos >= 0 {
            return pos
        }
        return 0
    }

    func seek(toSeconds seconds: Double, exact: Bool = false) {
        guard let h = rawHandle() else { return }
        let maxTime = durationSeconds > 0.2 ? (durationSeconds - 0.1) : max(seconds, 0)
        let clamped = min(max(seconds, 0), maxTime)
        let posStr = String(format: "%.2f", clamped)
        let mode = exact ? "absolute" : "absolute+keyframes"
        posStr.withCString { posPtr in
            "seek".withCString { seekPtr in
                mode.withCString { modePtr in
                    var args: [UnsafePointer<CChar>?] = [seekPtr, posPtr, modePtr, nil]
                    _ = mpv_command_async(h, 0, &args)
                }
            }
        }
    }

    /// Safely frees `mpv_render_context` BEFORE calling `mpv_terminate_destroy` on the render queue,
    /// guaranteeing zero race conditions and zero UI thread stalls.
    func destroy() {
        stateLock.lock()
        guard !isDestroyed else {
            stateLock.unlock()
            return
        }
        isDestroyed = true
        let h = handle
        let rCtx = renderContext
        handle = nil
        renderContext = nil
        frameHandlers.removeAll()
        latestFrame = nil
        stateLock.unlock()

        if let h {
            mpv_set_wakeup_callback(h, nil, nil)
        }
        if let rCtx {
            mpv_render_context_set_update_callback(rCtx, nil, nil)
        }

        renderQueue.async {
            if let rCtx {
                mpv_render_context_free(rCtx)
            }
            if let h {
                mpv_terminate_destroy(h)
            }
        }
    }
}
