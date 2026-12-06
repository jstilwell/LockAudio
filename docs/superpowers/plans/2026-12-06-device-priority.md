# Device Priority Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Per-direction ranked device lists, so each enabled lock uses the highest-ranked connected device, with menu picks as temporary overrides (issue #28).

**Architecture:** `AudioLock` owns each direction's list (persisted array of `{uid, name}` dictionaries), its matching, and target selection, all unit-tested through `FakeLock`. When priority is on, `AppDelegate.enforceLock:` writes the chosen target into the lock's existing `forcedID`/`forcedUID`/`forcedName`, so the menu checkmark, status icon, and forcing code work as they do today. A new code-built AppKit `PriorityWindowController` edits the lists.

**Tech Stack:** Objective-C (ARC), AppKit, CoreAudio, macOS 13+. Tests: `./bin/test.sh` (plain clang, no Xcode target).

**Spec:** `docs/superpowers/specs/2026-12-06-device-priority-design.md`. Read it first. Its "User-facing design" and "Rules" sections are requirements.

## Global Constraints

- macOS 13.0 deployment target. Gate any API newer than 13 with `@available`.
- No new dependencies. Objective-C only, no Swift and no new `.xib`.
- Behavior with priority off is unchanged from 2.2.
- Menu titles, verbatim: `Device Priority`, `Set Up Device Priority…` (with an ellipsis character). Window title: `Device Priority`. Checkbox: `Show disconnected devices`.
- Device identity is the CoreAudio UID. The display name labels disconnected rows and is the fallback match.
- New NSUserDefaults keys: `InputPriority`, `OutputPriority`, `InputPriorityOverride`, `OutputPriorityOverride` (AudioLock); `DevicePriorityEnabled`, `DevicePrioritySetUp` (AppDelegate); `ShowDisconnectedPriorityDevices`, `SkipForgetDeviceConfirmation` (PriorityWindowController). Existing keys keep their meaning.
- Code style: match the surrounding file. AppDelegate uses `[ self foo : bar ]` spacing, and AudioLock uses standard spacing.
- Commits: Conventional Commits, lowercase, imperative.

## Review Focus

1. **Devices without a readable UID** (some virtual/aggregate devices): never added to a list and never crash matching. Test in Task 1.
2. **Two identical devices** (same name), one gone: name fallback re-keys at most one entry and never takes a device already matched by UID. Test in Task 1.
3. **Device list changes mid-drag** (a device connects while a row is held): the drop must move the dragged entry by UID, not a stale row index. Manual check in Task 4.
4. **coreaudiod restarting** (`connectedDeviceIDs` returns nil): the window keeps its last state rather than showing everything disconnected, and enforcement already returns early. Manual check in Task 4.
5. **No ranked device connected** (a Mac without a built-in mic, nothing plugged in): no force, `forcedDeviceAvailable` NO, the system default left alone. Test in Task 2.

---

### Task 1: Priority list model in AudioLock

**Files:**
- Modify: `LockAudio/AudioLock.h`, `LockAudio/AudioLock.m`
- Test: `tests/AudioLockTests.m`

**Interfaces:**
- Produces (in `AudioLock.h`):
  ```objc
  extern NSString * const AudioLockPriorityUIDKey;   // @"uid"
  extern NSString * const AudioLockPriorityNameKey;  // @"name"

  /// Ranked devices, best first. Each entry: @{uid, name}. Persisted under
  /// InputPriority / OutputPriority; loaded by -loadFromDefaults.
  @property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *priorityList;
  /// Persisted (Input/OutputPriorityOverride): the forced device is a menu pick
  /// that outranks the list while it stays connected.
  @property (nonatomic) BOOL priorityOverride;
  - (void)savePriorityToDefaults;   // writes priorityList and priorityOverride
  /// Matches entries to connected participating devices, then appends unseen
  /// ones at the bottom. Returns @(AudioDeviceID) per entry, aligned with
  /// priorityList after appending; kAudioDeviceUnknown when not connected.
  - (NSArray<NSNumber *> *)matchPriorityListInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;
  - (void)forgetPriorityEntryAtIndex:(NSUInteger)index;
  /// Table-style move: `row` and `dropRow` count visible rows only; dropRow is
  /// the insertion point (0…visible count). Hidden entries travel with the
  /// visible entry they follow. Clears priorityOverride.
  - (void)movePriorityRow:(NSUInteger)row toRow:(NSUInteger)dropRow visibleIndexes:(NSIndexSet *)visibleIndexes;
  ```

- [ ] **Step 1: Extend `FakeLock` and write the failing tests**

