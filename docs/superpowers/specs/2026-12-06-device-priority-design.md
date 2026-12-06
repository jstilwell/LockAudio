# Device Priority — Design

Issue #28: user-configurable priority lists for input and output devices.
Branch: `28-feature-request-user-configurable-priority-lists-for-input-and-output-devices`.

## Intent

Today each lock holds one device. When that device is away, the input falls
back to built-in (briefly after a disconnect, and always against Bluetooth),
and the user otherwise has to re-pick by hand. People who move between several
devices through the day (a wired mic at the desk, a wireless dictation mic,
earbuds on the go) have to re-pick the lock every time, which is stressful in
exactly the moments that matter, like joining a call at short notice. Priority
lists let them rank their devices once and have each lock always use the
best-ranked device that is connected.

## Goals

- One ranked list per direction (input, output), reorderable by drag.
- With priority on, each enabled lock uses the highest-ranked connected device,
  moves down when it disconnects, and moves back up when a better one returns.
- A pick from the menu bar is a temporary override (below).
- Remembered (disconnected) devices can be ranked ahead of time, and forgotten.

## Non-goals

- Priority for apps' own device choices (only the system default is locked).
- Per-direction priority switches; one switch covers both locks.
- Changing behavior with priority off: it stays exactly as in 2.2.

## Anti-goals

- A device the user never ranked taking over on its own. New devices must not
  undo what the app exists to prevent (AirPods taking the mic).
- A one-off menu pick silently rearranging the saved list.
- Fighting the user: a manual pick must not be reverted while it is connected.

## User-facing design (decided with the user)

### Menu

```
Lock Input To            (section, as today; checkmark on the device in use)
  …devices…
──────
Open at Login
Lock Input
Lock Output
Device Priority          ← new toggle (checkmark), above the Notify toggles
Notify When Input Is Switched Back
Notify When Output Is Switched Back
──────
Set Up Device Priority…  ← new, above Sound Settings…
Sound Settings…
Check for Updates…
About LockAudio
Quit LockAudio
```

- "Device Priority" is a single global switch applying to whichever locks are
  on. SF Symbol: `list.number` (builder may pick a better one).
- "Set Up Device Priority…" is always shown and opens the priority window.
- **First time:** if the priority lists have never been set up and the user
  turns "Device Priority" on, the switch turns on and the window opens. Each
  list is seeded with the user's current device at the top (see Seeding).

### Override behavior

- With priority on, picking a device from a "Lock … To" section makes it the
  de facto top of that list for as long as it stays connected, even if a
  higher-ranked device connects meanwhile.
- When the picked device disconnects, the override ends and the lock goes to
  the highest-ranked connected device. When the picked device reconnects it
  takes its normal rank; it does not resume the override.
- The saved order is never changed by a menu pick.
- Reordering a list in the priority window ends that direction's override
  (decided by the user: the most recent deliberate choice wins). The list
  takes over immediately. Forgetting a disconnected device does not count as
  a reorder.
- An override survives quit/reboot while its device stays connected (the lock
  already persists its device; the override flag persists alongside it).

### Priority window

```
┌─ Device Priority ───────────────────────┐
│        [ Input | Output ]               │
│  ┌───────────────────────────────────┐  │
│  │ ≡ 1  USB-C Microphone      ●      │  │
│  │ ≡ 2  Liberty Pro 5           🗑    │  │  (disconnected: greyed, trash)
│  │ ≡ 3  AirPods Pro           ●      │  │
│  │ ≡ 4  MacBook Pro Microphone ●     │  │
│  └───────────────────────────────────┘  │
│  ☐ Show disconnected devices            │
└─────────────────────────────────────────┘
   ● = connected now
```

- A segmented control switches between the Input and Output lists. Both are
  always available, whether or not that direction's lock is on.
- Rows are dragged to reorder. Changes apply immediately (no Save button) and
  re-run enforcement.
- "Show disconnected devices" (off by default, persisted) reveals remembered
  devices in their saved positions, greyed, still draggable. Hiding them never
  changes their rank. When hidden, dragging among visible rows keeps hidden
  rows' relative positions (a hidden row stays directly below whichever
  visible row it followed).
- A trash button appears only on disconnected rows. A connected device would
  be re-added at the bottom immediately, so forgetting it does nothing useful.
- Forgetting asks for confirmation with the standard alert's suppression
  checkbox ("Don't ask again"); once ticked, forgetting is immediate. The
  choice is persisted.
