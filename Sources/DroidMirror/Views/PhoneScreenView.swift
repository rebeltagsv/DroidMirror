import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Pure geometry helper to map AppKit view coordinates (origin bottom-left) onto aspect-fit Android screen coordinates (origin top-left).
public enum VideoCoordinateMapper {
    public struct PointResult: Equatable, Sendable {
        public let x: Int32
        public let y: Int32
    }

    public static func aspectFitRect(videoWidth: Int, videoHeight: Int, in containerSize: CGSize) -> CGRect {
        guard videoWidth > 0, videoHeight > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let videoAspect = CGFloat(videoWidth) / CGFloat(videoHeight)
        let containerAspect = containerSize.width / containerSize.height

        if videoAspect > containerAspect {
            let width = containerSize.width
            let height = width / videoAspect
            let y = (containerSize.height - height) / 2.0
            return CGRect(x: 0, y: y, width: width, height: height)
        } else {
            let height = containerSize.height
            let width = height * videoAspect
            let x = (containerSize.width - width) / 2.0
            return CGRect(x: x, y: 0, width: width, height: height)
        }
    }

    public static func mapAppKitPoint(
        _ point: CGPoint,
        in containerSize: CGSize,
        videoWidth: Int,
        videoHeight: Int
    ) -> PointResult? {
        guard videoWidth > 0, videoHeight > 0 else { return nil }
        let fitRect = aspectFitRect(videoWidth: videoWidth, videoHeight: videoHeight, in: containerSize)
        guard fitRect.width > 0, fitRect.height > 0 else { return nil }

        let relX = max(0.0, min(1.0, (point.x - fitRect.minX) / fitRect.width))
        // AppKit origin is bottom-left; Android origin is top-left.
        let relYFromBottom = max(0.0, min(1.0, (point.y - fitRect.minY) / fitRect.height))
        let relY = 1.0 - relYFromBottom

        let mappedX = Int32(min(Double(videoWidth - 1), max(0.0, relX * Double(videoWidth))))
        let mappedY = Int32(min(Double(videoHeight - 1), max(0.0, relY * Double(videoHeight))))
        return PointResult(x: mappedX, y: mappedY)
    }
}

/// Interactive AppKit/SwiftUI canvas rendering the live Android display and forwarding mouse, trackpad, keyboard, and file drops.
public struct PhoneScreenView: NSViewRepresentable {
    @ObservedObject public var session: ScrcpySession
    public var onFilesDropped: ([URL]) -> Void
    @Binding public var isDragTargeted: Bool

    public init(
        session: ScrcpySession,
        isDragTargeted: Binding<Bool>,
        onFilesDropped: @escaping ([URL]) -> Void
    ) {
        self.session = session
        self._isDragTargeted = isDragTargeted
        self.onFilesDropped = onFilesDropped
    }

    public func makeNSView(context: Context) -> InteractiveDisplayNSView {
        let view = InteractiveDisplayNSView()
        view.onAttachLayer = { layer in
            session.attachDisplayLayer(layer)
        }
        view.onSessionMessage = { msg in
            session.send(msg)
        }
        view.onClipboardPasteShortcut = {
            session.syncMacClipboardToAndroid(paste: true)
        }
        view.onFilesDropped = onFilesDropped
        view.onDragHighlightChanged = { highlighted in
            DispatchQueue.main.async {
                isDragTargeted = highlighted
            }
        }
        session.attachDisplayLayer(view.displayLayer)
        return view
    }

    public func updateNSView(_ nsView: InteractiveDisplayNSView, context: Context) {
        nsView.videoWidth = session.stats.videoWidth
        nsView.videoHeight = session.stats.videoHeight
        nsView.onFilesDropped = onFilesDropped
        nsView.onSessionMessage = { msg in
            session.send(msg)
        }
        nsView.onClipboardPasteShortcut = {
            session.syncMacClipboardToAndroid(paste: true)
        }
    }
}

public final class InteractiveDisplayNSView: NSView {
    public let displayLayer = AVSampleBufferDisplayLayer()

    var videoWidth: Int = 0
    var videoHeight: Int = 0
    var onAttachLayer: ((AVSampleBufferDisplayLayer) -> Void)?
    var onSessionMessage: ((ScrcpyControlMessage) -> Void)?
    var onClipboardPasteShortcut: (() -> Void)?
    var onFilesDropped: (([URL]) -> Void)?
    var onDragHighlightChanged: ((Bool) -> Void)?

    private var isLeftMouseDown = false

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(displayLayer)