Add to `FakeLock`: `- (void)savePriorityToDefaults {}`. Add a helper `static NSDictionary *entry(NSString *uid, NSString *name)` returning `@{AudioLockPriorityUIDKey: uid, AudioLockPriorityNameKey: name}`, and register each test in `main`.

```objc
static void testMatchesEntriesByUID(void)          // list [uid-mic "Mic", uid-air "AirPods"], uids {10:uid-air, 11:uid-mic}
{ /* … */ CHECK([matches isEqualToArray:(@[@11, @10])]); }

static void testDisconnectedEntryMatchesUnknown(void)  // list [uid-mic], devices {11:uid-other} → matches[0] == @(kAudioDeviceUnknown)

static void testNameFallbackRekeysEntry(void)      // list [uid-old "USB Mic"], device 12 uid-new name "USB Mic"
{ CHECK([matches[0] isEqual:@12]); CHECK([lock.priorityList[0][AudioLockPriorityUIDKey] isEqualToString:@"uid-new"]); }

static void testNameFallbackSkipsClaimedDevice(void)  // list [uid-a "USB Mic", uid-gone "USB Mic"], only device 12 uid-a "USB Mic"
{ CHECK([matches isEqualToArray:(@[@12, @(kAudioDeviceUnknown)])]); CHECK([lock.priorityList[1][AudioLockPriorityUIDKey] isEqualToString:@"uid-gone"]); }

static void testRefreshesStoredName(void)          // entry uid-air "AirPods", device name "AirPods Pro" → entry name "AirPods Pro"

static void testAppendsUnseenDeviceAtBottom(void)  // list [uid-mic], devices {10:uid-mic, 11:uid-new "New"}
{ CHECK(lock.priorityList.count == 2); CHECK([lock.priorityList[1][AudioLockPriorityUIDKey] isEqualToString:@"uid-new"]); CHECK([matches[1] isEqual:@11]); }

static void testSkipsDevicesWithoutUIDOrOtherDirection(void)  // device 11 has no UID, 12 in otherDirection → list unchanged, no crash

static void testForgetKeepsOrder(void)             // [A,B,C] forget 1 → [A,C]

static void testMoveWithAllVisible(void)           // [A,B,C] move row 2 to 0 → [C,A,B]; priorityOverride YES before → NO after

static void testMoveCarriesHiddenEntries(void)     // [A,b,C,d,E], visible {0,2,4}
{ /* row 2 → 0 */ CHECK(order == [E,A,b,C,d]); /* fresh list, row 0 → 3 */ CHECK(order == [C,d,E,A,b]); }

static void testMoveKeepsLeadingHiddenInFront(void) // [x,A,C], visible {1,2}, row 1 → 0 → [x,C,A]
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `./bin/test.sh`
Expected: compile failure on `AudioLockPriorityUIDKey` / `priorityList`.

- [ ] **Step 3: Implement the interfaces above in `AudioLock.m`**

- `-loadFromDefaults` also reads `priorityList` (`arrayForKey:`, default `@[]`; drop any element that isn't a dictionary with a string `uid`) and `priorityOverride`.
- Matching, in order: (1) UID match per entry among participating devices; (2) for each still-unmatched entry, exact name match among participating devices not yet claimed, re-keying the entry's UID to the device's UID; (3) refresh each matched entry's stored name when the device's readable name differs; (4) append every participating, unclaimed device with a non-nil UID (name falls back to the UID if unreadable). Call `-savePriorityToDefaults` only when something changed.
- Move: group the list into blocks. Each visible entry starts a block and carries the hidden entries after it, up to the next visible one. Hidden entries before the first visible entry form a fixed prefix. Remove block `row`, insert it at `dropRow` (subtract 1 when `dropRow > row`), rejoin. Save.

- [ ] **Step 4: Run tests to verify they pass**

Run: `./bin/test.sh`
Expected: `AudioLock tests passed`

- [ ] **Step 5: Commit**

```bash
git add LockAudio/AudioLock.h LockAudio/AudioLock.m tests/AudioLockTests.m
git commit -m "feat(priority): add per-direction device priority lists"
```

---

### Task 2: Target selection, override, and seeding

**Files:**
- Modify: `LockAudio/AudioLock.h`, `LockAudio/AudioLock.m`
- Test: `tests/AudioLockTests.m`

**Interfaces:**
- Consumes: Task 1's `priorityList`, `priorityOverride`, `matchPriorityListInDevices:count:`.
- Produces:
  ```objc
  /// Sets forcedID/forcedUID/forcedName/forcedDeviceAvailable to the target:
  /// the override device while it's connected (else clears priorityOverride),
  /// otherwise the highest-ranked connected entry. Returns NO, with
  /// forcedDeviceAvailable NO and forced* untouched, when no entry is connected.
  - (BOOL)resolvePriorityTargetInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;
  /// Replaces priorityList: the lock's resolved forced device, or else the
  /// current system default; then the built-in device; then the other
  /// participating devices in `devices` order. Deduplicated by UID; devices
  /// without a UID skipped.
  - (void)seedPriorityInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;
  ```

- [ ] **Step 1: Extend `FakeLock` and write the failing tests**

Add to `FakeLock`: `@property AudioDeviceID currentDefault;` (0 means unreadable), overriding `-readCurrentDefaultDevice:`. Add `@property AudioDeviceID builtIn;`, overriding `-builtInDeviceInDevices:count:` to return it when it's in `devices`, else `kAudioDeviceUnknown`.

```objc
static void testTopConnectedEntryWins(void)        // list [usb, liberty, air, builtin]; connected {air, builtin}
{ CHECK([lock resolvePriorityTargetInDevices:d count:2]); CHECK([lock.forcedUID isEqualToString:@"uid-air"]); CHECK(lock.forcedDeviceAvailable); }