- The window updates live as devices connect and disconnect.
- It is a normal, non-modal, single-instance window; opening it activates the
  app (the app is LSUIElement; reuse `activateApp`).

### Rules (my calls, approved by the user in conversation)

- **New devices** are appended to the bottom of the list when first seen while
  priority is on, or when the window opens. On a Mac with a built-in device
  (always connected) nothing new is ever auto-selected until the user ranks
  it above built-in. On a Mac without one (e.g. Mac mini input), a new device
  can be selected when nothing ranked above it is connected; that is correct.
- **Seeding** (first time only, per list): the lock's current device if it has
  one, otherwise the current system default for that direction; then the
  built-in device; then the other connected participating devices in
  CoreAudio order.
- **Turning priority on** later: the list takes over immediately. The device
  locked before does not count as an override.
- **Turning priority off:** each lock stays on whatever device it is using at
  that moment, and behaves as in 2.2 from there. Any override is cleared.
- **With priority on**, the 2.2 built-in grace fallback and the "Bluetooth may
  never take the input" rule do not apply; the list is the whole policy. A
  device that takes the default and is not the lock's current target is forced
  back to the target, whatever its transport.
- **No ranked device connected** (only possible without a built-in device, and
  only before new devices are appended): leave the system default alone.
- **Matching an entry to a device** (my call): by UID first; if an entry's UID
  isn't connected, fall back to an exact display-name match among connected
  devices that aren't already matched to another entry, and re-key the entry
  to the new UID (as `findForcedDeviceInDevices:` does for the lock). This
  keeps a USB device without a serial number (whose UID follows the port) at
  its rank after moving ports. Two identical devices can still be told apart
  by UID while both are seen.
- **Seeding happens the first time the lists are needed**: turning priority on
  for the first time, or opening the window for the first time, whichever
  comes first. Either marks the lists as set up, so a later first toggle
  doesn't open the window.
- **New devices are appended to both lists** while priority is on, whether or
  not that direction's lock is on.
- **Override at launch** (my call): if the override's device isn't connected
  when the app starts (e.g. AirPods not yet reconnected at login), the
  override is dropped and the list applies.
- **The window marks the device in use** (my call): besides ● connected, the
  row each lock is currently using shows a checkmark, so an override is
  visible when it differs from the top row.
- **Contention back-off and retries** apply to priority forces exactly as to
  ordinary forces.
- **Notifications:** "X took the input. LockAudio switched it back to Y." is
  posted only when another device took the default while the target was
  unchanged. A move caused by the target itself changing (a better device
  connected, the current one disconnected, an override ending) is silent,
  matching today's silent disconnect fallback.

## Approaches considered

All three keep the ranking logic in `AudioLock`, which already owns
per-direction persistence and UID-based device matching, and which
`tests/AudioLockTests.m` can drive with fake devices. They differ in the window:

- **A. AppKit in Objective-C code (chosen).** View-based `NSTableView` with
  drag reordering, segmented control, checkbox, per-row trash button, in a new
  `PriorityWindowController`. Matches the all-Objective-C codebase; nothing
  new in the build; reviewable diffs.
- **B. SwiftUI in an `NSHostingController`.** Reorder is built in, so roughly
  half the window code, but it brings Swift, a bridging header, and a second UI
  idiom into a pure Objective-C project for one window.
- **C. AppKit laid out in a `.xib`.** Same controls as A with visual layout,
  but XML that is hard to review and merge; the app only has `MainMenu.xib`.

The user picked A.

## Constraints

- Objective-C, ARC, macOS 13+. `sectionHeaderWithTitle:` and `[NSApp activate]`
  are already gated on 14; anything newer must be gated too.
- No new dependencies.
- Device identity is the CoreAudio UID (`kAudioDevicePropertyDeviceUID`),
  matched the same way `findForcedDeviceInDevices:` does; the display name is
  stored only to label disconnected rows and is refreshed when the device is
  seen.
- Existing NSUserDefaults keys keep their meaning; priority adds keys only.
- `./bin/test.sh` covers the new selection logic (plain clang, no Xcode
  target). Menu, window, and alerts are verified by hand with
  `bin/test-build.sh`.

## Suggested shape (left to the builder unless noted)

- `AudioLock` gains the per-direction list (ordered entries of UID + last-seen
  name), its persistence (`InputPriority` / `OutputPriority`), the override
  flag (`InputPriorityOverride` / `OutputPriorityOverride`), and a pure
  selection method that, given the connected devices, returns the target
  device (override if connected, else highest-ranked connected participating
  device, else none) and appends unseen devices. Pure enough to unit-test with
  `FakeLock`.
