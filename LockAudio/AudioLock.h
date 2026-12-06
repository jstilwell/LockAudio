//
//  AudioLock.h
//  LockAudio
//
//  Encapsulates the state and CoreAudio plumbing for forcing the system's
//  default device in one direction (input or output) to a user-chosen device.
//  AppDelegate owns one AudioLock per direction.
//

#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <os/log.h>

NS_ASSUME_NONNULL_BEGIN

/// Shared unified-logging handle (subsystem com.lockaudio.app). Debug-level
/// messages are not persisted in release builds and are visible live with
/// `log stream --predicate 'process == "LockAudio"' --level debug` (which is
/// what bin/test-build.sh tails). Object arguments must use %{public}@ or the
/// log shows <private> in place of device names.
os_log_t LockAudioLog(void);
#define LADebug(fmt, ...) os_log_debug(LockAudioLog(), fmt, ##__VA_ARGS__)
#define LAError(fmt, ...) os_log_error(LockAudioLog(), fmt, ##__VA_ARGS__)


typedef NS_ENUM(NSUInteger, AudioLockDirection) {
    AudioLockDirectionInput,
    AudioLockDirectionOutput,
};

/// What a lock is doing right now, for the status item icon/tooltip and menu.
typedef NS_ENUM(NSUInteger, AudioLockStatus) {
    AudioLockStatusOff,        // Switched off: no section in the menu, not enforcing.
    AudioLockStatusUnset,      // On, but no device chosen yet (output default).
    AudioLockStatusActive,     // Enforcing; the forced device is connected.
    AudioLockStatusMissing,    // The forced device isn't connected.
    AudioLockStatusContested,  // Backing off: another app keeps changing it.
};

/// Keys of a priority-list entry (an NSDictionary of strings).
extern NSString * const AudioLockPriorityUIDKey;   // @"uid": CoreAudio device UID
extern NSString * const AudioLockPriorityNameKey;  // @"name": last-seen display name

@interface AudioLock : NSObject

/// The direction this lock controls.
@property (nonatomic, readonly) AudioLockDirection direction;

/// AudioDeviceID currently being forced. UINT32_MAX means "built-in default"
/// has not been resolved to a concrete device yet (matches the legacy sentinel).
@property (nonatomic) AudioDeviceID forcedID;

/// Human-readable name of the forced device. Used as a *fallback* to recover
/// the ID across disconnect/reconnect for installs saved before `forcedUID`
/// existed. Prefer `forcedUID` — the display name can change (e.g. AirPods
/// codec-mode changes, localization), which is why output recovery was flaky.
@property (nonatomic, copy, nullable) NSString *forcedName;

/// Stable, persistent CoreAudio device UID (kAudioDevicePropertyDeviceUID) of
/// the forced device. Unlike the display name this is intended for persistence
/// and does not change across disconnect/reconnect, so it is the primary key
/// used to recover the AudioDeviceID (which *does* change).
@property (nonatomic, copy, nullable) NSString *forcedUID;

/// YES while the forced device was found among the connected devices on the
/// last `resolveForcedDeviceInDevices:count:`.
@property (nonatomic) BOOL forcedDeviceAvailable;

/// When the forced device was first seen missing (nil while it's connected).
/// The built-in fallback only applies for a short grace period after this, so
/// the user can pick another device while the locked one is away. Starts as
/// distantPast at launch and when the lock is switched on: a device that was
/// already away then didn't "just disconnect".
@property (nonatomic, strong, nullable) NSDate *missingSince;

/// Notifications for this direction are suppressed until this time (set after
/// a user-initiated switch, whose echo shouldn't read as "forced").
@property (nonatomic, strong, nullable) NSDate *suppressNotificationsUntil;

/// Time of the last forced-device notification, for the minimum-gap throttle.
@property (nonatomic, strong, nullable) NSDate *lastNotificationTime;

/// Consecutive failed force attempts; bounds automatic retries.
@property (nonatomic) NSUInteger consecutiveForceFailures;

/// Designated initializer. All NSUserDefaults keys are derived from the
/// direction (input keeps the original pre-2.0 key names).
- (instancetype)initWithDirection:(AudioLockDirection)direction NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

/// Registers default values for both directions' preferences.
+ (void)registerDefaults;

/// "input" / "output", for logs and user-facing text.
@property (nonatomic, readonly) NSString *directionName;

/// "Input" / "Output", for titles.
@property (nonatomic, readonly) NSString *capitalizedDirectionName;

