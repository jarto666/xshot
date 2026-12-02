import AppKit
import Carbon.HIToolbox
import ImageIO
import UniformTypeIdentifiers

// MARK: - Settings

enum Settings {
    private static let d = UserDefaults.standard

    static func registerDefaults() {
        d.register(defaults: [
            "mic": false, "systemAudio": true, "clicks": true, "camera": false, "copyAfterCapture": true,
            "stackOnRight": true, "stackTimeout": 8.0, "magnifier": false,
        ])
    }

    static var mic: Bool { get { d.bool(forKey: "mic") } set { d.set(newValue, forKey: "mic") } }
    static var systemAudio: Bool { get { d.bool(forKey: "systemAudio") } set { d.set(newValue, forKey: "systemAudio") } }
    static var clicks: Bool { get { d.bool(forKey: "clicks") } set { d.set(newValue, forKey: "clicks") } }
    static var camera: Bool { get { d.bool(forKey: "camera") } set { d.set(newValue, forKey: "camera") } }
    static var magnifier: Bool { d.bool(forKey: "magnifier") }
    static var stackOnRight: Bool { d.bool(forKey: "stackOnRight") }
    /// Seconds a card stays in the corner; 0 keeps it until dismissed.
    static var stackTimeout: Double { d.double(forKey: "stackTimeout") }
    static var copyAfterCapture: Bool {
        get { d.bool(forKey: "copyAfterCapture") } set { d.set(newValue, forKey: "copyAfterCapture") }
    }
}

// MARK: - Global hotkeys (Carbon: no Accessibility permission needed)

final class HotKeyCenter {
    static let shared = HotKeyCenter()
    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var nextID: UInt32 = 1

    private init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            HotKeyCenter.shared.handlers[hk.id]?()
            return noErr
        }, 1, &spec, nil, nil)
    }

    @discardableResult
    func register(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) -> UInt32 {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers),
                                         EventHotKeyID(signature: OSType(0x5853_4854), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
            handlers[id] = handler
        }
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs[id] { UnregisterEventHotKey(ref) }
        refs[id] = nil
        handlers[id] = nil
    }
}

// MARK: - Layout-independent keys

extension NSEvent {
    private static let usKeys: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g", 6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q",
        13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
        24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "o", 32: "u", 33: "[", 34: "i",
        35: "p", 37: "l", 38: "j", 39: "'", 40: "k", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "n", 46: "m",
        47: ".", 50: "`",
    ]

    /// The key by its position on the keyboard, as a US layout names it. Shortcuts must go by this:
    /// the typed character is "с" instead of "c" on a Russian layout, and so on for every other one.
    var usKey: String? { Self.usKeys[keyCode] }
}

// MARK: - Permissions

enum Permissions {
    static func ensureScreenCapture() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        let alert = NSAlert()
        alert.messageText = "XShot needs Screen Recording permission"
        alert.informativeText = "Turn on XShot in System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch XShot."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }
}

func showError(_ title: String, _ error: Error? = nil) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    if let error { alert.informativeText = error.localizedDescription }
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
}

// MARK: - Geometry / screens

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    /// Origin of this screen in global CG coordinates (top-left origin).
    var cgOrigin: CGPoint { CGDisplayBounds(displayID).origin }

    static var withMouse: NSScreen {
        let p = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(p) } ?? main ?? screens[0]
    }

    /// Converts a screen-local rect with top-left origin into global Cocoa coordinates.
    func cocoaRect(fromLocalTopLeft r: CGRect) -> CGRect {
        CGRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }
}

extension CGRect {
    init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

// MARK: - Image IO

enum ImageFiles {
    static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    @discardableResult
    static func write(_ image: CGImage, to url: URL, type: UTType = .png, quality: CGFloat = 0.8) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            return false
        }
        let props = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, image, props)
        return CGImageDestinationFinalize(dest)
    }

    static func thumbnail(of image: CGImage, maxSide: CGFloat = 520) -> CGImage? {
        let scale = min(1, maxSide / CGFloat(max(image.width, image.height)))
        let w = max(1, Int(CGFloat(image.width) * scale)), h = max(1, Int(CGFloat(image.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

/// A click-through window that outlines a screen area (recording / scroll capture).
enum BorderWindow {
    static func make(screen: NSScreen, localRect: CGRect, color: NSColor) -> NSWindow {
        let frame = screen.cocoaRect(fromLocalTopLeft: localRect).insetBy(dx: -4, dy: -4)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isReleasedWhenClosed = false
        let v = NSView(frame: CGRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        v.layer?.borderColor = color.cgColor
        v.layer?.borderWidth = 2
        v.layer?.cornerRadius = 3
        w.contentView = v
        return w
    }
}