static void testFallsBackAndReturns(void)          // usb connected → usb; usb gone → next connected; usb back → usb

static void testOverrideHoldsWhileConnected(void)  // forced = air, priorityOverride YES; usb (rank 1) connects → forcedUID still uid-air, override still YES

static void testOverrideEndsOnDisconnect(void)     // override on air; air gone → forcedUID = top connected, priorityOverride NO; air returns → stays on top-ranked, not air

static void testNoConnectedEntryResolvesToNothing(void)  // list [uid-usb]; devices {} → returns NO, forcedDeviceAvailable NO, forcedUID unchanged

static void testNewDeviceDoesNotBeatBuiltIn(void)  // list [builtin]; connect new device → appended second; target still builtin

static void testSeedOrder(void)                    // forced = 12, builtIn = 10, devices {10, 11, 12} → [12, 10, 11]

static void testSeedUsesCurrentDefaultWithoutSelection(void) // no selection, currentDefault = 11, builtIn = 10, devices {10, 11, 12} → [11, 10, 12]
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `./bin/test.sh`
Expected: compile failure on `resolvePriorityTargetInDevices:count:`.

- [ ] **Step 3: Implement both methods in `AudioLock.m`**

`resolvePriorityTargetInDevices:` calls `matchPriorityListInDevices:` first, so new devices are appended on every enforcement. When an override is set, use `-resolveForcedDeviceInDevices:count:` to find it. Call `-saveToDefaults` only when `forcedUID` changes, and `-savePriorityToDefaults` when the override clears.

- [ ] **Step 4: Run tests to verify they pass**

Run: `./bin/test.sh`
Expected: `AudioLock tests passed`

- [ ] **Step 5: Commit**

```bash
git add LockAudio/AudioLock.h LockAudio/AudioLock.m tests/AudioLockTests.m
git commit -m "feat(priority): pick the highest-ranked connected device"
```

---

### Task 3: Enforcement, toggle, and overrides in AppDelegate

**Files:**
- Modify: `LockAudio/AppDelegate.m`

**Interfaces:**
- Consumes: Task 2's `resolvePriorityTargetInDevices:count:`, `seedPriorityInDevices:count:`, and Task 1's `priorityOverride` / `savePriorityToDefaults`.
- Produces (private, in `AppDelegate.m`, used by Task 4):
  ```objc
  static NSString* const kPrefDevicePriorityEnabled = @"DevicePriorityEnabled";
  static NSString* const kPrefDevicePrioritySetUp = @"DevicePrioritySetUp";
  - ( BOOL ) priorityEnabled;
  - ( BOOL ) ensurePrioritySeeded;   // seeds both locks once; YES if it seeded now
  - ( void ) toggleDevicePriority;
  ```

- [ ] **Step 1: Add the priority path to `enforceLock:devices:count:`**

When `priorityEnabled`:
- Remember `lock.forcedUID`, then call `resolvePriorityTargetInDevices:count:`. If it returns NO, stop (leave the system alone).
- Skip the input built-in default, `missingSince` bookkeeping, grace fallback, and Bluetooth rule.
- From there, share the existing "available" force code: back-off, `readCurrentDefaultDevice`, `recordForceAttempt`, `applyForce`, and retries.
- Post the forced notification only when the target's UID equals the remembered one (another device took the default). A changed target forces silently.

