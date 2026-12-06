//
//  AudioLock.m
//  LockAudio
//

#import "AudioLock.h"

os_log_t LockAudioLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create("com.lockaudio.app", "audio");
    });
    return log;
}

// NSUserDefaults keys. The input keys keep their original names ("Device",
// "DeviceName", "NotificationsEnabled") for backward compatibility.
static NSString* const kPrefInputDevice = @"Device";
static NSString* const kPrefInputDeviceName = @"DeviceName";
static NSString* const kPrefInputDeviceUID = @"DeviceUID";
static NSString* const kPrefInputNotificationsEnabled = @"NotificationsEnabled";
// "ShowInputOptions" / "ShowOutputOptions" hold whether the lock is on; the
// names are from when the same switch was labelled "Show … Options".
static NSString* const kPrefShowInputOptions = @"ShowInputOptions";
// Pre-2.2 pause flags, only read to migrate them (see loadFromDefaults).
static NSString* const kPrefInputPaused = @"InputPaused";

static NSString* const kPrefOutputDevice = @"OutputDevice";
static NSString* const kPrefOutputDeviceName = @"OutputDeviceName";
static NSString* const kPrefOutputDeviceUID = @"OutputDeviceUID";
static NSString* const kPrefOutputNotificationsEnabled = @"OutputNotificationsEnabled";
static NSString* const kPrefShowOutputOptions = @"ShowOutputOptions";
static NSString* const kPrefOutputPaused = @"OutputPaused";

static NSString* const kPrefInputPriority = @"InputPriority";
static NSString* const kPrefOutputPriority = @"OutputPriority";
static NSString* const kPrefInputPriorityOverride = @"InputPriorityOverride";
static NSString* const kPrefOutputPriorityOverride = @"OutputPriorityOverride";
static NSString* const kPrefInputMuteWhenPrimaryAway = @"InputMuteWhenPrimaryAway";
static NSString* const kPrefOutputMuteWhenPrimaryAway = @"OutputMuteWhenPrimaryAway";
static NSString* const kPrefInputMutedByLock = @"InputMutedByLock";
static NSString* const kPrefOutputMutedByLock = @"OutputMutedByLock";

NSString * const AudioLockPriorityUIDKey = @"uid";
NSString * const AudioLockPriorityNameKey = @"name";

// Contention: this many forces inside the window means another app is setting
// the default device right back, so stop fighting it for a while. Ordinary
// churn (AirPods settling after connect) stays well under this.
static const NSUInteger kContestedForceCount = 8;
static const NSTimeInterval kContestedWindow = 10.0;
static const NSTimeInterval kContestedBackoff = 60.0;

@implementation AudioLock

{
    NSString *_defaultsKey;
    NSString *_defaultsNameKey;
    NSString *_defaultsUIDKey;
    NSString *_notificationsKey;
    NSString *_enabledKey;
    NSString *_pausedKey;
    NSString *_priorityKey;
    NSString *_priorityOverrideKey;
    NSString *_muteWhenPrimaryAwayKey;
    NSString *_mutedByLockKey;
    NSMutableDictionary<NSNumber *, NSNumber *> *_participationCache;
    NSMutableArray<NSDate *> *_recentForces;
    NSString *_failedMuteUID; // a mute that was rejected; retried on the next pass
}


- (instancetype)initWithDirection:(AudioLockDirection)direction
{
    self = [super init];
    if (self) {
        BOOL isInput = (direction == AudioLockDirectionInput);
        _direction = direction;
        _defaultsKey = isInput ? kPrefInputDevice : kPrefOutputDevice;
        _defaultsNameKey = isInput ? kPrefInputDeviceName : kPrefOutputDeviceName;
        _defaultsUIDKey = isInput ? kPrefInputDeviceUID : kPrefOutputDeviceUID;
        _notificationsKey = isInput ? kPrefInputNotificationsEnabled : kPrefOutputNotificationsEnabled;
        _enabledKey = isInput ? kPrefShowInputOptions : kPrefShowOutputOptions;
        _pausedKey = isInput ? kPrefInputPaused : kPrefOutputPaused;
        _priorityKey = isInput ? kPrefInputPriority : kPrefOutputPriority;
        _priorityOverrideKey = isInput ? kPrefInputPriorityOverride : kPrefOutputPriorityOverride;
        _priorityList = @[];
        _muteWhenPrimaryAwayKey = isInput ? kPrefInputMuteWhenPrimaryAway : kPrefOutputMuteWhenPrimaryAway;
        _mutedByLockKey = isInput ? kPrefInputMutedByLock : kPrefOutputMutedByLock;
        _mutedByLockUIDs = @[];
        _forcedID = UINT32_MAX;
        _forcedName = nil;
        _forcedUID = nil;
        _participationCache = [NSMutableDictionary dictionary];
        _recentForces = [NSMutableArray array];
    }
    return self;
}

