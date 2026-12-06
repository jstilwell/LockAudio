# Mute When Primary Disconnects Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Per-direction option in the priority window to mute the fallback device while the #1-ranked device is disconnected.

**Architecture:** `AudioLock` decides the target and whether it should be muted (in `resolvePriorityTargetInDevices:count:`). It also performs and records the mutes it makes (`reconcileMuteInDevices:count:` / `releaseMuteInDevices:count:`), with the CoreAudio mute calls in overridable methods so `FakeLock` can test it all. `AppDelegate` calls those from enforcement, toggles, and quit, and shows the menu row and notification. The window adds one checkbox per tab.

**Tech Stack:** Objective-C (ARC), AppKit, CoreAudio, macOS 13+. Tests: `./bin/test.sh`.

**Spec:** `docs/superpowers/specs/2026-12-06-device-priority-design.md`, section "Addendum: mute when the primary device disconnects". The rest of the spec still applies.

## Global Constraints

- macOS 13.0 target; no new dependencies; Objective-C only.
- Off by default. With the box unticked, behavior is exactly the current priority behavior.
- Only acts while Device Priority is on and the lock is on.
- Checkbox copy, verbatim: `Mute input if primary device disconnects` / `Mute output if primary device disconnects`.
- New keys: `InputMuteWhenPrimaryAway`, `OutputMuteWhenPrimaryAway` (BOOL), `InputMutedByLock`, `OutputMutedByLock` (array of UIDs LockAudio muted). They're loaded in `-loadFromDefaults` and saved in `-savePriorityToDefaults`, which `FakeLock` already stubs out.
- LockAudio never unmutes a device it didn't mute.
- Debug builds use `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=` (no Mac Development cert on this machine).

## Review Focus

1. **The muted device disconnects while muted:** its UID stays recorded and it's unmuted when it next appears with mute no longer wanted, so it doesn't stay muted forever. Test in Task 1.
2. **The fallback changes during one outage** (fallback A drops, B takes over): B is muted, and A's record stays until A can be unmuted. Test in Task 1.
3. **Quit or crash while muted:** relaunch with the primary connected unmutes the recorded device. Covered by Task 1's recovery test, since the record is persisted, plus a manual check in Task 2.
4. **Devices with per-channel mute only** (no main-element mute): `canMuteDevice:` and `setMuted:` fall back to channels 1–8. Manual check in Task 2 (HyperX, SoundCore).
5. **Turning the option, priority, or the lock off while muted:** the device is released (unmuted). Manual check in Task 2.

---

### Task 1: Mute selection and bookkeeping in AudioLock

**Files:**
- Modify: `LockAudio/AudioLock.h`, `LockAudio/AudioLock.m`
- Test: `tests/AudioLockTests.m`

**Interfaces:**
- Produces (in `AudioLock.h`, under "Device priority"):
  ```objc
  /// Persisted per direction: mute the fallback while the #1 entry is away.
  @property (nonatomic) BOOL muteWhenPrimaryAway;
  /// Persisted: UIDs this lock muted and still has to unmute.
  @property (nonatomic, copy) NSArray<NSString *> *mutedByLockUIDs;
  /// Set by resolvePriorityTargetInDevices:count:. muteWanted: the target
  /// should be muted. muteUnavailable: the #1 entry is away but no connected
  /// entry can be muted, so the normal target is used unmuted.
  @property (nonatomic, readonly) BOOL muteWanted;
  @property (nonatomic, readonly) BOOL muteUnavailable;
  /// The device this lock muted for the current outage (in memory), nil when
  /// not engaged. Hand-unmuting it doesn't clear this, so it isn't re-muted.
  @property (nonatomic, readonly, copy, nullable) NSString *muteEngagedUID;

  - (BOOL)canMuteDevice:(AudioDeviceID)deviceID;   // settable mute: main element, else channels 1–8
  - (BOOL)isDeviceMuted:(AudioDeviceID)deviceID;
  - (OSStatus)setMuted:(BOOL)muted device:(AudioDeviceID)deviceID;

  /// Call after resolvePriorityTargetInDevices:count:. Applies muteWanted to
  /// the target. Mutes once per outage, recording the UID only if the device
  /// wasn't already muted. Unmutes recorded devices that are connected and no
  /// longer wanted muted. Returns YES if it muted a device on this call.
  - (BOOL)reconcileMuteInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;
  /// Unmutes every recorded device that's connected, and ends the engagement.
  - (void)releaseMuteInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;
  ```

