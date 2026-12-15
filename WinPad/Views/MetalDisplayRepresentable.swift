import SwiftUI
import MetalKit
import CocoaSpiceNoUsb

enum WinPadTouchMode: String, CaseIterable {
    case direct
    case trackpad

    var label: String {
        switch self {
        case .direct: return "Direct Touch"
        case .trackpad: return "Trackpad"
        }
    }

    var icon: String {
        switch self {
        case .direct: return "hand.tap.fill"
        case .trackpad: return "rectangle.and.hand.point.up.left.fill"
        }
    }
}

final class WinPadDisplayController: UIViewController, UIKeyInput {
    var display: CSDisplay? {
        didSet { attachDisplay(oldValue: oldValue) }
    }
    var input: CSInput? {
        didSet { syncMouseMode() }
    }
    var touchMode: WinPadTouchMode = .direct {
        didSet { syncMouseMode() }
    }
    var onVideoActivityChanged: ((Bool) -> Void)?

    private let mtkView = MTKView()
    private var renderer: CSMetalRenderer?
    private var lastTrackpadPoint: CGPoint?
    private var displaySizeObservation: NSKeyValueObservation?
    private var currentButtonMask: CSInputButton = []
    private var hasDetectedGuestVideo = false
    private var placeholderProbeTimer: Timer?

    private var lastAppliedDrawableSize: CGSize = .zero
    private var lastAppliedGuestSize: CGSize = .zero
    private var hasRenderedNonZeroDrawable = false

    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { false }

    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        mtkView.translatesAutoresizingMaskIntoConstraints = false
        mtkView.device = MTLCreateSystemDefaultDevice()
        mtkView.autoResizeDrawable = true
        mtkView.framebufferOnly = true
        mtkView.preferredFramesPerSecond = 60
        view.addSubview(mtkView)

        NSLayoutConstraint.activate([
            mtkView.topAnchor.constraint(equalTo: view.topAnchor),
            mtkView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            mtkView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mtkView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        if mtkView.device != nil {
            let r = CSMetalRenderer(metalKitView: mtkView)
            r.changeUpscaler(.linear, downscaler: .linear)
            renderer = r
            mtkView.delegate = r
        }

        setupGestures()
        attachDisplay(oldValue: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateViewportTransform()
        evaluateDisplayActivity()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateViewportTransform()
    }

    private func attachDisplay(oldValue: CSDisplay?) {
        guard isViewLoaded, let renderer else { return }
        if let display, oldValue === display, displaySizeObservation != nil {
            updateViewportTransform()
            return
        }
        if let oldValue, oldValue !== display {
            oldValue.removeRenderer(renderer)
        }
        displaySizeObservation?.invalidate()
        displaySizeObservation = nil
        placeholderProbeTimer?.invalidate()
        placeholderProbeTimer = nil
        reportGuestVideoActive(false)

        if let display {
            display.addRenderer(renderer)
            displaySizeObservation = display.observe(\.displaySize, options: [.initial, .new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.updateViewportTransform()
                    self?.evaluateDisplayActivity()
                }
            }
            updateViewportTransform()
            evaluateDisplayActivity()
            startPlaceholderProbeIfNeeded()
        }
    }

    private func reportGuestVideoActive(_ active: Bool) {
        guard hasDetectedGuestVideo != active else { return }
        hasDetectedGuestVideo = active
        onVideoActivityChanged?(active)
        if active {
            placeholderProbeTimer?.invalidate()
            placeholderProbeTimer = nil
        }
    }

    private func startPlaceholderProbeIfNeeded() {
        placeholderProbeTimer?.invalidate()
        guard display != nil, !hasDetectedGuestVideo else { return }
        placeholderProbeTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            self?.evaluateDisplayActivity()
        }
    }

    private func evaluateDisplayActivity() {
        guard let display else {
            reportGuestVideoActive(false)
            return
        }
        let guestSize = display.displaySize
        guard guestSize.width > 0, guestSize.height > 0 else {
            return
        }
        guard !hasDetectedGuestVideo else { return }
        display.screenshot { [weak self] screenshot in
            guard let self, let image = screenshot?.image, let cgImage = image.cgImage else { return }
            let isRealVideo = Self.isRealGuestOutputFrame(cgImage, guestSize: guestSize)
            DispatchQueue.main.async {
                if isRealVideo {
                    self.reportGuestVideoActive(true)
                }
            }
        }
    }

    /// Distinguishes real UEFI/Windows pixels from all-black frames and QEMU's centered monochrome placeholder.
    private static func isRealGuestOutputFrame(_ cgImage: CGImage, guestSize: CGSize) -> Bool {
        let width = 80
        let height = 60
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return false
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var nonBlackCount = 0
        var coloredCount = 0
        var outsideBannerCount = 0
        var litRowMask = UInt64(0)

        for y in 0..<height {
            var rowLit = false
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let r = Int(pixels[idx])
                let g = Int(pixels[idx + 1])
                let b = Int(pixels[idx + 2])
                let maxC = max(r, g, b)
                let minC = min(r, g, b)
                if maxC > 14 {
                    nonBlackCount += 1
                    rowLit = true
                    if maxC - minC > 18 {
                        coloredCount += 1
                    }
                    let inPlaceholderBanner = (x >= 15 && x <= 64 && y >= 23 && y <= 36)
                    if !inPlaceholderBanner {
                        outsideBannerCount += 1
                    }
                }
            }
            if rowLit {
                litRowMask |= (1 << y)
            }
        }

        if nonBlackCount == 0 {
            return false
        }
        if coloredCount >= 12 || outsideBannerCount >= 12 || litRowMask.nonzeroBitCount >= 8 {
            return true
        }
        let resizedFrom640x480 = abs(guestSize.width - 640) > 1 || abs(guestSize.height - 480) > 1
        return resizedFrom640x480 && nonBlackCount >= 12
    }