+ (void)registerDefaults
{
    [[NSUserDefaults standardUserDefaults] registerDefaults:@{
        // Output locking is opt-in: notifications default off and no output
        // device is forced until the user chooses one.
        kPrefInputNotificationsEnabled: @YES,
        kPrefOutputNotificationsEnabled: @NO,
        // The input lock is on by default (common case); the output lock is
        // off by default (users opt in via "Lock Output").
        kPrefShowInputOptions: @YES,
        kPrefShowOutputOptions: @NO,
    }];
}

- (NSString *)directionName
{
    return _direction == AudioLockDirectionInput ? @"input" : @"output";
}

- (NSString *)capitalizedDirectionName
{
    return _direction == AudioLockDirectionInput ? @"Input" : @"Output";
}

- (BOOL)enabled
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:_enabledKey];
}

- (void)setEnabled:(BOOL)enabled
{
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:_enabledKey];
}

- (BOOL)notificationsEnabled
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:_notificationsKey];
}

- (void)setNotificationsEnabled:(BOOL)notificationsEnabled
{
    [[NSUserDefaults standardUserDefaults] setBool:notificationsEnabled forKey:_notificationsKey];
}

- (BOOL)hasSelection
{
    return _forcedID != UINT32_MAX || _forcedUID != nil || _forcedName != nil;
}

- (AudioLockStatus)status
{
    if (!self.enabled) {
        return AudioLockStatusOff;
    }
    if (!self.hasSelection) {
        return AudioLockStatusUnset;
    }
    if (self.backingOff) {
        return AudioLockStatusContested;
    }
    return _forcedDeviceAvailable ? AudioLockStatusActive : AudioLockStatusMissing;
}

- (BOOL)recordForceAttempt
{
    NSDate *now = [NSDate date];
    [_recentForces addObject:now];
    NSIndexSet *stale = [_recentForces indexesOfObjectsPassingTest:^BOOL(NSDate *date, NSUInteger idx, BOOL *stop) {
        return [now timeIntervalSinceDate:date] > kContestedWindow;
    }];
    [_recentForces removeObjectsAtIndexes:stale];

    if (_recentForces.count < kContestedForceCount) {
        return YES;
    }

    [_recentForces removeAllObjects];
    _backoffUntil = [now dateByAddingTimeInterval:kContestedBackoff];
    return NO;
}

- (BOOL)isBackingOff
{
    return _backoffUntil != nil && _backoffUntil.timeIntervalSinceNow > 0;
}

- (void)resetContention
{
    _backoffUntil = nil;
    [_recentForces removeAllObjects];
}

+ (NSData *)connectedDeviceIDs
{
    AudioObjectPropertyAddress devicesAddress = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    UInt32 propertySize = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(
        kAudioObjectSystemObject,
        &devicesAddress,
        0,
        NULL,
        &propertySize);

    if (status != noErr) {
        LAError("connectedDeviceIDs: size read failed (OSStatus %d)", (int)status);
        return nil;
    }
    if (propertySize == 0) {
        return [NSData data];
    }

    NSMutableData *data = [NSMutableData dataWithLength:propertySize];
    status = AudioObjectGetPropertyData(
        kAudioObjectSystemObject,
        &devicesAddress,
        0,
        NULL,
        &propertySize,
        data.mutableBytes);

    if (status != noErr) {
        LAError("connectedDeviceIDs: device list read failed (OSStatus %d)", (int)status);
        return nil;
    }

    // The read reports how many bytes it actually filled; a device can vanish
    // between the size query and the read, so trust the returned size.
    data.length = propertySize - (propertySize % sizeof(AudioDeviceID));
    return data;
}

- (void)invalidateDeviceCache
{
    [_participationCache removeAllObjects];
}


- (AudioObjectPropertySelector)defaultDeviceSelector
{
    return _direction == AudioLockDirectionInput
        ? kAudioHardwarePropertyDefaultInputDevice
        : kAudioHardwarePropertyDefaultOutputDevice;
}

- (AudioObjectPropertyScope)streamScope
{
    return _direction == AudioLockDirectionInput
        ? kAudioDevicePropertyScopeInput
        : kAudioDevicePropertyScopeOutput;
}