/// Persisted: whether this lock is switched on. Off removes its section from
/// the menu and stops enforcing; the chosen device stays saved. Stored under
/// the pre-2.2 "Show…Options" key, which already meant this.
@property (nonatomic) BOOL enabled;

/// Persisted: whether to post a notification when the lock forces back.
@property (nonatomic) BOOL notificationsEnabled;

/// YES once a device has been chosen (or recovered from saved id/UID/name).
@property (nonatomic, readonly) BOOL hasSelection;

/// The current status, derived from the properties above and contention.
@property (nonatomic, readonly) AudioLockStatus status;

/// Records a force about to be applied and returns NO if it should be skipped
/// because the lock is fighting another app (too many forces in a short
/// window). In that case the lock backs off until `backoffUntil`.
- (BOOL)recordForceAttempt;

/// Non-nil while backing off after contention.
@property (nonatomic, readonly, nullable) NSDate *backoffUntil;

/// YES while `backoffUntil` is in the future.
@property (nonatomic, readonly, getter=isBackingOff) BOOL backingOff;

/// Clears contention state (on a user-initiated switch or lock toggle).
- (void)resetContention;

/// Resolves the forced device to a currently-connected AudioDeviceID that
/// participates in this direction (by id, then UID, then name), updating
/// `forcedID` / `forcedUID` / `forcedDeviceAvailable` and persisting any
/// re-match. Returns `forcedDeviceAvailable`.
- (BOOL)resolveForcedDeviceInDevices:(const AudioDeviceID *)devices
                               count:(int)numberOfDevices;

/// The CoreAudio selector for this direction's default device
/// (kAudioHardwarePropertyDefaultInputDevice / …OutputDevice).
@property (nonatomic, readonly) AudioObjectPropertySelector defaultDeviceSelector;

/// The CoreAudio device-property scope for this direction's streams
/// (kAudioDevicePropertyScopeInput / …Output). Used to decide whether a device
/// participates in this direction.
@property (nonatomic, readonly) AudioObjectPropertyScope streamScope;

/// Loads forcedID/forcedName/forcedUID from NSUserDefaults.
- (void)loadFromDefaults;

/// Persists the current forcedID (and forcedName when non-nil) to NSUserDefaults.
- (void)saveToDefaults;

/// Reads the system's current device list (kAudioHardwarePropertyDevices) as
/// a packed array of AudioDeviceID. Returns nil if CoreAudio can't be queried
/// (e.g. while coreaudiod restarts) — callers must treat that as "no devices",
/// never as an error to act on. Fetch this once per rebuild and share it
/// between locks; it's an IPC round-trip.
+ (nullable NSData *)connectedDeviceIDs;

/// YES if `deviceID` has at least one stream in this lock's direction. Results
/// are memoized until `invalidateDeviceCache` so a rebuild that asks about the
/// same device several times pays for one CoreAudio round-trip.
- (BOOL)deviceParticipates:(AudioDeviceID)deviceID;

/// Drops memoized per-device answers. Call at the start of every rebuild; the
/// device list can change between CoreAudio notifications.
- (void)invalidateDeviceCache;


/// Reads the stable persistent UID (kAudioDevicePropertyDeviceUID) for a device,
/// or nil if it can't be read. This UID survives disconnect/reconnect even
/// though the AudioDeviceID does not.
- (nullable NSString *)uidForDevice:(AudioDeviceID)deviceID;

/// Reads a device's display name (kAudioObjectPropertyName), or nil if it
/// can't be read or is empty.

- (nullable NSString *)nameForDevice:(AudioDeviceID)deviceID;

/// Reads the system's current default device for this direction into
/// `deviceID`. Returns NO (leaving it untouched) if CoreAudio can't be read.
- (BOOL)readCurrentDefaultDevice:(AudioDeviceID *)deviceID;

/// YES if `deviceID` connects over Bluetooth (AirPods and other headsets).
- (BOOL)isBluetoothDevice:(AudioDeviceID)deviceID;

/// Finds the built-in device (built-in speakers for output, built-in mic for
/// input) among `devices` that participates in this direction, identified by
/// CoreAudio transport type (kAudioDeviceTransportTypeBuiltIn) rather than its
/// localized name. Returns kAudioDeviceUnknown if there is no participating
/// built-in device. Used as the fallback target when the forced device
/// disconnects, so macOS doesn't pick an arbitrary other device.
- (AudioDeviceID)builtInDeviceInDevices:(const AudioDeviceID *)devices
                                  count:(int)numberOfDevices;