- [ ] **Step 1: Extend `FakeLock` and write the failing tests**

Add to `FakeLock`: `@property NSSet<NSNumber *> *mutable;` and `@property NSMutableSet<NSNumber *> *muted;`. Override:
- `canMuteDevice:` to return membership in `mutable`.
- `isDeviceMuted:` to return membership in `muted`.
- `setMuted:device:` to add or remove the ID and return `noErr`.

Use `rankedLock()` (usb 1, liberty 2, air 3, builtin 4) with `muteWhenPrimaryAway = YES` unless the test says otherwise.

```objc
static void testNoMuteWhenPrimaryConnected(void)   // devices {1,3}, mutable {3} → target usb, !muteWanted
static void testMutesHighestMutableFallback(void)  // devices {2,3,4}, mutable {3,4} → target air (liberty skipped), muteWanted
static void testNoMutableFallbackUsesNormalTarget(void) // devices {2,4}, mutable {} → target liberty, !muteWanted, muteUnavailable
static void testOverrideNeverMuted(void)           // override on liberty(2), devices {2,3}, mutable {3} → target liberty, !muteWanted
static void testMuteSettingOffKeepsNormalTarget(void) // muteWhenPrimaryAway NO, devices {2,3}, mutable {3} → target liberty, !muteWanted

static void testReconcileMutesOnceAndRecords(void)  // devices {3,4}, mutable {3,4}: resolve+reconcile → returns YES, muted ∋ 3, mutedByLockUIDs == [uid-air], muteEngagedUID == uid-air
static void testReconcileRespectsHandUnmute(void)   // after the above, remove 3 from muted; resolve+reconcile → returns NO, muted ∌ 3
static void testReconcileLeavesUserMutedDevice(void) // muted = {3} beforehand; reconcile → NO, mutedByLockUIDs empty; primary back (devices {1,3}) → muted still ∋ 3
static void testRecoveryUnmutes(void)               // muted via reconcile, then devices {1,3}: resolve+reconcile → muted ∌ 3, mutedByLockUIDs empty, muteEngagedUID nil
static void testFallbackChangeMovesMute(void)       // air muted; air gone, devices {4}, mutable {3,4} → builtin muted, mutedByLockUIDs == [uid-air, uid-builtin]; then devices {1,3,4} → muted ∌ 3 and ∌ 4, record empty
static void testDisconnectedMutedDeviceStaysRecorded(void) // air muted; primary back but air away (devices {1}) → mutedByLockUIDs == [uid-air]; devices {1,3} → muted ∌ 3, record empty
static void testReleaseUnmutesConnected(void)       // air muted; releaseMuteInDevices {3} → muted ∌ 3, record empty, muteEngagedUID nil
static void testRecordedDeviceNotReMutedAfterRelaunch(void) // fresh lock, mutedByLockUIDs = [uid-air], muted = {} (hand-unmuted before quit), devices {3,4}, mutable {3,4} → reconcile returns NO, muted ∌ 3, record unchanged
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `./bin/test.sh`
Expected: compile failure on `muteWhenPrimaryAway`.

- [ ] **Step 3: Implement**

- **`resolvePriorityTargetInDevices:`**: reset `muteWanted` and `muteUnavailable` to NO first. On the override path, leave them NO. Otherwise, when `muteWhenPrimaryAway` is on and the list's first entry isn't connected:
  - Pick the first connected entry where `canMuteDevice:` is YES and set `muteWanted`.
  - If there's none, set `muteUnavailable` and fall through to the normal pick.
- **`reconcileMuteInDevices:`**
  - When `muteWanted` and `forcedUID` differs from `muteEngagedUID`, the outage is new (or the fallback changed). Set `muteEngagedUID = forcedUID`.
  - Mute only if the device isn't already muted and its UID isn't already in `mutedByLockUIDs`. A recorded UID means LockAudio muted it earlier, and if it's unmuted now, the user did that by hand, possibly before a relaunch. When muting, append the UID, save, and return YES.
  - When not wanted, clear `muteEngagedUID`.
  - Then, in both cases, unmute each recorded UID that's connected, isn't the current engaged UID, and is matched to a device ID through `uidForDevice:`. Remove each one you unmute.
- **`releaseMuteInDevices:`**: clear `muteEngagedUID` and `muteWanted`, then unmute and remove every recorded UID that's connected.
- **CoreAudio**: `kAudioDevicePropertyMute` (UInt32) in `streamScope`, on `kAudioObjectPropertyElementMain`. If that isn't settable, use each element 1–8 that is. `isDeviceMuted:` reads main, else element 1.

- [ ] **Step 4: Run tests to verify they pass**

Run: `./bin/test.sh`
Expected: `AudioLock tests passed`

- [ ] **Step 5: Commit**

```bash
git add LockAudio/AudioLock.h LockAudio/AudioLock.m tests/AudioLockTests.m
git commit -m "feat(priority): mute the fallback while the primary device is away"
```

---

### Task 2: Wire it into the app and the window

**Files:**
- Modify: `LockAudio/AppDelegate.m`, `LockAudio/PriorityWindowController.m`

**Interfaces:**
- Consumes: Task 1's whole block.

- [ ] **Step 1: AppDelegate**

- **`enforceLock:`** (priority path): right after `resolvePriorityTargetInDevices:` returns YES, call `reconcileMuteInDevices:`. If it returns YES, post a notification through `postNotificationForLock:kind:title:body:`:
  - Kind: `@"muted"`
  - Title: `<Input|Output> muted`
  - Body: `<primary name> disconnected. LockAudio muted <forcedName>.`
  - The primary name is `priorityList[0][name]`.
- **`enforceLocks`**: for a lock that is off, or when priority is off, call `releaseMuteInDevices:` with the same device list.
- **`applicationWillTerminate:`**: add it, and call `releaseMuteInDevices:` for both locks with one `connectedDeviceIDs` fetch, skipping it if the list is nil.
- **`deviceSelected:`**: needs no change. An override makes `muteWanted` NO, so reconcile unmutes.
- **`appendSectionForLock:`**: before the contention row, when priority is on, add a disabled row:
  - `<Input|Output> muted until <primary name> reconnects` when `muteEngagedUID` is set.
  - `Couldn’t mute: no connected <input|output> device can be muted` when `muteUnavailable`.

- [ ] **Step 2: Window checkbox**

Add `_muteCheckbox` as its own row under the controls row, using `checkboxWithTitle:target:action:`.
- On direction change and in `rebuildRows`, set its title to `Mute <input|output> if primary device disconnects` and its state from `currentLock.muteWhenPrimaryAway`.
- On toggle, set the property, call `savePriorityToDefaults`, then `_onChange(lock)`.

- [ ] **Step 3: Build and test**

Run: `xcodebuild -project LockAudio.xcodeproj -scheme LockAudio -configuration Debug -derivedDataPath build/DerivedData -arch arm64 CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build 2>&1 | grep -E "error:|warning: |BUILD"` and `./bin/test.sh`
Expected: `** BUILD SUCCEEDED **` with no warnings, and `AudioLock tests passed`

- [ ] **Step 4: Check the mute calls on real hardware (read-back only)**

Build a scratch tool against `AudioLock.m` that, for each connected device, prints `canMuteDevice:` per direction. Expected to match the earlier probe: Mac Studio Speakers, HyperX, SoundCore, and Teams Audio yes; RØDECaster and the monitors no. Don't toggle mutes from the tool; muting is the user's manual check.

- [ ] **Step 5: Commit**

```bash
git add LockAudio/AppDelegate.m LockAudio/PriorityWindowController.m
git commit -m "feat(priority): add the mute option to the window and menu"
```

---

### Task 3: Docs and website

- [ ] **Step 1:** In local `CLAUDE.md` (gitignored, so no commit), add the mute rule to the Device Forcing Logic priority bullet and the four keys to State Management.
- [ ] **Step 2:** On the website branch `feature/device-priority`, append to the Device Priority paragraph in `src/routes/+page.svelte`: ` Or have it mute instead when your main device drops.` Run `svelte-autofixer`, `npx prettier --check`, and `npx eslint` on the file, then commit `feat: mention the mute option`.
