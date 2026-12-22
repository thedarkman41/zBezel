import AppKit
import ApplicationServices
import CoreGraphics
import UniformTypeIdentifiers

/// The pill that follows the Mac pointer while a PC→Mac drag copies.
@MainActor
final class MacDragGhost {
    private let panel: NSPanel
    private let iconView = NSImageView()
    private let labelField = NSTextField(labelWithString: "")
    private let progressIndicator = NSProgressIndicator()
    private var followTimer: Timer?

    init(label: String) {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 48))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.90).cgColor
        content.layer?.cornerRadius = 12

        iconView.image = NSWorkspace.shared.icon(for: UTType.data)
        iconView.imageScaling = .scaleProportionallyDown
        iconView.frame = NSRect(x: 12, y: 14, width: 20, height: 20)

        labelField.stringValue = label
        labelField.textColor = .white
        labelField.font = .systemFont(ofSize: 13)
        labelField.lineBreakMode = .byTruncatingTail
        labelField.frame = NSRect(x: 40, y: 19, width: 205, height: 17)

        progressIndicator.style = .bar
        progressIndicator.isIndeterminate = true
        progressIndicator.minValue = 0
        progressIndicator.maxValue = 1
        progressIndicator.controlSize = .mini
        progressIndicator.frame = NSRect(x: 40, y: 8, width: 205, height: 4)

        content.addSubview(iconView)
        content.addSubview(labelField)
        content.addSubview(progressIndicator)

        panel = NSPanel(contentRect: content.frame, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.contentView = content
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
    }

    func show() {
        panel.alphaValue = 1
        progressIndicator.startAnimation(nil)
        panel.orderFrontRegardless()
        startFollowing()
    }

    func setProgress(landedBytes: Int, totalBytes: Int) {
        if totalBytes <= 0 {
            progressIndicator.isIndeterminate = true
            progressIndicator.startAnimation(nil)
        } else {
            progressIndicator.stopAnimation(nil)
            progressIndicator.isIndeterminate = false
            progressIndicator.doubleValue = min(1, max(0, Double(landedBytes) / Double(totalBytes)))
        }
    }

    func setLabel(_ label: String) { labelField.stringValue = label }

    func finish(text: String, after delay: TimeInterval) {
        stopFollowing()
        setLabel(text)
        progressIndicator.stopAnimation(nil)
        progressIndicator.isHidden = true
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, delay)) {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self.panel.animator().alphaValue = 0
            }, completionHandler: { MainActor.assumeIsolated { self.close() } })
        }
    }

    func close() {
        stopFollowing()
        panel.orderOut(nil)
        panel.close()
    }

    func stopFollowing() {
        followTimer?.invalidate()
        followTimer = nil
    }

    private func startFollowing() {
        guard followTimer == nil else { return }
        updatePosition()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePosition() }
        }
        followTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updatePosition() {
        let p = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? .zero
        let width = panel.frame.width
        let height = panel.frame.height
        let desiredX = p.x + 14
        let desiredY = p.y - height - 14
        let x = min(max(desiredX, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(desiredY, visibleFrame.minY), visibleFrame.maxY - height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

/// What folder is under the Mac pointer: a Finder window's folder, or the Desktop.
@MainActor
enum MacDropResolver {
    static func folderUnderPointer() -> URL? {
        let mouse = NSEvent.mouseLocation
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let point = CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }

        for window in windows {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.contains(point),
                  let owner = window[kCGWindowOwnerName as String] as? String
            else { continue }
            guard owner == "Finder" else { return nil }
            guard isAccessibilityTrusted() else { return nil }
            if let pid = window[kCGWindowOwnerPID as String] as? NSNumber,
               let url = finderFolderAtPoint(pid: pid.int32Value, point: point),
               isExistingDirectory(url) { return url }
            return nil
        }
        return desktopDirectory()
    }

    static func isAccessibilityTrusted() -> Bool { AXIsProcessTrusted() }

    private static func finderFolderAtPoint(pid: pid_t, point: CGPoint) -> URL? {
        let app = AXUIElementCreateApplication(pid)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success,
              var current = element else { return nil }
        for _ in 0..<64 {
            var doc: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXDocumentAttribute as CFString, &doc) == .success,
               let s = doc as? String {
                let url = URL(string: s).flatMap { $0.isFileURL ? $0 : nil }
                    ?? (s.hasPrefix("file://")
                        ? String(s.dropFirst("file://".count)).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: "file://" + $0) }
                        : nil)
                    ?? (s.hasPrefix("/") ? URL(fileURLWithPath: s) : nil)
                if let url, url.isFileURL { return url }
            }
            var role: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &role) == .success,
               let r = role as? String, r == (kAXWindowRole as String) { return nil }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let p = parent, CFGetTypeID(p) == AXUIElementGetTypeID() else { return nil }
            current = p as! AXUIElement
        }
        return nil
    }

    private static func desktopDirectory() -> URL? {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            .flatMap { isExistingDirectory($0) ? $0 : nil }
    }

    private static func isExistingDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