- The lock's existing `forcedID` / `forcedUID` / `forcedName` hold the current
  target, so the menu checkmark, status icon, and tooltip keep working
  unchanged.
- Global keys: `DevicePriorityEnabled`, `DevicePrioritySetUp` (lists seeded),
  `ShowDisconnectedPriorityDevices`, `SkipForgetDeviceConfirmation`. Names
  are the builder's call.
- `AppDelegate`: the two menu items, `deviceSelected:` sets the override when
  priority is on, `enforceLock:` branches to the priority path when on, and
  `enforceLocks` tells an open priority window to reload.
- New `PriorityWindowController.h/m` added to the Xcode target.

## Tests

In `tests/AudioLockTests.m`:

- Highest-ranked connected device wins; unranked and lower devices don't.
- Top device disconnects → next connected; reconnects → back to top.
- Override holds while connected, even when a higher device connects.
- Override ends when its device disconnects, and is not resumed on reconnect.
- Reordering ends the override; the new top connected device wins.
- A new device is appended at the bottom and doesn't win over built-in.
- Forgetting removes the entry; the order of the rest is unchanged.
- Seeding order: current device, built-in, others.
- Name fallback re-keys an entry whose UID changed; it never claims a device
  already matched by UID to another entry.
- Reordering with hidden rows keeps hidden rows' relative positions (if that
  logic lives somewhere testable; put it in `AudioLock` or a plain function).

Manual: toggle first-time flow, drag reorder, show/hide disconnected, forget
with and without the suppression tick, override across connect/disconnect,
priority off keeps the current device.

## Docs and website (same piece of work)

- `CLAUDE.md`: menu structure, new keys under State Management, priority rules
  under Device Forcing Logic, `PriorityWindowController` in File Structure.
- `CHANGELOG.md`: entry for the next minor version (2.3.0) when released.
- lockaudio.com (`/Users/jesse/code/websites/lockaudio.com`): add the two
  menu items to `src/lib/components/demo/LockMenu.svelte`, and a feature card
  or hero copy for priority lists in `src/routes/+page.svelte`. Use the Svelte
  MCP; commit to that repo separately.

## Addendum: mute when the primary device disconnects (2026-12-06)

**Intent:** some users want silence, not a fallback device, when their main
device drops: no sound suddenly playing from the speakers, no mic suddenly
picking up the room. macOS always has a default device, so "no device" means
muting the fallback.

**Decided with the user:**

- Each tab of the priority window gets a checkbox, off by default:
  "Mute input if primary device disconnects" / "Mute output if primary device
  disconnects". Persisted per direction. Only acts while Device Priority is on.
- "Primary" is the device ranked #1 in that list.
- When #1 is disconnected (and no menu override is active), the lock moves to
  the highest-ranked connected device **that can be muted** (skipping ones like
  the RØDECaster that can't) and mutes it. When #1 reconnects, the lock goes
  back to it and the muted device is unmuted.
- If no connected device can be muted, the lock uses its normal target and the
  menu says it couldn't mute.
- A menu pick is never muted; picking a device while muted unmutes.
- If the user unmutes by hand while #1 is away, LockAudio leaves it alone and
  only mutes again the next time #1 disconnects.
- LockAudio only unmutes devices it muted itself (a device the user had already
  muted stays muted). The muted device's UID is persisted, so a quit or crash
  is put right on the next launch; quitting unmutes too.
- While muted, the menu shows a greyed row "Input muted until <name>
  reconnects", and one notification is posted when it mutes (if that
  direction's notifications are on).

**Approach:** the device's own mute control (`kAudioDevicePropertyMute`, on
the main element or else each channel). Rejected: volume to zero (moves the
user's volume slider and needs the old level restored) and a silent virtual
device (needs a system audio driver installed).

**Shape (builder's call within this):** `AudioLock` owns the per-direction
setting (`InputMuteWhenPrimaryAway` / `OutputMuteWhenPrimaryAway`), the
persisted UID it muted (`InputMutedByLock` / `OutputMutedByLock`),
mute capability and mute/unmute calls, and target selection (which device, and
whether it should be muted), unit-tested through `FakeLock`. `AppDelegate`
applies the mute after forcing, unmutes on recovery, override, launch
reconciliation, and quit, and renders the menu row.

**Tests:** top connected → no mute; top gone → highest mutable connected
device chosen and marked to mute, unmutable ones skipped; none mutable →
normal target, not muted; override → never muted; setting off → 2.2-priority
behavior unchanged.