- (void)loadFromDefaults
{
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];

    // Before 2.2 a lock could be shown but paused. There is one switch now, so
    // a paused lock becomes an off lock instead of silently starting to enforce.
    if ([prefs boolForKey:_pausedKey]) {
        self.enabled = NO;
    }
    [prefs removeObjectForKey:_pausedKey];

    NSInteger savedId = [prefs integerForKey:_defaultsKey];

    // 0 is the "never set" sentinel — initialise to the built-in-default marker.
    if (savedId == 0) {
        [prefs setInteger:UINT32_MAX forKey:_defaultsKey];
        savedId = UINT32_MAX;
    }

    _forcedID = (AudioDeviceID)savedId;
    _forcedName = [prefs stringForKey:_defaultsNameKey];
    _forcedUID = [prefs stringForKey:_defaultsUIDKey];

    // Drop anything malformed rather than trust a hand-edited plist.
    NSMutableArray *list = [NSMutableArray array];
    for (id item in [prefs arrayForKey:_priorityKey]) {
        if ([item isKindOfClass:[NSDictionary class]]
            && [item[AudioLockPriorityUIDKey] isKindOfClass:[NSString class]]) {
            NSString *name = [item[AudioLockPriorityNameKey] isKindOfClass:[NSString class]]
                ? item[AudioLockPriorityNameKey] : item[AudioLockPriorityUIDKey];
            [list addObject:@{ AudioLockPriorityUIDKey: item[AudioLockPriorityUIDKey],
                               AudioLockPriorityNameKey: name }];
        }
    }
    _priorityList = list;
    _priorityOverride = [prefs boolForKey:_priorityOverrideKey];
    _muteWhenPrimaryAway = [prefs boolForKey:_muteWhenPrimaryAwayKey];
    NSMutableArray *muted = [NSMutableArray array];
    for (id uid in [prefs arrayForKey:_mutedByLockKey]) {
        if ([uid isKindOfClass:[NSString class]]) {
            [muted addObject:uid];
        }
    }
    _mutedByLockUIDs = muted;
}

- (void)saveToDefaults
{
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    [prefs setInteger:_forcedID forKey:_defaultsKey];

    // Mirror nil -> remove so a new selection can't be shadowed by the previous
    // device's leftover identity. If a freshly chosen device's UID read fails
    // (forcedUID nil) we must clear the old UID, otherwise recovery would match
    // the device the user just switched away from.
    if (_forcedName != nil) {
        [prefs setObject:_forcedName forKey:_defaultsNameKey];
    } else {
        [prefs removeObjectForKey:_defaultsNameKey];
    }
    if (_forcedUID != nil) {
        [prefs setObject:_forcedUID forKey:_defaultsUIDKey];
    } else {
        [prefs removeObjectForKey:_defaultsUIDKey];
    }
}

- (BOOL)deviceParticipates:(AudioDeviceID)deviceID
{
    NSNumber *cached = _participationCache[@(deviceID)];
    if (cached != nil) {
        return cached.boolValue;
    }

    BOOL participates = [self readDeviceParticipates:deviceID];
    _participationCache[@(deviceID)] = @(participates);
    return participates;
}

- (BOOL)readDeviceParticipates:(AudioDeviceID)deviceID
{
    UInt32 propertySize = 0;


    AudioObjectPropertyAddress streamsAddress = {
        kAudioDevicePropertyStreams,
        self.streamScope,
        kAudioObjectPropertyElementMain
    };

    OSStatus status = AudioObjectGetPropertyDataSize(
        deviceID,
        &streamsAddress,
        0,
        NULL,
        &propertySize);

    // Fail closed: only report participation when we positively read at least
    // one stream in this direction. A read failure returns NO so we never
    // force/auto-pick/list a device we can't confirm has streams here; a
    // transiently-failed forced device simply recovers on the next rebuild.
    if (status != noErr) {
        LAError("deviceParticipates: stream-size read failed for device %u (OSStatus %d); treating as non-participating",
              (unsigned int)deviceID, (int)status);
        return NO;
    }

    return propertySize > 0;
}