With priority off, the method behaves exactly as before.

In `enforceLocks`, when priority is on, also call `matchPriorityListInDevices:count:` for locks that are switched off. The spec appends new devices to both lists whether or not that direction's lock is on.

- [ ] **Step 2: Implement `ensurePrioritySeeded` and `toggleDevicePriority`**

- `ensurePrioritySeeded`: if `DevicePrioritySetUp` is NO, call `seedPriorityInDevices:` on both locks with one shared `[AudioLock connectedDeviceIDs]` (after `invalidateDeviceCache`), set the key YES, and return YES. Return NO without seeding if the device list is nil.
- `toggleDevicePriority`:
  - Turning on: call `ensurePrioritySeeded`, set the pref, then for each lock clear `priorityOverride` (save) and call `resetContention`. Call `enforceLocks`.
  - Turning off: set the pref NO, clear each lock's `priorityOverride` (save), then call `saveToDefaults` so each lock keeps the device it was on. Call `enforceLocks`.
  - Task 4 adds opening the window when this call seeded.

- [ ] **Step 3: Make menu picks overrides**

In `deviceSelected:`, after the existing `saveToDefaults`, set `lock.priorityOverride = [ self priorityEnabled ]` and save the priority prefs.

- [ ] **Step 4: Add the "Device Priority" toggle to `populateMenu:`**

Add it after the `Lock …` items and before the Notify toggles. It's always shown, has a checkmark when on, uses symbol `list.number`, and calls `toggleDevicePriority`.

- [ ] **Step 5: Build and run tests**

Run: `xcodebuild -project LockAudio.xcodeproj -scheme LockAudio -configuration Debug build 2>&1 | grep -E "error:|BUILD"` and `./bin/test.sh`
Expected: `** BUILD SUCCEEDED **` and `AudioLock tests passed`

- [ ] **Step 6: Manual check with `./bin/test-build.sh`**

Turn Device Priority on. The lock should stay on the current device, which is now first in the list. Pick another device from the menu: it holds. Disconnect it: the lock moves to the top-ranked connected device, and the log shows no "forced" notification. Turn priority off: the lock stays on its current device.

- [ ] **Step 7: Commit**

```bash
git add LockAudio/AppDelegate.m
git commit -m "feat(priority): enforce device priority with menu overrides"
```

---

### Task 4: Priority window

