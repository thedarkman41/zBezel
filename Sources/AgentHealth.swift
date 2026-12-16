import Foundation

/// Describes the health of the remote BezelAgent.
enum MachineHealth: Equatable {
    /// The agent's serve service is running and its source matches what this app ships.
    case ok
    /// SSH itself did not connect.
    case unreachable
    /// SSH connected, but the agent is not deployed.
    case notRunning
    /// SSH is reachable and the agent is deployed, but its serve service on 127.0.0.1:9110 is not listening.
    case serveDown
    /// The serve service is running, but its source differs from what this app ships, so a redeploy would change it.
    case mismatch
    /// The machine has not been checked yet.
    case unknown
}

/// Classifies remote BezelAgent health from command results.
enum AgentHealth {
    /// Classifies the machine using the SSH status and the probe's final non-empty output line.
    static func classify(sshStatus: Int32, output: String, reference: String) -> MachineHealth {
        if sshStatus == 255 {
            return .unreachable
        }

        guard let line = output
            .components(separatedBy: .newlines)
            .reversed()
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        else {
            return .notRunning
        }

        let fields = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let serving = fields.first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true" } ?? false
        let hash = fields.count > 1
            ? fields[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : ""

        if serving {
            return hash == reference.lowercased() ? .ok : .mismatch
        } else if !hash.isEmpty {
            return .serveDown
        } else {
            return .notRunning
        }
    }

    /// Reports whether a failed client stream start should trigger a serve-service restart.
    static func shouldSelfHeal(streamStatus: Int32, streamOutput: String) -> Bool {
        guard streamStatus == 0 else {
            return false
        }

        let output = streamOutput.lowercased()
        guard !output.contains("\"ok\":true") else {
            return false
        }

        return output.contains("9110") || output.contains("cannot reach the bezel service")
    }
}