- (NSString *)uidForDevice:(AudioDeviceID)deviceID
{
    AudioObjectPropertyAddress uidAddress = {
        kAudioDevicePropertyDeviceUID,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    CFStringRef uid = NULL;
    UInt32 propertySize = sizeof(uid);

    OSStatus status = AudioObjectGetPropertyData(
        deviceID,
        &uidAddress,
        0,
        NULL,
        &propertySize,
        &uid);

    if (status != noErr || uid == NULL) {
        return nil;
    }

    return (__bridge_transfer NSString *)uid;
}

- (NSString *)nameForDevice:(AudioDeviceID)deviceID
{
    // kAudioObjectPropertyName is the CFString form of the deprecated
    // kAudioDevicePropertyDeviceName (same value, so names persisted by older
    // versions still match); it has no 256-byte truncation or encoding caveats.
    AudioObjectPropertyAddress nameAddress = {
        kAudioObjectPropertyName,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    CFStringRef name = NULL;
    UInt32 propertySize = sizeof(name);

    OSStatus status = AudioObjectGetPropertyData(
        deviceID,
        &nameAddress,
        0,
        NULL,
        &propertySize,
        &name);

    if (status != noErr || name == NULL) {
        return nil;
    }

    NSString *result = (__bridge_transfer NSString *)name;

    // An empty name can't identify or label a device; treat it as unreadable so
    // it never matches a forced selection or appears as a blank menu row.
    return result.length > 0 ? result : nil;
}


- (BOOL)readCurrentDefaultDevice:(AudioDeviceID *)deviceID
{
    AudioDeviceID current = kAudioDeviceUnknown;
    UInt32 propertySize = sizeof(current);

    AudioObjectPropertyAddress address = {
        self.defaultDeviceSelector,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    OSStatus status = AudioObjectGetPropertyData(
        kAudioObjectSystemObject,
        &address,
        0,
        NULL,
        &propertySize,
        &current);

    if (status != noErr) {
        LAError("readCurrentDefaultDevice: %{public}@ read failed (OSStatus %d)", self.directionName, (int)status);
        return NO;
    }

    *deviceID = current;
    return YES;
}

// 0 when the transport type can't be read.
- (UInt32)transportTypeForDevice:(AudioDeviceID)deviceID
{
    AudioObjectPropertyAddress transportAddress = {
        kAudioDevicePropertyTransportType,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };

    UInt32 transportType = 0;
    UInt32 propertySize = sizeof(transportType);
    OSStatus status = AudioObjectGetPropertyData(
        deviceID,
        &transportAddress,
        0,
        NULL,
        &propertySize,
        &transportType);

    return status == noErr ? transportType : 0;
}

- (BOOL)isBluetoothDevice:(AudioDeviceID)deviceID
{
    UInt32 transportType = [self transportTypeForDevice:deviceID];
    return transportType == kAudioDeviceTransportTypeBluetooth
        || transportType == kAudioDeviceTransportTypeBluetoothLE;
}

- (AudioDeviceID)builtInDeviceInDevices:(const AudioDeviceID *)devices

                                  count:(int)numberOfDevices
{
    for ( int index = 0; index < numberOfDevices; index++ )
    {
        AudioDeviceID deviceID = devices[index];

        // Only consider devices that have a stream in this direction, so the
        // output fallback lands on built-in *speakers* and the input fallback on
        // the built-in *mic* (these are distinct CoreAudio devices).
        if ( ![self deviceParticipates:deviceID] )
        {
            continue;
        }

        if ( [self transportTypeForDevice:deviceID] == kAudioDeviceTransportTypeBuiltIn )
        {
            return deviceID;
        }
    }

    return kAudioDeviceUnknown;
}

- (OSStatus)applyForce:(AudioDeviceID)deviceID
{
    AudioObjectPropertyAddress address = {
        self.defaultDeviceSelector,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 size = sizeof(AudioDeviceID);
    return AudioObjectSetPropertyData(
        kAudioObjectSystemObject,
        &address,
        0,
        NULL,
        size,
        &deviceID);
}

// Resolves the forced device to a currently-connected AudioDeviceID that
// participates in this direction. The forced AudioDeviceID can change across
// disconnect/reconnect, so we re-derive it on every enforcement pass:
//   1. If the saved `forcedID` is still present AND still identifies the same
//      device (its UID matches `forcedUID`), keep it. CoreAudio can recycle an
//      AudioDeviceID for a different physical device, so when we have a UID we
//      confirm it rather than trusting the bare id.
//   2. Otherwise match by stable UID (kAudioDevicePropertyDeviceUID) — this is
//      the reliable key and fixes output recovery, since a device's display
//      name can change (AirPods codec mode) but its UID does not.
//   3. Otherwise fall back to the display name (covers installs saved before
//      UIDs were persisted) and backfill the UID so future recovery is robust.
// Every match is filtered by `deviceParticipates:` so we never force a device
// that has no stream in this direction. On a successful re-match the new id is
// persisted. When the device isn't connected we keep the saved id/name/UID
// untouched so it can recover later.
- (BOOL)resolveForcedDeviceInDevices:(const AudioDeviceID *)devices
                               count:(int)numberOfDevices
{
    _forcedDeviceAvailable = [self findForcedDeviceInDevices:devices count:numberOfDevices];
    return _forcedDeviceAvailable;
}

- (BOOL)findForcedDeviceInDevices:(const AudioDeviceID *)devices
                            count:(int)numberOfDevices
{
    NSString *dirName = self.directionName;

    // Nothing forced yet (and no saved identity to recover from).
    if ( !self.hasSelection )
    {
        return NO;
    }

    // 1. Saved id still present, participating, and (when we have a UID) still
    //    the same physical device? Keep it.
    if ( _forcedID < UINT32_MAX )
    {
        for ( int index = 0; index < numberOfDevices; index++ )
        {
            if ( devices[index] != _forcedID )
            {
                continue;
            }
            if ( ![self deviceParticipates:devices[index]] )
            {
                break; // id present but not in our direction — try UID/name.
            }
            if ( _forcedUID != nil )
            {
                // We have a stable UID, so the bare id is only trustworthy if it
                // still identifies the same device. Require a positive UID match:
                // a mismatch (id recycled) OR an unreadable UID both fall through
                // to the authoritative UID search rather than risk the wrong one.
                NSString *uid = [self uidForDevice:devices[index]];
                if ( ![_forcedUID isEqualToString:uid] )
                {
                    LADebug("forced %{public}@ id %u no longer confirms UID %{public}@; re-resolving by UID",
                           dirName, (unsigned int)_forcedID, _forcedUID );
                    break; // fall through to UID search.
                }
            }
            else
            {
                // Install saved before UIDs were persisted. Backfill now so the
                // id gets UID-confirmed from here on, instead of waiting for a
                // disconnect to route through the name fallback.
                NSString *uid = [self uidForDevice:devices[index]];
                if ( uid != nil )
                {
                    LADebug("backfilling %{public}@ UID %{public}@ for device %u", dirName, uid, (unsigned int)_forcedID );
                    self.forcedUID = uid;
                    [self saveToDefaults];
                }
            }
            return YES;
        }
    }

    // 2. Match by stable UID.
    if ( _forcedUID != nil )
    {
        for ( int index = 0; index < numberOfDevices; index++ )
        {
            if ( ![self deviceParticipates:devices[index]] )
            {
                continue;
            }
            NSString *uid = [self uidForDevice:devices[index]];
            if ( uid != nil && [uid isEqualToString:_forcedUID] )
            {
                LADebug("forced %{public}@ recovered by UID: %{public}@ -> %u", dirName, uid, (unsigned int)devices[index] );
                _forcedID = devices[index];
                [self saveToDefaults];
                return YES;
            }
        }
    }

    // 3. Fall back to display name; backfill the UID for next time.
    if ( _forcedName != nil )
    {
        for ( int index = 0; index < numberOfDevices; index++ )
        {
            if ( ![self deviceParticipates:devices[index]] )
            {
                continue;
            }
            NSString *nameStr = [self nameForDevice:devices[index]];
            if ( nameStr != nil && [nameStr isEqualToString:_forcedName] )
            {
                LADebug("forced %{public}@ recovered by name: %{public}@ -> %u", dirName, nameStr, (unsigned int)devices[index] );
                _forcedID = devices[index];
                self.forcedUID = [self uidForDevice:devices[index]];
                [self saveToDefaults];
                return YES;
            }
        }
    }

    return NO;
}

#pragma mark - Device priority

- (void)savePriorityToDefaults
{
    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    [prefs setObject:_priorityList forKey:_priorityKey];
    [prefs setBool:_priorityOverride forKey:_priorityOverrideKey];
    [prefs setBool:_muteWhenPrimaryAway forKey:_muteWhenPrimaryAwayKey];
    [prefs setObject:_mutedByLockUIDs forKey:_mutedByLockKey];
}

- (NSArray<NSNumber *> *)matchPriorityListInDevices:(const AudioDeviceID *)devices
                                              count:(int)numberOfDevices
{
    NSMutableArray<NSDictionary *> *list = [_priorityList mutableCopy];
    NSMutableArray<NSNumber *> *matches = [NSMutableArray array];
    for (NSUInteger i = 0; i < list.count; i++) {
        [matches addObject:@(kAudioDeviceUnknown)];
    }
    BOOL changed = NO;

    // Read each participating device's UID and name once.
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    NSMutableArray *uids = [NSMutableArray array];
    NSMutableArray *names = [NSMutableArray array];
    for (int index = 0; index < numberOfDevices; index++) {
        if (![self deviceParticipates:devices[index]]) {
            continue;
        }
        [ids addObject:@(devices[index])];
        [uids addObject:[self uidForDevice:devices[index]] ?: [NSNull null]];
        [names addObject:[self nameForDevice:devices[index]] ?: [NSNull null]];
    }
    NSMutableIndexSet *claimed = [NSMutableIndexSet indexSet];

    // 1. By UID.
    for (NSUInteger e = 0; e < list.count; e++) {
        NSUInteger d = [uids indexOfObject:list[e][AudioLockPriorityUIDKey]];
        if (d != NSNotFound && ![claimed containsIndex:d]) {
            matches[e] = ids[d];
            [claimed addIndex:d];
        }
    }

    // 2. By exact name for entries whose UID isn't connected, re-keying the
    //    entry (a USB device without a serial number changes UID with port).
    for (NSUInteger e = 0; e < list.count; e++) {
        if (matches[e].unsignedIntValue != kAudioDeviceUnknown) {
            continue;
        }
        for (NSUInteger d = 0; d < ids.count; d++) {
            if ([claimed containsIndex:d] || uids[d] == [NSNull null]
                || ![names[d] isEqual:list[e][AudioLockPriorityNameKey]]) {
                continue;
            }
            LADebug("%{public}@ priority entry '%{public}@' re-keyed by name: %{public}@ -> %{public}@",
                    self.directionName, names[d], list[e][AudioLockPriorityUIDKey], uids[d]);
            list[e] = @{ AudioLockPriorityUIDKey: uids[d], AudioLockPriorityNameKey: names[d] };
            matches[e] = ids[d];
            [claimed addIndex:d];
            changed = YES;
            break;
        }
    }

    // 3. Refresh stored names (AirPods rename themselves, for one).
    for (NSUInteger e = 0; e < list.count; e++) {
        NSUInteger d = [ids indexOfObject:matches[e]];
        if (d != NSNotFound && names[d] != [NSNull null]
            && ![names[d] isEqualToString:list[e][AudioLockPriorityNameKey]]) {
            list[e] = @{ AudioLockPriorityUIDKey: list[e][AudioLockPriorityUIDKey], AudioLockPriorityNameKey: names[d] };
            changed = YES;
        }
    }

    // 4. Append unseen devices at the bottom. A device without a readable UID
    //    can't be remembered, so it's skipped.
    for (NSUInteger d = 0; d < ids.count; d++) {
        if ([claimed containsIndex:d] || uids[d] == [NSNull null]) {
            continue;
        }
        NSString *name = names[d] != [NSNull null] ? names[d] : uids[d];
        [list addObject:@{ AudioLockPriorityUIDKey: uids[d], AudioLockPriorityNameKey: name }];
        [matches addObject:ids[d]];
        [claimed addIndex:d];
        changed = YES;
    }

    if (changed) {
        _priorityList = list;
        [self savePriorityToDefaults];
    }
    return matches;
}

- (void)forgetPriorityEntryAtIndex:(NSUInteger)index
{
    if (index >= _priorityList.count) {
        return;
    }
    NSMutableArray *list = [_priorityList mutableCopy];
    [list removeObjectAtIndex:index];
    _priorityList = list;
    [self savePriorityToDefaults];
}

- (void)movePriorityRow:(NSUInteger)row
                  toRow:(NSUInteger)dropRow
         visibleIndexes:(NSIndexSet *)visibleIndexes
{
    // Each visible entry starts a block carrying the hidden entries after it;
    // hidden entries before the first visible one are a fixed prefix.
    NSMutableArray *prefix = [NSMutableArray array];
    NSMutableArray<NSMutableArray *> *blocks = [NSMutableArray array];
    for (NSUInteger i = 0; i < _priorityList.count; i++) {
        if ([visibleIndexes containsIndex:i]) {
            [blocks addObject:[NSMutableArray arrayWithObject:_priorityList[i]]];
        } else {
            [(blocks.lastObject ?: prefix) addObject:_priorityList[i]];
        }
    }
    if (row >= blocks.count || dropRow > blocks.count) {
        return;
    }

    if (dropRow == row || dropRow == row + 1) {
        return; // dropped where it was: not a reorder, so the override stands
    }

    NSMutableArray *moved = blocks[row];
    [blocks removeObjectAtIndex:row];
    [blocks insertObject:moved atIndex:(dropRow > row ? dropRow - 1 : dropRow)];

    NSMutableArray *list = prefix;
    for (NSArray *block in blocks) {
        [list addObjectsFromArray:block];
    }
    _priorityList = list;
    _priorityOverride = NO;
    [self savePriorityToDefaults];
}

- (BOOL)resolvePriorityTargetInDevices:(const AudioDeviceID *)devices
                                 count:(int)numberOfDevices
{
    NSArray<NSNumber *> *matches = [self matchPriorityListInDevices:devices count:numberOfDevices];
    _muteWanted = NO;
    _muteUnavailable = NO;

    if (_priorityOverride) {
        if ([self resolveForcedDeviceInDevices:devices count:numberOfDevices]) {
            return YES;
        }
        LADebug("%{public}@ override device '%{public}@' gone; priority list resumes", self.directionName, _forcedName);
        _priorityOverride = NO;
        [self savePriorityToDefaults];
    }

    // Primary (#1) away and the option on: prefer a fallback that can be muted.
    BOOL wantMute = _muteWhenPrimaryAway && matches.count > 0
                 && matches[0].unsignedIntValue == kAudioDeviceUnknown;
    if (wantMute) {
        BOOL anyMutable = NO;
        for (NSNumber *match in matches) {
            if (match.unsignedIntValue != kAudioDeviceUnknown && [self canMuteDevice:match.unsignedIntValue]) {
                anyMutable = YES;
                break;
            }
        }
        _muteWanted = anyMutable;
        _muteUnavailable = !anyMutable;
    }

    for (NSUInteger e = 0; e < matches.count; e++) {
        AudioDeviceID deviceID = matches[e].unsignedIntValue;
        if (deviceID == kAudioDeviceUnknown || (_muteWanted && ![self canMuteDevice:deviceID])) {
            continue;
        }
        NSDictionary *target = _priorityList[e];
        BOOL changed = _forcedID != deviceID || ![_forcedUID isEqualToString:target[AudioLockPriorityUIDKey]];
        _forcedID = deviceID;
        self.forcedUID = target[AudioLockPriorityUIDKey];
        self.forcedName = target[AudioLockPriorityNameKey];
        _forcedDeviceAvailable = YES;
        if (changed) {
            [self saveToDefaults];
        }
        return YES;
    }

    _forcedDeviceAvailable = NO;
    return NO;
}

- (void)seedPriorityInDevices:(const AudioDeviceID *)devices
                        count:(int)numberOfDevices
{
    NSMutableArray *list = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];

    AudioDeviceID first = kAudioDeviceUnknown;
    if (self.hasSelection && [self resolveForcedDeviceInDevices:devices count:numberOfDevices]) {
        first = _forcedID;
    } else if (self.hasSelection && _forcedUID != nil) {
        // The locked device is unplugged right now: it still goes first, so it
        // takes over again when it's back (as it would have without priority).
        [list addObject:@{ AudioLockPriorityUIDKey: _forcedUID,
                           AudioLockPriorityNameKey: _forcedName ?: _forcedUID }];
        [seen addObject:_forcedUID];
    } else {
        [self readCurrentDefaultDevice:&first];
    }

    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithObjects:
        @(first), @([self builtInDeviceInDevices:devices count:numberOfDevices]), nil];
    for (int index = 0; index < numberOfDevices; index++) {
        [order addObject:@(devices[index])];
    }

    for (NSNumber *number in order) {
        AudioDeviceID deviceID = number.unsignedIntValue;
        BOOL connected = NO;
        for (int index = 0; index < numberOfDevices && !connected; index++) {
            connected = devices[index] == deviceID;
        }
        if (deviceID == kAudioDeviceUnknown || !connected || ![self deviceParticipates:deviceID]) {
            continue;
        }
        NSString *uid = [self uidForDevice:deviceID];
        if (uid == nil || [seen containsObject:uid]) {
            continue;
        }
        [seen addObject:uid];
        [list addObject:@{ AudioLockPriorityUIDKey: uid,
                           AudioLockPriorityNameKey: [self nameForDevice:deviceID] ?: uid }];
    }
    _priorityList = list;
    [self savePriorityToDefaults];
}

#pragma mark - Mute when primary away

// Mute elements that can be set: the main element, else channels 1–8.
// shortcut: channels 1–8 only; upgrade to the stream channel count if a device
// with more channels and no main-element mute shows up.
- (NSArray<NSNumber *> *)settableMuteElementsForDevice:(AudioDeviceID)deviceID
{
    AudioObjectPropertyAddress address = { kAudioDevicePropertyMute, self.streamScope, kAudioObjectPropertyElementMain };
    Boolean settable = false;
    if (AudioObjectHasProperty(deviceID, &address)
        && AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable) {
        return @[ @(kAudioObjectPropertyElementMain) ];
    }
    NSMutableArray *elements = [NSMutableArray array];
    for (AudioObjectPropertyElement element = 1; element <= 8; element++) {
        address.mElement = element;
        settable = false;
        if (AudioObjectHasProperty(deviceID, &address)
            && AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable) {
            [elements addObject:@(element)];
        }
    }
    return elements;
}

- (BOOL)canMuteDevice:(AudioDeviceID)deviceID
{
    return [self settableMuteElementsForDevice:deviceID].count > 0;
}

- (BOOL)isDeviceMuted:(AudioDeviceID)deviceID
{
    NSNumber *element = [self settableMuteElementsForDevice:deviceID].firstObject;
    if (element == nil) {
        return NO;
    }
    AudioObjectPropertyAddress address = { kAudioDevicePropertyMute, self.streamScope, element.unsignedIntValue };
    UInt32 muted = 0;
    UInt32 size = sizeof(muted);
    return AudioObjectGetPropertyData(deviceID, &address, 0, NULL, &size, &muted) == noErr && muted != 0;
}

- (OSStatus)setMuted:(BOOL)muted device:(AudioDeviceID)deviceID
{
    NSArray<NSNumber *> *elements = [self settableMuteElementsForDevice:deviceID];
    if (elements.count == 0) {
        return kAudioHardwareUnsupportedOperationError;
    }
    OSStatus result = noErr;
    UInt32 value = muted ? 1 : 0;
    for (NSNumber *element in elements) {
        AudioObjectPropertyAddress address = { kAudioDevicePropertyMute, self.streamScope, element.unsignedIntValue };
        OSStatus status = AudioObjectSetPropertyData(deviceID, &address, 0, NULL, sizeof(value), &value);
        if (status != noErr) {
            result = status;
        }
    }
    return result;
}

// Unmutes recorded devices that are connected, except `keepUID`. With
// `keepUnmuted`, a recorded device that's already unmuted (by hand) keeps its
// record instead of being cleared.
- (void)unmuteRecordedInDevices:(const AudioDeviceID *)devices
                          count:(int)numberOfDevices
                         except:(nullable NSString *)keepUID
                    keepUnmuted:(BOOL)keepUnmuted
{
    if (_mutedByLockUIDs.count == 0) {
        return;
    }
    NSMutableArray *remaining = [_mutedByLockUIDs mutableCopy];
    for (int index = 0; index < numberOfDevices; index++) {
        NSString *uid = [self uidForDevice:devices[index]];
        if (uid == nil || ![remaining containsObject:uid] || [uid isEqualToString:keepUID]
            || (keepUnmuted && ![self isDeviceMuted:devices[index]])) {
            continue;
        }
        OSStatus status = [self setMuted:NO device:devices[index]];
        if (status == noErr) {
            LADebug("%{public}@ unmuted %{public}@", self.directionName, uid);
            [remaining removeObject:uid];
        } else {
            LAError("%{public}@ unmute of %{public}@ failed: OSStatus %d", self.directionName, uid, (int)status);
        }
    }
    if (remaining.count != _mutedByLockUIDs.count) {
        _mutedByLockUIDs = remaining;
        [self savePriorityToDefaults];
    }
}

- (BOOL)reconcileMuteInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices
{
    BOOL mutedNow = NO;
    if (_muteWanted && _forcedUID != nil) {
        if (![_forcedUID isEqualToString:_muteEngagedUID]) {
            BOOL retry = [_forcedUID isEqualToString:_failedMuteUID];
            if (!retry && ([_mutedByLockUIDs containsObject:_forcedUID] || [self isDeviceMuted:_forcedID])) {
                // Already muted, or recorded from earlier and unmuted since:
                // the user did that (maybe before a relaunch), so leave it.
                _muteEngagedUID = [_forcedUID copy];
            } else {
                OSStatus status = [self setMuted:YES device:_forcedID];
                // Record even a rejected or partial mute: some channels may have
                // changed, and an unmute of an unmuted device is harmless.
                if (![_mutedByLockUIDs containsObject:_forcedUID]) {
                    _mutedByLockUIDs = [_mutedByLockUIDs arrayByAddingObject:_forcedUID];
                    [self savePriorityToDefaults];
                }
                if (status == noErr) {
                    LADebug("%{public}@ primary away; muted %{public}@", self.directionName, _forcedName);
                    _muteEngagedUID = [_forcedUID copy];
                    _failedMuteUID = nil;
                    mutedNow = YES;
                } else {
                    LAError("%{public}@ mute of %{public}@ failed: OSStatus %d", self.directionName, _forcedName, (int)status);
                    _failedMuteUID = [_forcedUID copy];
                }
            }
        }
    } else {
        _muteEngagedUID = nil;
        _failedMuteUID = nil;
    }
    // Never unmute the device that's meant to be muted right now.
    [self unmuteRecordedInDevices:devices count:numberOfDevices
                           except:(_muteWanted ? _forcedUID : nil) keepUnmuted:NO];
    return mutedNow;
}

- (void)releaseMuteInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices
{
    _muteEngagedUID = nil;
    _failedMuteUID = nil;
    _muteWanted = NO;
    [self unmuteRecordedInDevices:devices count:numberOfDevices except:nil keepUnmuted:NO];
}

- (void)releaseMuteForQuitInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices
{
    _muteEngagedUID = nil;
    _failedMuteUID = nil;
    [self unmuteRecordedInDevices:devices count:numberOfDevices except:nil keepUnmuted:YES];
}

@end
