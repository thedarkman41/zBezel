import Foundation

enum BezelAgentService {
    /// Runs one SSH command and returns its exit status and trimmed stdout.
    private static func runSSH(host: String, command: String) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=8",
            host,
            command
        ]

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return (-1, "")
        }

        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let output = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
    }

    /// Returns whether the remote serve port (127.0.0.1:9110) is listening.
    static func serveListening(host: String) -> Bool {
        guard !host.isEmpty else { return false }

        let command = "if (Get-NetTCPConnection -LocalPort 9110 -State Listen -ErrorAction SilentlyContinue) { 'yes' } else { 'no' }"
        let result = runSSH(host: host, command: command)
        guard result.status == 0 else { return false }

        let lastLine = result.output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .last { !$0.isEmpty }
        return lastLine?.caseInsensitiveCompare("yes") == .orderedSame
    }

    /// Ends and runs the remote BezelAgent scheduled task (End then Run, because
    /// its MultipleInstances policy is IgnoreNew, so a bare /run is a no-op when
    /// the task is nominally running but the serve process has died).
    static func restart(host: String) -> Bool {
        guard !host.isEmpty else { return false }

        let command = #"cmd /c "schtasks /end /tn BezelAgentService >nul 2>nul & schtasks /run /tn BezelAgentService""#
        let result = runSSH(host: host, command: command)
        return result.status != 255 && result.status != -1
    }

    /// Restarts the service and waits up to `timeout` seconds for its port to listen.
    static func restartAndWait(host: String, timeout: TimeInterval = 3) -> Bool {
        guard !host.isEmpty else { return false }

        let start = Date()
        guard restart(host: host) else { return false }

        while true {
            if serveListening(host: host) {
                return true
            }
            guard Date().timeIntervalSince(start) < timeout else { return false }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
}
