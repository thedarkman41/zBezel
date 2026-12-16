# BezelAgent :9110 health check + auto-recovery in zBezel

## Goal
zBezel is the only consumer of BezelAgent, so it should notice when a Windows host's
session-1 `serve` service (the `127.0.0.1:9110` "Bezel service", needed for the console
stream and console input) is down — distinct from the host being offline — recover it on
demand, show it per host, and offer a manual restart. A dead serve must never silently block
a stream (the `cannot reach the Bezel service on 127.0.0.1:9110` error that started this).

## Requirements
- R1: On app launch, when the KVM Machines list is shown, and right before a stream start,
  zBezel checks each target host on demand (no new background polling loop) and distinguishes
  three states: SSH-unreachable (offline, no recovery attempted), SSH-reachable but `:9110`
  not listening (serve down), and serve ready.
- R2: On a stream start where SSH succeeds but `:9110` is not listening, zBezel automatically
  restarts the serve service, polls up to ~3s for `:9110` to accept a connection, and retries
  the stream start once before surfacing an error alert.
- R3: The KVM Machines row reflects the serve state (offline vs serve-down/restarting vs
  ready), distinct from plain SSH reachability.
- R4: Each KVM Machines row exposes a manual "Restart BezelAgent" action that restarts the
  serve service and refreshes the row.

## Acceptance
- A1 (R1): manual — with bellatrix reachable but `schtasks /end BezelAgentService` run, open the
  Input/Machines tab: the bellatrix row shows serve-down, not offline; with SSH to bellatrix
  down, it shows offline.
- A2 (R2): manual — stop the serve, click the stream (eye) on bellatrix: zBezel restarts the
  service itself and the stream opens with no manual retry (frames appear).
- A3 (R3): manual — the row's dot/label visibly distinguishes ready / serve-down / offline.
- A4 (R4): manual — a "Restart BezelAgent" control sits on each row; with the serve down,
  clicking it brings `:9110` up and the row returns to ready.
- A5 (all): `Scripts/build-app.sh` exits 0 and `codesign --verify --deep --strict
  /Applications/zBezel.app` passes.

## Out of scope
New background polling loops; the existing 180s parity timer (reuse its on-demand path, do not
add a second); agent-side `BezelAgent.cs` changes; the task hardening on rigel/bellatrix
(already done, local commit 95eb3f8).

## Assumptions
- The `:9110` check folds into the existing `AgentParity.probe` → a new `MachineHealth.serveDown`
  state, so the row dot and the existing heal path cover it — not a parallel system.
- The restart is `schtasks /end` then `schtasks /run BezelAgentService` (End+Run), because
  `MultipleInstances=IgnoreNew` makes a bare `/run` a no-op when the task is nominally running
  but the serve process has died.
- Automatic retry (R2) wraps the stream start; a KVM channel open gets the same check and fires
  the restart non-blocking, and the existing transport reconnect lands once `:9110` is back
  (no change to the reconnect loop). If you want the KVM open to block-and-retry inline too, say so.
- Code is written via ai-gateway `codex-cli`; committed locally only, not pushed.

## Findings
- Stream start + the `:9110` error surface: `Sources/ConsoleViewer.swift:168-183`; reachability
  primitives `run`/`portOpen`: `:46-111`; stream port 8765: `:45`.
- Existing per-host health, dot, on-demand + 180s check, and `.notRunning` auto-heal:
  `Sources/MonitorController.swift:1485-1573`; probe + `MachineHealth`:
  `Sources/AgentParity.swift:11-71` (checks the agent PROCESS + source hash, never `:9110`).
- Host rows + buttons: `Sources/Tabs.swift:1208-1320` (`KVMMachinesCard`).
- KVM channel open: `Sources/KVM.swift:217` (`connect`), "reconcile: opening ... channel".
- Serve is `BezelAgent serve` on `:9110` in session 1; restart = `BezelAgentService` task.

## Steps
- S1 (R1,R3): extend `AgentParity.probe` to also SSH-test `:9110` LISTENING → add
  `MachineHealth.serveDown`; map it on the row dot/label. Files: AgentParity.swift,
  MonitorController.swift, Tabs.swift.
- S2 (R2): in `ConsoleViewer.begin`, when the stream start reports `:9110` unreachable and SSH
  is up, call a shared restart helper, poll `:9110` over SSH up to ~3s, retry the start once.
  Files: ConsoleViewer.swift + a shared `BezelAgentService.restart(host:)` helper.
- S3 (R2 KVM): on a KVM channel open, run the pre-flight; if serve-down, fire the restart
  helper non-blocking (reconnect lands it). Files: MonitorController.swift / KVM.swift.
- S4 (R4): add a "Restart BezelAgent" per-row action calling the restart helper + re-probe.
  Files: Tabs.swift, MonitorController.swift.
- S5: build + strict verify; manual acceptance on bellatrix (serve stopped → recovered),
  Chrome scans untouched.

## Risks
- The KVM transport was just fixed and is delicate: S3 must stay a pre-flight nudge, never a
  change to the reconnect/backoff loop.
- End+Run briefly drops the serve (and any live stream/input) — acceptable; it is the recovery.
- The restart touches only `BezelAgentService`, never Chrome or scan tabs.

## Results (2026-12-16)
- A1 (offline vs serve-down): NOT CHECKED — manual on the boxes; deferred while scans run.
- A2 (stream auto-recovery): NOT CHECKED — manual; deferred.
- A3 (row state ready/serve-down/offline): NOT CHECKED — manual; deferred.
- A4 (Restart BezelAgent button): NOT CHECKED — manual; deferred.
- A5 (build + strict codesign): PASSED — `Scripts/build-app.sh` exit 0; `codesign --verify
  --deep --strict /Applications/zBezel.app` OK.
- Unit test (`.serveDown` classification + self-heal decision): PASSED — `Scripts/selftest.sh`,
  12 checks, 0 failed.
- Built and signed but deliberately NOT relaunched, to avoid a probe-triggered
  `BezelAgentService` restart while grocery scans run on rigel/bellatrix. A1–A4 to be
  verified live after scans clear: relaunch zBezel, `schtasks /end /tn BezelAgentService`
  on a box, open the Input tab, click the eye (stream) and the Restart BezelAgent button.
