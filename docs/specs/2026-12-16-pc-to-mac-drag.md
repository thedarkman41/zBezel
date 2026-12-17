# PC → Mac drag-and-drop copy

## Goal
Dragging one or more files from a KVM'd Windows box (bellatrix/rigel) across its
left edge back to the Mac copies them onto the Mac, landing in the Finder folder
or Desktop under the pointer when released — the mirror of today's Mac→PC drag.
Today drag is Mac→PC only; the reverse does nothing.

## Requirements
- R1 A pointer that leaves a Windows box's left edge **with a mouse button held**
  is recognized as a drag coming home, not a plain crossing.
- R2 The files being dragged are resolved **from the box** with no extra user
  action — the foreground Explorer selection, or the Desktop selection.
- R3 Those files are copied to the Mac (Mac-initiated scp from the box) into a
  per-drag staging folder, with a drag ghost + progress bar following the Mac
  pointer while the copy runs.
- R4 On release, the files are moved from staging into the Finder folder or
  Desktop **under the Mac pointer**. If nothing resolvable is under the pointer,
  they stay in a known staging folder and the UI says where.
- R5 An abandoned drag (released back on the box, Escape, or crossing canceled)
  copies nothing / cleans up and never strands a half-copy.
- R6 Existing Mac→PC drag, the shared clipboard, and pointer/crossing behavior
  are unchanged.

## Acceptance
- A1 (R1) manual: drag a selected file off bellatrix's left edge; `~/Library/Logs/
  zBezel/kvm.log` records a PC→Mac drag naming the file(s).
- A2 (R2): `ssh bellatrix '& "$HOME\bezel\BezelAgent.exe" client dragfiles'`
  prints the current Explorer/Desktop selection as absolute paths (exit 0); empty
  selection → `{"ok":true,"files":[]}`.
- A3 (R3) manual: the file lands in the Mac staging folder and a ghost with a
  progress bar tracks the pointer during the copy.
- A4 (R4) manual: released over a Finder window the file appears in that folder;
  over the Desktop it appears on the Desktop.
- A5 (R5) manual: release back on the box or press Escape — nothing copied,
  staging cleaned, log says abandoned.
- A6 (R6): `Scripts/selftest.sh` passes; `Scripts/build-app.sh` exits 0 and
  `codesign --verify --deep --strict /Applications/zBezel.app` passes.

## Out of scope
Injecting into a live Mac app's own drag session (impossible from outside — the
same limit that makes Mac→PC land in a folder); non-file drags (text, images,
rich data); drop targeting beyond the Finder window/Desktop under the pointer;
per-file progress inside a folder.

## Assumptions
- Dragged set = the box's foreground selection at the moment of crossing; a drag
  whose source is not Explorer/Desktop may resolve nothing and is reported, not
  guessed. Resolve the item under the drag-start point first, then fall back to
  the selection.
- The Mac PULLS via `scp box:path localStage` (no inbound connection to the Mac);
  the box's sshd is reachable with the same creds the KVM channel uses.
- Mac staging lives under `~/Library/Caches/zBezel/incoming/<stage>` (on Faraday,
  not the internal disk), one folder per drag, swept on finish/abandon.
- Button-down is read on the box via `GetAsyncKeyState` and reported in the
  cursor poll the Mac already makes each tick.
- Drop-target resolution on the Mac uses Accessibility/NSWorkspace to find the
  Finder window or Desktop under the pointer.

## Findings
- Mac→PC today: `DragTransfer.send` ([Sources/DragTransfer.swift](Sources/DragTransfer.swift)) scp's Mac→box;
  the agent's `DropTarget`/`DragGhost` ([Agent/BezelAgent.cs](Agent/BezelAgent.cs) ~4823/~3980) place and
  draw on the box. PC→Mac mirrors these onto the Mac.
- Return crossing: `handBack()` ([Sources/KVM.swift:2340](Sources/KVM.swift)); the box cursor is polled
  via `RemoteAgent.desktopSize`/`client cursor` → `CmdCursor` ([Agent/BezelAgent.cs:1185](Agent/BezelAgent.cs)).
  Drag detection hooks the poll + `handBack`.
- The agent already uses `System.Windows.Automation` (`DropTarget.FindItemRect`) —
  reuse it to resolve the source selection.

## Steps
- S1 Agent: add `buttonDown` to `CmdCursor` JSON; add `client dragfiles` returning
  the foreground Explorer/Desktop selection (item-under-point first, then
  selection) as absolute paths. [R1,R2]
- S2 Mac: in the ready-watch/`handBack` path, a button-down return marks a PC→Mac
  drag, queries `client dragfiles`, and starts the pull. [R1,R2]
- S3 Mac: new `MacDragReceive` (mirror of `DragTransfer`) — Mac-initiated scp
  box→staging with total/progress/done callbacks + cancel. [R3,R5]
- S4 Mac: a drag ghost following the pointer + a drop resolver (Finder window /
  Desktop under the pointer) that moves staged files there on release. [R3,R4]
- S5 Lifecycle: abandon/cleanup on release-on-box, Escape, or cancel; sweep
  leftover staging. [R5]
- S6 Verify A1–A6 (build + strict codesign + selftest; manual drags). [R6]

## Risks
- Selection ≠ the true OLE drag payload: an unselected or non-Explorer source
  resolves wrong/nothing — mitigated by item-under-point-first + reporting empties
  rather than guessing.
- Reading the selection must happen at the crossing instant, before focus/
  selection changes (same discipline as reading NSPasteboard at the Mac crossing).
- A large folder streams the same way Mac→PC does; the ghost shows bytes landed
  vs total.
- Code generated via ai-gateway per the golden rule; agent (C#) + Mac (Swift)
  move in step (new `client dragfiles` must ship before the Mac path relies on it).

## Results (2026-12-16)
Status: agent + Mac receive/ghost/drop pieces implemented and building; the single
`handBack()` hook in `Sources/KVM.swift` is NOT yet applied — that file is locked by
another session (4ea3c889). The ready-to-paste hook is in the side-session notes
(`pc2mac-kvm-hook.patch.md`). Until it lands, nothing triggers `PCToMacDrag`.

- A1 not checked — pending darkman's on-box verification (and the KVM hook).
- A2 not checked — pending darkman's on-box verification (new agent not deployed; boxes mid-scan). C# cannot be compiled on the Mac, so `/warnaserror` compile of the new `DragSource` is unverified until deploy-agent.sh builds it on a box.
- A3 not checked — pending darkman's on-box verification.
- A4 not checked — pending darkman's on-box verification.
- A5 not checked — pending darkman's on-box verification.
- A6 passed: `Scripts/build-app.sh` exit 0, `codesign --verify --deep --strict /Applications/zBezel.app` OK, `Scripts/selftest.sh` 12 checks 0 failed.

Notes: button-down at the crossing is read from the Mac's own hardware state (`CGEventSource.buttonState`), since the Mac is the machine whose button is held; the agent also reports `buttonDown` in `client cursor` per S1. Code was written via ai-gateway `codex-cli` and reviewed/adapted by Claude (scp path quoting removed: modern scp speaks SFTP).