    private func updateViewportTransform() {
        guard let renderer, let display else { return }
        let guestSize = display.displaySize
        let viewBounds = mtkView.bounds.size
        guard guestSize.width > 0, guestSize.height > 0, viewBounds.width > 0, viewBounds.height > 0 else {
            return
        }
        let nativeScale = max(mtkView.contentScaleFactor, view.traitCollection.displayScale, 1.0)
        let drawableSize = mtkView.drawableSize
        let targetW = drawableSize.width > 0 ? drawableSize.width : (viewBounds.width * nativeScale)
        let targetH = drawableSize.height > 0 ? drawableSize.height : (viewBounds.height * nativeScale)
        guard targetW > 0, targetH > 0 else { return }

        // CSDisplay generates quad vertices centered at (0, 0), so CSMetalRenderer expects viewportOrigin = .zero.
        let pixelScale = min(targetW / guestSize.width, targetH / guestSize.height)
        renderer.viewportOrigin = .zero

        if !hasRenderedNonZeroDrawable || lastAppliedDrawableSize != CGSize(width: targetW, height: targetH) || lastAppliedGuestSize != guestSize {
            hasRenderedNonZeroDrawable = true
            lastAppliedDrawableSize = CGSize(width: targetW, height: targetH)
            lastAppliedGuestSize = guestSize
            if abs(renderer.viewportScale - pixelScale) < 0.0001 {
                renderer.viewportScale = pixelScale + 0.0005
            }
            renderer.viewportScale = pixelScale
            mtkView.setNeedsDisplay()
        }
    }

    private func syncMouseMode() {
        input?.requestMouseMode(touchMode == .trackpad)
    }

    private func guestPoint(from viewPoint: CGPoint) -> CGPoint? {
        guard let display else { return nil }
        let guestSize = display.displaySize
        let viewBounds = mtkView.bounds.size
        guard guestSize.width > 0, guestSize.height > 0, viewBounds.width > 0, viewBounds.height > 0 else {
            return nil
        }
        let scale = min(viewBounds.width / guestSize.width, viewBounds.height / guestSize.height)
        let scaledW = guestSize.width * scale
        let scaledH = guestSize.height * scale
        let originX = (viewBounds.width - scaledW) * 0.5
        let originY = (viewBounds.height - scaledH) * 0.5

        let gx = min(max((viewPoint.x - originX) / scale, 0), guestSize.width)
        let gy = min(max((viewPoint.y - originY) / scale, 0), guestSize.height)
        return CGPoint(x: gx, y: gy)
    }

    // MARK: - Gestures

