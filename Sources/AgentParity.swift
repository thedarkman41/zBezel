import Foundation
import CryptoKit

/// Probes a KVM machine's agent over SSH: whether its serve service is up on
/// 127.0.0.1:9110, and whether its deployed source matches what this app ships.
/// `MachineHealth` and the classification of the probe output live in AgentHealth.swift.
enum AgentParity {
    /// SHA-256 of the agent source THIS app carries — the reference every machine
    /// is measured against. Computed from the bundled copy the installer ships.
    static func bundledSourceHash() -> String? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let url = resources.appendingPathComponent("Agent/BezelAgent.cs")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// One SSH probe. The far shell is PowerShell, so this is one line: it reports
    /// whether the serve service is LISTENING on 9110 and the deployed source hash,
    /// as "<serving>|<hash>", and `AgentHealth.classify` turns that into a state.
    /// Blocking — call it off the main actor.
    static func probe(host: String, reference: String) -> MachineHealth {
        guard !host.isEmpty else { return .unknown }

        let powershell =
            "$svc=[bool](Get-NetTCPConnection -LocalPort 9110 -State Listen -ErrorAction SilentlyContinue); "
            + "$h=if (Test-Path \"$HOME\\bezel\\BezelAgent.cs\") "
            + "{ (certutil -hashfile \"$HOME\\bezel\\BezelAgent.cs\" SHA256 | Select-Object -Index 1).Trim() } "
            + "else { '' }; "
            + "\"$svc|$h\""

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        task.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host, powershell]
        let out = Pipe()
        task.standardOutput = out
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return .unreachable }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        return AgentHealth.classify(sshStatus: task.terminationStatus,
                                    output: String(decoding: data, as: UTF8.self),
                                    reference: reference)
    }
}
