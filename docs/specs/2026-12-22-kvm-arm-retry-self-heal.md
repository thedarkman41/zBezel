# KVM arm-retry self-heal

## Goal
When zBezel is set to keep the KVM on but cannot arm because macOS Accessibility
permission is not yet granted, it should retry on its own and arm automatically
once the permission becomes available — instead of logging one failure at launch
and staying silently off (the 2026-12-22 rigel/bellatrix outage: `restore: could
not arm on launch — zBezel needs Accessibility permission`, never retried).

## Requirements
- R1: When an auto-arm attempt (launch restore, or a programmatic `setKVM(true)`)
  leaves the KVM disarmed *specifically because Accessibility is not trusted*,
  zBezel schedules a background retry rather than giving up.
- R2: The retry re-attempts arming (a) on a low-cost periodic check and (b)
  promptly when the app becomes active (the user has likely just toggled the
  permission and switched back).
- R3: The retry stops as soon as the KVM is armed, or the user turns the KVM
  switch off. It is never scheduled for a non-Accessibility failure (host off,
  no machines) — those keep their existing reprobe behavior.
- R4: Only one retry runs at a time; it is a ~5s repeating timer, not a busy
  loop; it logs once when it finally arms.

## Acceptance
- A1 (R1–R4): manual — launch with `kvmEnabled=true` and Accessibility denied;
  `~/Library/Logs/zBezel/kvm.log` shows the restore failure, then arming does NOT
  happen; grant Accessibility (add zBezel) and switch back to it; within ~5s the
  log shows it armed ("armed after Accessibility was granted") with no relaunch.
- A2: `Scripts/build-app.sh` exits 0 with no warnings (shipit gate).
- A3: `Scripts/selftest.sh` → `bezel-health-selftest: … 0 failed` and
  `pc2mac-selftest: 0 failed`.

## Out of scope
- Prompting / nagging the user for the permission (the OS prompt already fires on
  the first `hasInputPermission(prompt: true)` in `enable`).
- Any change to the non-Accessibility reprobe path (`reprobeSoon`, wake observer).

## Findings
- `MonitorController.restoreKVMIfPreviouslyOn()` (Sources/MonitorController.swift:2473)
  arms once via `setKVM(true)`, logs `kvmError`, never retries.
- `KVMController.enable()` (Sources/KVM.swift:898) returns the Accessibility error
  string when `hasInputPermission(prompt:)` is false; `hasInputPermission` is the
  robust predicate (no string matching).
- `setKVM(_:)` (Sources/MonitorController.swift:1804) is async, records the choice
  in `UserDefaults["kvmEnabled"]`, sets `kvmError` on failure.

## Steps
1. Sources/MonitorController.swift: add `armRetryTimer`, `scheduleArmRetryIfNeeded()`,
   `armRetryTick()`, `stopArmRetry()`; call schedule from the restore failure branch
   and the end of a failed `setKVM(true)`; call stop from `setKVM(false)`; add a
   `didBecomeActive` observer that nudges a pending retry. (R1–R4)
2. Sources/KVM.swift: discard `begin()`'s result in the drag hook so the build is
   warning-clean (shipit gate). (A2)

## Risks
- A timer that never stops: guarded by R3 (armed / user-off) stop conditions and
  single-instance scheduling.

## Results (2026-12-22)
- A1 (R1–R4): NOT fully checked. The relaunch that shipped this happened to find
  Accessibility already granted (`enable: host=rigel accessibility=true`,
  `eventTap=true`) — the properly-signed build restored the grant — so it armed
  directly and the retry path did not need to fire. The retry code is in place
  and compiles; exercising the grant-while-running path needs a live deny→grant
  toggle and is left for the next time the grant is voided.
- A2: PASSED. `Scripts/build-app.sh` exit 0, zero warnings (shipit relaunch gate
  passed; app running pid 23987 v1.3.21).
- A3: PASSED. `Scripts/selftest.sh` → `bezel-health-selftest: 12 checks, 0 failed`,
  `pc2mac-selftest: 0 failed`.