        registerForDraggedTypes([.fileURL])
    }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }

    public override var acceptsFirstResponder: Bool { true }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        onAttachLayer?(displayLayer)
    }

    // MARK: - Mouse & Trackpad Events

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isLeftMouseDown = true
        sendTouch(action: .down, event: event, pressure: 1.0)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isLeftMouseDown else { return }
        sendTouch(action: .move, event: event, pressure: 1.0)
    }

    public override func mouseUp(with event: NSEvent) {
        guard isLeftMouseDown else { return }
        isLeftMouseDown = false
        sendTouch(action: .up, event: event, pressure: 0.0)
    }

    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSessionMessage?(.backOrScreenOn(action: .down))
    }

    public override func rightMouseUp(with event: NSEvent) {
        onSessionMessage?(.backOrScreenOn(action: .up))
    }

    public override func scrollWheel(with event: NSEvent) {
        let localPoint = convert(event.locationInWindow, from: nil)
        guard let mapped = VideoCoordinateMapper.mapAppKitPoint(
            localPoint,
            in: bounds.size,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        ) else { return }

        let multiplier: Float = event.hasPreciseScrollingDeltas ? 0.08 : 1.0
        let hScroll = Float(event.scrollingDeltaX) * multiplier
        let vScroll = Float(event.scrollingDeltaY) * multiplier
        guard abs(hScroll) > 0.001 || abs(vScroll) > 0.001 else { return }

        onSessionMessage?(.injectScroll(
            x: mapped.x,
            y: mapped.y,
            screenWidth: UInt16(clamping: videoWidth),
            screenHeight: UInt16(clamping: videoHeight),
            hScroll: hScroll,
            vScroll: vScroll,
            buttons: .none
        ))
    }

    private func sendTouch(
        action: AndroidMotionEventAction,
        event: NSEvent,
        pressure: Float
    ) {
        let localPoint = convert(event.locationInWindow, from: nil)
        guard let mapped = VideoCoordinateMapper.mapAppKitPoint(
            localPoint,
            in: bounds.size,
            videoWidth: videoWidth,
            videoHeight: videoHeight
        ) else { return }

        onSessionMessage?(.injectTouch(
            action: action,
            pointerID: ScrcpyProtocol.pointerIDGenericFinger,
            x: mapped.x,
            y: mapped.y,
            screenWidth: UInt16(clamping: videoWidth),
            screenHeight: UInt16(clamping: videoHeight),
            pressure: pressure,
            actionButton: .none,
            buttons: .none
        ))
    }

    // MARK: - Keyboard Events

    public override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.command) {
            handleCommandShortcut(event)
            return
        }

        if let specialKey = AndroidKeyCode.fromMacVirtualKey(event.keyCode) {
            let meta = AndroidMetaState.from(flags)
            onSessionMessage?(.injectKeycode(
                action: .down,
                keycode: specialKey,
                repeatCount: event.isARepeat ? 1 : 0,
                metaState: meta
            ))
            return
        }

        if let chars = event.characters, !chars.isEmpty,
           !flags.contains(.control),
           chars.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) {
            onSessionMessage?(.injectText(chars))
        }
    }

    public override func keyUp(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { return }

        if let specialKey = AndroidKeyCode.fromMacVirtualKey(event.keyCode) {
            let meta = AndroidMetaState.from(flags)
            onSessionMessage?(.injectKeycode(
                action: .up,
                keycode: specialKey,
                repeatCount: 0,
                metaState: meta
            ))
        }
    }

    private func handleCommandShortcut(_ event: NSEvent) {
        let char = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (char, event.keyCode) {
        case ("c", _):
            onSessionMessage?(.getClipboard(copyKey: .copy))
        case ("x", _):
            onSessionMessage?(.getClipboard(copyKey: .cut))
        case ("v", _):
            onClipboardPasteShortcut?()
        case ("a", _):
            tapKey(.a, meta: .ctrlOn)
        case ("z", _):
            tapKey(.z, meta: .ctrlOn)
        case ("h", _):
            tapKey(.home)
        case ("s", _):
            tapKey(.appSwitch)
        case ("l", _):
            tapKey(.power)
        case (_, 51): // Cmd + Backspace -> Back
            tapKey(.back)
        default:
            break
        }
    }

    private func tapKey(_ code: AndroidKeyCode, meta: AndroidMetaState = .none) {
        onSessionMessage?(.injectKeycode(action: .down, keycode: code, repeatCount: 0, metaState: meta))
        onSessionMessage?(.injectKeycode(action: .up, keycode: code, repeatCount: 0, metaState: meta))
    }

    // MARK: - Drag & Drop Files / APKs

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) else {
            return []
        }
        onDragHighlightChanged?(true)
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragHighlightChanged?(false)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onDragHighlightChanged?(false)
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL], !urls.isEmpty else {
            return false
        }
        onFilesDropped?(urls)
        return true
    }
}