    private func setupGestures() {
        let oneTap = UITapGestureRecognizer(target: self, action: #selector(handleOneTap(_:)))
        let twoTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoTap(_:)))
        twoTap.numberOfTouchesRequired = 2
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerScroll(_:)))
        scroll.minimumNumberOfTouches = 2
        scroll.maximumNumberOfTouches = 2

        mtkView.addGestureRecognizer(oneTap)
        mtkView.addGestureRecognizer(twoTap)
        mtkView.addGestureRecognizer(pan)
        mtkView.addGestureRecognizer(scroll)
    }

    @objc private func handleOneTap(_ gesture: UITapGestureRecognizer) {
        guard let input else { return }
        if touchMode == .direct, let pt = guestPoint(from: gesture.location(in: mtkView)) {
            input.sendMousePosition(.left, absolutePoint: pt)
            input.sendMousePosition([], absolutePoint: pt)
        } else {
            input.sendMouseButton(.left, mask: .left, pressed: true)
            input.sendMouseButton(.left, mask: [], pressed: false)
        }
    }

    @objc private func handleTwoTap(_ gesture: UITapGestureRecognizer) {
        guard let input else { return }
        if touchMode == .direct, let pt = guestPoint(from: gesture.location(in: mtkView)) {
            input.sendMousePosition(.right, absolutePoint: pt)
            input.sendMousePosition([], absolutePoint: pt)
        } else {
            input.sendMouseButton(.right, mask: .right, pressed: true)
            input.sendMouseButton(.right, mask: [], pressed: false)
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let input else { return }
        let loc = gesture.location(in: mtkView)
        switch gesture.state {
        case .began:
            lastTrackpadPoint = loc
            if touchMode == .direct, let pt = guestPoint(from: loc) {
                currentButtonMask = .left
                input.sendMousePosition(.left, absolutePoint: pt)
            }
        case .changed:
            if touchMode == .direct, let pt = guestPoint(from: loc) {
                input.sendMousePosition(.left, absolutePoint: pt)
            } else if let prev = lastTrackpadPoint {
                let dx = (loc.x - prev.x) * 1.4
                let dy = (loc.y - prev.y) * 1.4
                lastTrackpadPoint = loc
                input.sendMouseMotion(currentButtonMask, relativePoint: CGPoint(x: dx, y: dy))
            }
        case .ended, .cancelled, .failed:
            if touchMode == .direct, let pt = guestPoint(from: loc) {
                input.sendMousePosition([], absolutePoint: pt)
            }
            currentButtonMask = []
            lastTrackpadPoint = nil
        default:
            break
        }
    }

    @objc private func handleTwoFingerScroll(_ gesture: UIPanGestureRecognizer) {
        guard let input, gesture.state == .changed else { return }
        let delta = gesture.translation(in: mtkView)
        gesture.setTranslation(.zero, in: mtkView)
        if abs(delta.y) > 1 {
            input.sendMouseScroll(.smooth, buttonMask: currentButtonMask, dy: -delta.y * 0.4)
        }
    }

    // MARK: - Keyboard (Software & Hardware)

    func insertText(_ text: String) {
        sendString(text)
    }

    func deleteBackward() {
        tapKey(0x0E) // Backspace
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, let code = Self.hidToXT(key.keyCode) {
                input?.send(.press, code: Int32(code))
                handled = true
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            if let key = press.key, let code = Self.hidToXT(key.keyCode) {
                input?.send(.release, code: Int32(code))
                handled = true
            }
        }
        if !handled {
            super.pressesEnded(presses, with: event)
        }
    }

    func tapKey(_ scancode: Int) {
        input?.send(.press, code: Int32(scancode))
        input?.send(.release, code: Int32(scancode))
    }

    func sendChord(_ scancodes: [Int]) {
        guard let input else { return }
        for code in scancodes {
            input.send(.press, code: Int32(code))
        }
        for code in scancodes.reversed() {
            input.send(.release, code: Int32(code))
        }
    }

    func sendString(_ text: String) {
        for ch in text {
            guard let (scancode, needsShift) = Self.charToXT(ch) else { continue }
            if needsShift {
                input?.send(.press, code: 0x2A)
            }
            tapKey(scancode)
            if needsShift {
                input?.send(.release, code: 0x2A)
            }
        }
    }

    private static func charToXT(_ ch: Character) -> (Int, Bool)? {
        switch ch {
        case "\n", "\r": return (0x1C, false)
        case "\t": return (0x0F, false)
        case " ": return (0x39, false)
        case "\\": return (0x2B, false)
        case "|": return (0x2B, true)
        case "/": return (0x35, false)
        case "?": return (0x35, true)
        case "-": return (0x0C, false)
        case "_": return (0x0C, true)
        case "=": return (0x0D, false)
        case "+": return (0x0D, true)
        case ".": return (0x34, false)
        case ",": return (0x33, false)
        case ":": return (0x27, true)
        case ";": return (0x27, false)
        case "'": return (0x28, false)
        case "\"": return (0x28, true)
        case "1": return (0x02, false)
        case "2": return (0x03, false)
        case "3": return (0x04, false)
        case "4": return (0x05, false)
        case "5": return (0x06, false)
        case "6": return (0x07, false)
        case "7": return (0x08, false)
        case "8": return (0x09, false)
        case "9": return (0x0A, false)
        case "0": return (0x0B, false)
        default:
            let lower = String(ch).lowercased()
            let shift = String(ch) != lower
            let map: [String: Int] = [
                "a": 0x1E, "b": 0x30, "c": 0x2E, "d": 0x20, "e": 0x12, "f": 0x21,
                "g": 0x22, "h": 0x23, "i": 0x17, "j": 0x24, "k": 0x25, "l": 0x26,
                "m": 0x32, "n": 0x31, "o": 0x18, "p": 0x19, "q": 0x10, "r": 0x13,
                "s": 0x1F, "t": 0x14, "u": 0x16, "v": 0x2F, "w": 0x11, "x": 0x2D,
                "y": 0x15, "z": 0x2C
            ]
            return map[lower].map { ($0, shift) }
        }
    }

    private static func hidToXT(_ hid: UIKeyboardHIDUsage) -> Int? {
        switch hid {
        case .keyboardA: return 0x1E
        case .keyboardB: return 0x30
        case .keyboardC: return 0x2E
        case .keyboardD: return 0x20
        case .keyboardE: return 0x12
        case .keyboardF: return 0x21
        case .keyboardG: return 0x22
        case .keyboardH: return 0x23
        case .keyboardI: return 0x17
        case .keyboardJ: return 0x24
        case .keyboardK: return 0x25
        case .keyboardL: return 0x26
        case .keyboardM: return 0x32
        case .keyboardN: return 0x31
        case .keyboardO: return 0x18
        case .keyboardP: return 0x19
        case .keyboardQ: return 0x10
        case .keyboardR: return 0x13
        case .keyboardS: return 0x1F
        case .keyboardT: return 0x14
        case .keyboardU: return 0x16
        case .keyboardV: return 0x2F
        case .keyboardW: return 0x11
        case .keyboardX: return 0x2D
        case .keyboardY: return 0x15
        case .keyboardZ: return 0x2C
        case .keyboard1: return 0x02
        case .keyboard2: return 0x03
        case .keyboard3: return 0x04
        case .keyboard4: return 0x05
        case .keyboard5: return 0x06
        case .keyboard6: return 0x07
        case .keyboard7: return 0x08
        case .keyboard8: return 0x09
        case .keyboard9: return 0x0A
        case .keyboard0: return 0x0B
        case .keyboardReturnOrEnter: return 0x1C
        case .keyboardEscape: return 0x01
        case .keyboardDeleteOrBackspace: return 0x0E
        case .keyboardTab: return 0x0F
        case .keyboardSpacebar: return 0x39
        case .keyboardHyphen: return 0x0C
        case .keyboardEqualSign: return 0x0D
        case .keyboardOpenBracket: return 0x1A
        case .keyboardCloseBracket: return 0x1B
        case .keyboardBackslash: return 0x2B
        case .keyboardSemicolon: return 0x27
        case .keyboardQuote: return 0x28
        case .keyboardGraveAccentAndTilde: return 0x29
        case .keyboardComma: return 0x33
        case .keyboardPeriod: return 0x34
        case .keyboardSlash: return 0x35
        case .keyboardCapsLock: return 0x3A
        case .keyboardF1: return 0x3B
        case .keyboardF2: return 0x3C
        case .keyboardF3: return 0x3D
        case .keyboardF4: return 0x3E
        case .keyboardF5: return 0x3F
        case .keyboardF6: return 0x40
        case .keyboardF7: return 0x41
        case .keyboardF8: return 0x42
        case .keyboardF9: return 0x43
        case .keyboardF10: return 0x44
        case .keyboardF11: return 0x57
        case .keyboardF12: return 0x58
        case .keyboardLeftControl: return 0x1D
        case .keyboardLeftShift: return 0x2A
        case .keyboardLeftAlt: return 0x38
        case .keyboardLeftGUI: return 0x15B
        case .keyboardRightShift: return 0x36
        case .keyboardRightControl: return 0x11D
        case .keyboardRightAlt: return 0x138
        case .keyboardUpArrow: return 0x148
        case .keyboardDownArrow: return 0x150
        case .keyboardLeftArrow: return 0x14B
        case .keyboardRightArrow: return 0x14D
        case .keyboardDeleteForward: return 0x153
        default: return nil
        }
    }
}

struct MetalDisplayRepresentable: UIViewControllerRepresentable {
    let display: CSDisplay?
    let input: CSInput?
    let touchMode: WinPadTouchMode
    @Binding var controllerRef: WinPadDisplayController?
    var onVideoActivityChanged: ((Bool) -> Void)?

    func makeUIViewController(context: Context) -> WinPadDisplayController {
        let vc = WinPadDisplayController()
        vc.onVideoActivityChanged = onVideoActivityChanged
        DispatchQueue.main.async {
            controllerRef = vc
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: WinPadDisplayController, context: Context) {
        uiViewController.onVideoActivityChanged = onVideoActivityChanged
        uiViewController.display = display
        uiViewController.input = input
        uiViewController.touchMode = touchMode
    }
}