**Files:**
- Create: `LockAudio/PriorityWindowController.h`, `LockAudio/PriorityWindowController.m`
- Modify: `LockAudio/AppDelegate.m`, `LockAudio.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: Task 1's `priorityList`, `matchPriorityListInDevices:count:`, `movePriorityRow:toRow:visibleIndexes:`, `forgetPriorityEntryAtIndex:`; Task 3's `ensurePrioritySeeded`.
- Produces:
  ```objc
  @interface PriorityWindowController : NSWindowController
  - (instancetype)initWithInputLock:(AudioLock *)inputLock
                         outputLock:(AudioLock *)outputLock
                           onChange:(void (^)(void))onChange;  // AppDelegate passes enforceLocks
  - (void)reloadDevices;  // re-match and redraw; no-op when connectedDeviceIDs is nil
  @end
  ```

- [ ] **Step 1: Add the files to the Xcode project**

Mirror the four `AudioLock` entries in `project.pbxproj`: one `PBXBuildFile` for the `.m`, two `PBXFileReference`s, two group children after `AudioLock.m`, and a Sources phase line. Use new 24-hex IDs (`uuidgen | tr -d - | cut -c1-24`). Verify by building.

- [ ] **Step 2: Implement `PriorityWindowController`**

Code-built window, about 420×360, titled `Device Priority`, not released when closed. From top to bottom:
- **Direction switch:** `NSSegmentedControl` with `Input` / `Output`.
- **List:** a view-based single-column `NSTableView` in a scroll view. Each row shows a rank number, the device name, a ● when connected, a checkmark when it's the device that lock is using (`lock.enabled && lock.forcedDeviceAvailable && entry UID == lock.forcedUID`), and an SF Symbol `trash` borderless button on disconnected rows only. Disconnected rows use secondary label colour.
- **Checkbox:** `Show disconnected devices`, persisted as `ShowDisconnectedPriorityDevices` (default NO). When it's off, rows are the connected entries only, and `visibleIndexes` maps rows to list indexes.
- **Dragging:** the pasteboard item carries the entry's UID, under type `com.lockaudio.priority-row`. Validate drops only `NSTableViewDropAbove`. On accept, find the entry's current row by UID (the list may have changed during the drag), call `movePriorityRow:toRow:visibleIndexes:`, reload, then call `onChange`.
- **Forgetting:** unless `SkipForgetDeviceConfirmation` is set, show an `NSAlert`:
  - Message: `Forget "<name>"?`
  - Informative text: `It will be removed from the <input/output> priority list. If it connects again, it’s added back at the bottom.`
  - Buttons: `Forget`, then `Cancel`.
  - `showsSuppressionButton = YES`. If the suppression box is ticked when Forget is chosen, save the key.
  - On Forget, call `forgetPriorityEntryAtIndex:`, reload, then call `onChange`.
- **`reloadDevices`:** call `invalidateDeviceCache` and `matchPriorityListInDevices:` for both locks, then redraw.

- [ ] **Step 3: Wire it into `AppDelegate`**

- Add an ivar `PriorityWindowController* priorityWindow`.
- Add `- ( void ) showPriorityWindow`: call `ensurePrioritySeeded`, create the controller lazily with `^{ [ weakSelf enforceLocks ]; }`, call `reloadDevices` and `activateApp`, then `showWindow:` and `makeKeyAndOrderFront:`.
- In `populateMenu:`, add `Set Up Device Priority…` (symbol `list.number`) right after the separator, before `Sound Settings…`.
- `toggleDevicePriority` calls `showPriorityWindow` when turning on seeded the lists.
- `enforceLocks` calls `[ priorityWindow reloadDevices ]` when `priorityWindow.window.visible`.

- [ ] **Step 4: Build and run tests**

Run: `xcodebuild -project LockAudio.xcodeproj -scheme LockAudio -configuration Debug build 2>&1 | grep -E "error:|warning:.*Priority|BUILD"` and `./bin/test.sh`
Expected: `** BUILD SUCCEEDED **` with no warnings from the new files, and `AudioLock tests passed`

- [ ] **Step 5: Manual check with `./bin/test-build.sh`**

Reset first with `defaults delete com.lockaudio.app DevicePrioritySetUp; defaults delete com.lockaudio.app InputPriority; defaults delete com.lockaudio.app OutputPriority`.

1. Turn Device Priority on. The window opens with the current device first in both tabs.
2. Drag a connected device to the top. The lock switches to it, and an earlier menu override ends.
3. Tick Show disconnected devices. Disconnected entries appear greyed in their old places with a trash button. Untick it, reorder, tick it again: the hidden entries kept their relative places.
4. Forget a device: the alert appears. Tick "Don't ask again" and forget another: no alert.
5. Connect a device while holding a drag: the drop moves the held device (Review Focus 3).
6. Run `sudo killall coreaudiod` with the window open: rows don't all turn disconnected (Review Focus 4).
7. Close and reopen from the menu: the window comes to the front.

- [ ] **Step 6: Commit**

```bash
git add LockAudio/PriorityWindowController.h LockAudio/PriorityWindowController.m LockAudio/AppDelegate.m LockAudio.xcodeproj/project.pbxproj
git commit -m "feat(priority): add the device priority window"
```

---

### Task 5: Docs and website

**Files:**
- Modify: `CLAUDE.md`
- Modify (website repo `/Users/jesse/code/websites/lockaudio.com`): `src/lib/components/demo/LockMenu.svelte`, `src/routes/+page.svelte`

- [ ] **Step 1: Update `CLAUDE.md`**

- **Menu Bar Integration:** add the two items and the window.
- **Device Forcing Logic:** add the priority rules (target choice, override and its ending, the 2.2 fallbacks are skipped while priority is on, and the silent-move notification rule).
- **State Management:** add the eight keys.
- **File Structure:** add `PriorityWindowController.h/m`.

- [ ] **Step 2: Update the website menu mockup and features**

- In `LockMenu.svelte`, add a `Device Priority` row (off) between `Lock Output` and the Notify rows, and `Set Up Device Priority…` before `Sound Settings…`. Add a `list` icon to the `icon` snippet in the same style as the existing ones.
- In `+page.svelte`, add a feature card titled `Device priority` that says you rank your devices once and LockAudio uses the best one connected.
- Follow the site's CLAUDE.md, run `svelte-autofixer` on both files until it reports no issues, then run `npm run check` and `npm run lint`.

- [ ] **Step 3: Commit both repos**

```bash
git add CLAUDE.md && git commit -m "docs: describe device priority"
cd /Users/jesse/code/websites/lockaudio.com && git checkout -b feature/device-priority && git add -A src && git commit -m "feat: show device priority in the menu demo and features"
```

The `CHANGELOG.md` entry and version bump (2.3.0) happen at release time, not in this plan.
