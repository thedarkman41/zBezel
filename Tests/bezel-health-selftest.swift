import Foundation

var failures = 0
var checks = 0

func expect<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    checks += 1
    if actual == expected {
        print("PASS: \(label)")
    } else {
        print("FAIL: \(label) — got \(actual) want \(expected)")
        failures += 1
    }
}

expect(AgentHealth.classify(sshStatus: 255, output: "whatever", reference: "abc123"), .unreachable, "ssh 255 -> unreachable")
expect(AgentHealth.classify(sshStatus: 0, output: "True|abc123", reference: "abc123"), .ok, "serving + matching hash -> ok")
expect(AgentHealth.classify(sshStatus: 0, output: "true|ABC123", reference: "abc123"), .ok, "case-insensitive serving + hash -> ok")
expect(AgentHealth.classify(sshStatus: 0, output: "True|deadbeef", reference: "abc123"), .mismatch, "serving + different hash -> mismatch")
expect(AgentHealth.classify(sshStatus: 0, output: "False|abc123", reference: "abc123"), .serveDown, "not serving but deployed -> serveDown")
expect(AgentHealth.classify(sshStatus: 0, output: "False|", reference: "abc123"), .notRunning, "not serving, not deployed -> notRunning")
expect(AgentHealth.classify(sshStatus: 0, output: "", reference: "abc123"), .notRunning, "empty output -> notRunning")
expect(AgentHealth.classify(sshStatus: 0, output: "noise\n\nFalse|abc123\n", reference: "abc123"), .serveDown, "last non-empty line parsed -> serveDown")

expect(AgentHealth.shouldSelfHeal(streamStatus: 0, streamOutput: "{\"ok\":false,\"error\":\"cannot reach the Bezel service on 127.0.0.1:9110\"}"), true, "ssh ran + 9110 error -> heal")
expect(AgentHealth.shouldSelfHeal(streamStatus: 0, streamOutput: "{\"ok\":true,\"port\":8765}"), false, "ok:true -> no heal")
expect(AgentHealth.shouldSelfHeal(streamStatus: 255, streamOutput: "{\"ok\":false,\"error\":\"cannot reach the Bezel service on 127.0.0.1:9110\"}"), false, "ssh failed -> no heal")
expect(AgentHealth.shouldSelfHeal(streamStatus: 0, streamOutput: "ssh: some unrelated error"), false, "no 9110 mention -> no heal")

print("bezel-health-selftest: \(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
