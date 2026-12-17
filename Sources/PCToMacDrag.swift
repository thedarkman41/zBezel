import AppKit

/// PC→Mac drag-and-drop copy: the mirror of the Mac→PC drag.
///
/// A pointer that comes home over a box's left edge with the left button still
/// held is a drag coming home. Windows cannot show an outside observer a live
/// OLE payload, so the dragged set is inferred from the box (item under the
/// pointer, else the foreground Explorer/Desktop selection) through
/// `client dragfiles`, pulled to a per-drag Mac staging folder by a Mac-initiated
/// scp, and moved into the Finder folder / Desktop under the pointer on release.
/// A live Finder drop cannot be injected, so this lands the files rather than
/// dropping them into a running app.
@MainActor
final class PCToMacDrag {
    static let shared = PCToMacDrag()

    private var stage: String?
    private var ghost: MacDragGhost?
    private var watch: Timer?
    private var escMonitor: Any?
    private var started = Date()
    private var files: [String] = []
    private var label = ""
    private var copied = false
    private var copyOK = false
    private var releaseFolder: URL?
    private var released = false
    private var stillHome: () -> Bool = { true }

    private init() { MacDragReceive.sweepOld() }

    /// Called from the return crossing, after the pointer has been put back on the
    /// Mac. Returns true when a drag was recognised (button held); the caller has
    /// nothing more to do. `cancelBoxDrag` ends the drag on the box so its button
    /// is not left held with nobody to release it.
    @discardableResult
    func begin(host: String, exePath: String, hostName: String,
               cancelBoxDrag: () -> Void, stillHome: @escaping () -> Bool) -> Bool {
        guard CGEventSource.buttonState(.hidSystemState, button: .left) else { return false }
        if let old = stage { abandon(old, why: "a new drag came home before the last finished") }

        let id = "pz" + String(UInt64(Date().timeIntervalSince1970 * 1000))
        stage = id
        self.stillHome = stillHome
        started = Date()
        copied = false; copyOK = false; released = false; releaseFolder = nil; files = []
        label = "from \(hostName)"
        KVMLog.write("PC→Mac drag \(id) came home from \(host): button held at the crossing")

        // End the drag on the box. Escape cancels an Explorer OLE drag; the button
        // up follows so the box is not left thinking it is held.
        cancelBoxDrag()

        let g = MacDragGhost(label: "Reading selection on \(hostName)…")
        g.show()
        ghost = g
        installWatch()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let paths = MacDragReceive.queryFiles(host: host, exePath: exePath)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.resolved(id, host: host, paths: paths) } }
        }
        return true
    }

    private func resolved(_ id: String, host: String, paths: [String]) {
        guard stage == id else { return }
        guard !paths.isEmpty else {
            KVMLog.write("PC→Mac drag \(id) abandoned: \(host) reported no selection")
            finishUI(id, text: "Nothing to carry — select a file on \(host) first", discardStage: true)
            return
        }
        files = paths
        let names = paths.map { ($0 as NSString).lastPathComponent.split(separator: "\\").last.map(String.init) ?? $0 }
        label = paths.count == 1 ? names[0] : "\(paths.count) items"
        ghost?.setLabel(label)
        KVMLog.write("PC→Mac drag \(id) carries \(paths.count) file(s) from \(host): \(names.joined(separator: ", "))")

        MacDragReceive.receive(host: host, files: paths, stage: id,
            total: { _ in },
            progress: { [weak self] bytes in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard self?.stage == id else { return }
                    self?.ghost?.setProgress(landedBytes: Int(bytes), totalBytes: 0)
                } }
            },
            done: { [weak self] ok, message, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.copyDone(id, ok: ok, message: message) } }
            })
    }

    private func copyDone(_ id: String, ok: Bool, message: String) {
        guard stage == id else { return }   // abandoned: cancel() already cleaned up
        copied = true
        copyOK = ok
        if !ok {
            KVMLog.write("PC→Mac drag \(id) failed: \(message)")
            finishUI(id, text: message, discardStage: true)
            return
        }
        ghost?.setProgress(landedBytes: 1, totalBytes: 1)
        if released { deliver(id) }
    }

    // MARK: release / abandon

    private func installWatch() {
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        watch = t
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.keyCode == 53 {
                MainActor.assumeIsolated {
                    if let id = self?.stage { self?.abandon(id, why: "Escape pressed") }
                }
            }
        }
    }

    private func removeWatch() {
        watch?.invalidate(); watch = nil
        if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
    }

    private func tick() {
        guard let id = stage, !released else { return }
        if !stillHome() { abandon(id, why: "the pointer went back to the box before release"); return }
        if Date().timeIntervalSince(started) > 600 { abandon(id, why: "no release within 10 minutes"); return }
        if !CGEventSource.buttonState(.hidSystemState, button: .left) {
            released = true
            ghost?.stopFollowing()
            releaseFolder = MacDropResolver.folderUnderPointer()
            KVMLog.write("PC→Mac drag \(id) released over "
                         + (releaseFolder?.path ?? "nothing resolvable"))
            if copied { if copyOK { deliver(id) } }
            else { ghost?.setLabel("Finishing copy of \(label)…") }
        }
    }

    private func deliver(_ id: String) {
        guard stage == id else { return }
        if let folder = releaseFolder {
            let moved = MacDragReceive.deliver(stage: id, to: folder)
            KVMLog.write("PC→Mac drag \(id) delivered \(moved.count) item(s) to \(folder.path)")
            finishUI(id, text: moved.isEmpty ? "Could not place the files"
                                             : "Copied to \(folder.lastPathComponent)",
                     discardStage: false)
        } else {
            let kept = MacDragReceive.incomingRoot.appendingPathComponent(id).path
            KVMLog.write("PC→Mac drag \(id): nothing resolvable under the pointer; kept in \(kept)")
            finishUI(id, text: "No folder under the pointer — kept in Caches/zBezel/incoming/\(id)",
                     discardStage: false, hold: 5)
        }
    }

    func abandon(_ id: String, why: String) {
        guard stage == id else { return }
        KVMLog.write("PC→Mac drag \(id) abandoned: \(why)")
        MacDragReceive.cancel(stage: id)
        MacDragReceive.discard(stage: id)
        finishUI(id, text: "Drag cancelled", discardStage: true, hold: 0.6)
    }

    private func finishUI(_ id: String, text: String, discardStage: Bool, hold: TimeInterval = 1.8) {
        guard stage == id else { return }
        if discardStage { MacDragReceive.discard(stage: id) }
        removeWatch()
        ghost?.finish(text: text, after: hold)
        ghost = nil
        stage = nil
    }
}
