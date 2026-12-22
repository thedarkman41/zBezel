import AppKit
import Darwin

/// PC→Mac drag: files pulled FROM a Windows box onto the Mac.
///
/// The mirror of `DragTransfer`. The Mac initiates every connection (scp pulls;
/// nothing dials in), the copy lands in a per-drag staging folder under
/// ~/Library/Caches/zBezel/incoming, and `deliver` moves it to the folder under
/// the pointer on release. A live Finder drop cannot be injected, same limit as
/// Mac→PC.
enum MacDragReceive {
    static var incomingRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/zBezel/incoming", isDirectory: true)
    }

    private final class Run {
        let done: (Bool, String, [URL]) -> Void
        var process: Process?
        var launched = false
        var cancelled = false
        var finished = false
        init(done: @escaping (Bool, String, [URL]) -> Void) { self.done = done }
    }

    private static let lock = NSLock()
    private static var runs: [String: Run] = [:]

    /// Parse the agent's `{"ok":true,"files":[...]}` line.
    static func parseFiles(_ data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["ok"] as? Bool == true,
              let files = object["files"] as? [String]
        else { return [] }
        return files
    }

    /// Ask the box for its foreground selection. Blocking; call off the main thread.
    static func queryFiles(host: String, exePath: String) -> [String] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                             "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
                             host, "& \"\(exePath)\" client dragfiles"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return [] }
            return parseFiles(data)
        } catch { return [] }
    }

    /// Pull `files` into incomingRoot/<stage>. Callbacks may run on any thread.
    static func receive(host: String, files: [String], stage: String,
                        total: @escaping (Int64) -> Void,
                        progress: @escaping (Int64) -> Void,
                        done: @escaping (Bool, String, [URL]) -> Void) {
        let run = Run(done: done)
        lock.lock(); runs[stage] = run; lock.unlock()
        total(0)
        DispatchQueue.global(qos: .utility).async {
            let directory = incomingRoot.appendingPathComponent(stage, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                finish(stage: stage, ok: false, message: error.localizedDescription, urls: [])
                return
            }
            let timer = DispatchSource.makeTimerSource(
                queue: DispatchQueue(label: "MacDragReceive.progress.\(stage)"))
            timer.schedule(deadline: .now(), repeating: .milliseconds(250))
            timer.setEventHandler { progress(logicalSize(of: directory)) }
            timer.resume()

            for path in files {
                lock.lock(); let stop = run.cancelled || run.finished; lock.unlock()
                if stop { break }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/scp")
                process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                                     "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3", "-r",
                                     "\(host):\(scpRemotePath(path))", directory.path]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                lock.lock()
                if run.cancelled || run.finished { lock.unlock(); break }
                run.process = process
                run.launched = false
                lock.unlock()
                do { try process.run() } catch {
                    lock.lock(); run.process = nil; run.launched = false
                    let cancelled = run.cancelled; let was = run.cancelled || run.finished; lock.unlock()
                    timer.cancel()
                    if cancelled { discard(stage: stage) }
                    if !was {
                        finish(stage: stage, ok: false,
                               message: "could not copy \((path as NSString).lastPathComponent): \(error.localizedDescription)",
                               urls: [])
                    }
                    return
                }
                lock.lock()
                run.launched = true
                let stopAfterLaunch = run.cancelled || run.finished
                lock.unlock()
                if stopAfterLaunch {
                    process.terminate()
                    process.waitUntilExit()
                    break
                }
                process.waitUntilExit()
                lock.lock(); run.process = nil; run.launched = false; let was = run.cancelled || run.finished; lock.unlock()
                if was { break }
                guard process.terminationStatus == 0 else {
                    timer.cancel()
                    finish(stage: stage, ok: false,
                           message: "copy failed: \(path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path)",
                           urls: [])
                    return
                }
            }
            timer.cancel()
            lock.lock()
            let cancelled = run.cancelled
            let finished = run.finished
            lock.unlock()
            if cancelled { discard(stage: stage) }
            let was = cancelled || finished
            if !was { finish(stage: stage, ok: true, message: "", urls: topLevelItems(in: directory)) }
        }
    }

    /// Stop the copy. The run's own worker thread performs the discard once it
    /// unwinds; this only signals termination. Calls `done(false, "abandoned", [])`
    /// once. Returns true when a live run existed (its worker owns the cleanup).
    @discardableResult static func cancel(stage: String) -> Bool {
        lock.lock()
        guard let run = runs[stage], !run.finished else { lock.unlock(); return false }
        run.cancelled = true
        run.finished = true
        let process = run.process
        let launched = run.launched
        runs.removeValue(forKey: stage)
        lock.unlock()
        run.done(false, "abandoned", [])
        DispatchQueue.global(qos: .utility).async {
            guard launched, let process else { return }
            if process.isRunning { process.terminate() }
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning && process.processIdentifier > 0 {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        return true
    }

    /// Move the staged items into `destinationFolder`; never overwrites.
    static func deliver(stage: String, to destinationFolder: URL) -> (moved: [URL], remaining: Int) {
        let manager = FileManager.default
        let source = incomingRoot.appendingPathComponent(stage, isDirectory: true)
        guard let items = try? manager.contentsOfDirectory(
            at: source, includingPropertiesForKeys: nil, options: []) else { return ([], 0) }
        var moved: [URL] = []
        var remaining = 0
        for item in items {
            var target = uniqueURL(for: item, in: destinationFolder)
            do {
                try manager.moveItem(at: item, to: target)
                moved.append(target)
            } catch {
                let nsError = error as NSError
                if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteFileExistsError)
                    || manager.fileExists(atPath: target.path) {
                    target = uniqueURL(for: item, in: destinationFolder)
                    do {
                        try manager.moveItem(at: item, to: target)
                        moved.append(target)
                    } catch {
                        remaining += 1
                    }
                } else {
                    remaining += 1
                }
            }
        }
        if remaining == 0 { try? manager.removeItem(at: source) }
        return (moved, remaining)
    }

    static func discard(stage: String) {
        try? FileManager.default.removeItem(at: incomingRoot.appendingPathComponent(stage, isDirectory: true))
    }

    /// Remove stage folders older than a day (a crash must not strand a half-copy).
    static func sweepOld() {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(
            at: incomingRoot, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return }
        let cutoff = Date().addingTimeInterval(-86_400)
        for item in items {
            if let date = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < cutoff { try? manager.removeItem(at: item) }
        }
    }

    // MARK: - helpers

    private static func finish(stage: String, ok: Bool, message: String, urls: [URL]) {
        lock.lock()
        guard let run = runs[stage], !run.finished else { lock.unlock(); return }
        run.finished = true
        runs.removeValue(forKey: stage)
        lock.unlock()
        if !ok { discard(stage: stage) }
        run.done(ok, message, urls)
    }

    /// C:\Users\x\a b.txt -> /C:/Users/x/a b.txt (modern scp speaks SFTP, so no shell quoting).
    /// Glob characters are backslash-escaped: scp's SFTP mode globs the remote name,
    /// so an unescaped `a[1].txt` would be read as a pattern, not a filename.
    static func scpRemotePath(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        if p.count >= 2, p[p.index(after: p.startIndex)] == ":" { p = "/" + p }
        for c in ["[", "]", "*", "?", "{", "}"] { p = p.replacingOccurrences(of: c, with: "\\" + c) }
        return p
    }

    private static func logicalSize(of directory: URL) -> Int64 {
        guard let walk = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk {
            if let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               v.isRegularFile == true { total += Int64(v.fileSize ?? 0) }
        }
        return total
    }

    private static func topLevelItems(in directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [])) ?? []
    }

    private static func uniqueURL(for source: URL, in folder: URL) -> URL {
        let name = source.lastPathComponent
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory)
        let ext = isDirectory.boolValue ? "" : source.pathExtension
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}