/// Sets the system's default device for this direction. Returns the OSStatus.
- (OSStatus)applyForce:(AudioDeviceID)deviceID;

#pragma mark - Device priority

/// Ranked devices for this direction, best first. Each entry has
/// AudioLockPriorityUIDKey and AudioLockPriorityNameKey. Persisted under
/// InputPriority / OutputPriority and loaded by -loadFromDefaults.
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *priorityList;

/// Persisted (Input/OutputPriorityOverride): the forced device is a menu pick
/// that outranks the list while it stays connected.
@property (nonatomic) BOOL priorityOverride;

/// Writes priorityList and priorityOverride to NSUserDefaults.
- (void)savePriorityToDefaults;

/// Matches entries to connected participating devices (by UID, then by exact
/// name for entries whose UID isn't connected, re-keying them), refreshes
/// stored names, then appends unseen devices at the bottom. Returns
/// @(AudioDeviceID) per entry, aligned with priorityList after appending;
/// kAudioDeviceUnknown where an entry isn't connected.
- (NSArray<NSNumber *> *)matchPriorityListInDevices:(const AudioDeviceID *)devices
                                              count:(int)numberOfDevices;

/// Removes one entry; the rest keep their order.
- (void)forgetPriorityEntryAtIndex:(NSUInteger)index;

/// Table-style move. `row` and `dropRow` count visible rows only; dropRow is
/// the insertion point (0…visible count). Hidden entries travel with the
/// visible entry they follow; hidden entries before the first visible one stay
/// in front. Clears priorityOverride (reordering is a newer, deliberate choice).
- (void)movePriorityRow:(NSUInteger)row
                  toRow:(NSUInteger)dropRow
         visibleIndexes:(NSIndexSet *)visibleIndexes;

/// Persisted per direction: mute the fallback while the #1 entry is away.
@property (nonatomic) BOOL muteWhenPrimaryAway;

/// Persisted: UIDs this lock muted and still has to unmute.
@property (nonatomic, copy) NSArray<NSString *> *mutedByLockUIDs;

/// Set by resolvePriorityTargetInDevices:count:. muteWanted: the target should
/// be muted. muteUnavailable: the #1 entry is away but no connected entry can
/// be muted, so the normal target is used unmuted.
@property (nonatomic, readonly) BOOL muteWanted;
@property (nonatomic, readonly) BOOL muteUnavailable;

/// The device muted for the current outage (in memory); nil when not engaged.
/// Hand-unmuting it doesn't clear this, so it isn't muted again.
@property (nonatomic, readonly, copy, nullable) NSString *muteEngagedUID;

/// YES if the device's mute can be set in this direction (main element, else
/// channels 1–8).
- (BOOL)canMuteDevice:(AudioDeviceID)deviceID;
- (BOOL)isDeviceMuted:(AudioDeviceID)deviceID;
- (OSStatus)setMuted:(BOOL)muted device:(AudioDeviceID)deviceID;

/// Call after resolvePriorityTargetInDevices:count:. Mutes the target once per
/// outage when muteWanted (recording it only if LockAudio did the muting), and
/// unmutes recorded devices that are connected and no longer wanted muted.
/// Returns YES if it muted a device on this call.
- (BOOL)reconcileMuteInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;

/// Unmutes every recorded device that's connected and ends the engagement
/// (option, priority, or lock switched off; app quitting).
- (void)releaseMuteInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;

/// Like releaseMuteInDevices:count:, for quitting: a recorded device the user
/// already unmuted keeps its record, so the next launch doesn't mute it again.
- (void)releaseMuteForQuitInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices;

/// Sets forcedID / forcedUID / forcedName / forcedDeviceAvailable to the
/// target: the override device while it's connected (otherwise the override is
/// cleared), else the highest-ranked connected entry. Appends unseen devices as
/// a side effect. Returns NO, with forcedDeviceAvailable NO and the forced
/// identity untouched, when no entry is connected.
- (BOOL)resolvePriorityTargetInDevices:(const AudioDeviceID *)devices
                                 count:(int)numberOfDevices;

/// Replaces priorityList: the lock's resolved forced device, or else the
/// current system default; then the built-in device; then the other
/// participating devices in `devices` order. Deduplicated by UID; devices
/// without a UID are skipped.
- (void)seedPriorityInDevices:(const AudioDeviceID *)devices
                        count:(int)numberOfDevices;

@end

NS_ASSUME_NONNULL_END
