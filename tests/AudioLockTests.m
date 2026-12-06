//
//  AudioLockTests.m
//
//  Self-checking tests for the AudioLock logic that has regressed before:
//  recovering the locked device across reconnects, and contention back-off.
//  Built and run by bin/test.sh with plain clang (no Xcode test target).
//

#import "AudioLock.h"

static int failures = 0;
#define CHECK(condition) \
    do { if (!(condition)) { failures++; printf("FAIL %s:%d: %s\n", __func__, __LINE__, #condition); } } while (0)

// An AudioLock whose devices come from dictionaries instead of CoreAudio.
@interface FakeLock : AudioLock
@property (nonatomic, copy) NSDictionary<NSNumber *, NSString *> *uids;   // device id -> UID
@property (nonatomic, copy) NSDictionary<NSNumber *, NSString *> *names;  // device id -> name
@property (nonatomic, copy) NSSet<NSNumber *> *otherDirection;            // ids with no stream this way
@property (nonatomic) AudioDeviceID currentDefault;                       // 0 = unreadable
@property (nonatomic) AudioDeviceID builtIn;                              // used when it's in the device list
@property (nonatomic, copy) NSSet<NSNumber *> *mutableIDs;                // devices whose mute can be set
@property (nonatomic, strong) NSMutableSet<NSNumber *> *mutedIDs;         // devices currently muted
@property (nonatomic) OSStatus muteError;                                 // returned by setMuted: when non-zero
@property (nonatomic) BOOL muteAppliesDespiteError;                       // partial failure: some channels changed
@end

@implementation FakeLock
- (BOOL)deviceParticipates:(AudioDeviceID)deviceID { return ![self.otherDirection containsObject:@(deviceID)]; }
- (NSString *)uidForDevice:(AudioDeviceID)deviceID { return self.uids[@(deviceID)]; }
- (NSString *)nameForDevice:(AudioDeviceID)deviceID { return self.names[@(deviceID)]; }
- (void)saveToDefaults {} // keep the tests out of NSUserDefaults
- (void)savePriorityToDefaults {}
- (BOOL)canMuteDevice:(AudioDeviceID)deviceID { return [self.mutableIDs containsObject:@(deviceID)]; }
- (BOOL)isDeviceMuted:(AudioDeviceID)deviceID { return [self.mutedIDs containsObject:@(deviceID)]; }
- (OSStatus)setMuted:(BOOL)muted device:(AudioDeviceID)deviceID
{
    if (!self.mutedIDs) { self.mutedIDs = [NSMutableSet set]; }
    if (self.muteError != noErr && !self.muteAppliesDespiteError) { return self.muteError; }
    if (muted) { [self.mutedIDs addObject:@(deviceID)]; } else { [self.mutedIDs removeObject:@(deviceID)]; }
    return self.muteError;
}
- (BOOL)readCurrentDefaultDevice:(AudioDeviceID *)deviceID
{
    if (self.currentDefault == 0) { return NO; }
    *deviceID = self.currentDefault;
    return YES;
}
- (AudioDeviceID)builtInDeviceInDevices:(const AudioDeviceID *)devices count:(int)numberOfDevices
{
    for (int i = 0; i < numberOfDevices; i++) {
        if (self.builtIn != 0 && devices[i] == self.builtIn) { return self.builtIn; }
    }
    return kAudioDeviceUnknown;
}
@end

static FakeLock *lockedTo(AudioDeviceID deviceID, NSString *uid, NSString *name)
{
    FakeLock *lock = [[FakeLock alloc] initWithDirection:AudioLockDirectionInput];
    lock.forcedID = deviceID;
    lock.forcedUID = uid;
    lock.forcedName = name;
    return lock;
}

static void testKeepsConfirmedID(void)
{
    FakeLock *lock = lockedTo(10, @"uid-mic", @"Mic");
    lock.uids = @{ @10: @"uid-mic", @11: @"uid-other" };
    const AudioDeviceID devices[] = { 10, 11 };
    CHECK([lock resolveForcedDeviceInDevices:devices count:2]);
    CHECK(lock.forcedID == 10);
}

// CoreAudio can hand a disconnected device's id to a different device.
static void testRecycledIDFollowsUID(void)
{
    FakeLock *lock = lockedTo(10, @"uid-mic", @"Mic");
    lock.uids = @{ @10: @"uid-airpods", @12: @"uid-mic" };
    const AudioDeviceID devices[] = { 10, 12 };
    CHECK([lock resolveForcedDeviceInDevices:devices count:2]);
    CHECK(lock.forcedID == 12);
}

static void testRecoversByUIDAfterReconnect(void)
{
    FakeLock *lock = lockedTo(10, @"uid-mic", @"Mic");
    lock.uids = @{ @11: @"uid-other", @42: @"uid-mic" };
    lock.names = @{ @11: @"Mic" }; // a same-named device must not win over the UID
    const AudioDeviceID devices[] = { 11, 42 };
    CHECK([lock resolveForcedDeviceInDevices:devices count:2]);
    CHECK(lock.forcedID == 42);
}

// Selections saved before UIDs were stored only have a name.
static void testRecoversByNameAndBackfillsUID(void)
{
    FakeLock *lock = lockedTo(10, nil, @"Mic");
    lock.uids = @{ @42: @"uid-mic" };
    lock.names = @{ @11: @"Other", @42: @"Mic" };
    const AudioDeviceID devices[] = { 11, 42 };
    CHECK([lock resolveForcedDeviceInDevices:devices count:2]);
    CHECK(lock.forcedID == 42);
    CHECK([lock.forcedUID isEqualToString:@"uid-mic"]);
}

static void testMissingDeviceKeepsSavedSelection(void)
{
    FakeLock *lock = lockedTo(10, @"uid-mic", @"Mic");
    lock.uids = @{ @11: @"uid-other" };
    lock.names = @{ @11: @"Other" };
    const AudioDeviceID devices[] = { 11 };
    CHECK(![lock resolveForcedDeviceInDevices:devices count:1]);
    CHECK(!lock.forcedDeviceAvailable);
    CHECK(lock.forcedID == 10);
    CHECK([lock.forcedUID isEqualToString:@"uid-mic"]);
    CHECK([lock.forcedName isEqualToString:@"Mic"]);
}

// The locked device is present but only has streams in the other direction.
static void testIgnoresDeviceInOtherDirection(void)
{
    FakeLock *lock = lockedTo(10, @"uid-mic", @"Mic");
    lock.uids = @{ @10: @"uid-mic" };
    lock.names = @{ @10: @"Mic" };
    lock.otherDirection = [NSSet setWithObject:@10];
    const AudioDeviceID devices[] = { 10 };
    CHECK(![lock resolveForcedDeviceInDevices:devices count:1]);
}

static void testNothingChosenResolvesToNothing(void)
{
    FakeLock *lock = lockedTo(UINT32_MAX, nil, nil);
    lock.uids = @{ @10: @"uid-mic" };
    const AudioDeviceID devices[] = { 10 };
    CHECK(!lock.hasSelection);
    CHECK(![lock resolveForcedDeviceInDevices:devices count:1]);
}

// 8 forces inside 10 s means another app is fighting the lock.
static void testContentionBacksOffOnEighthForce(void)
{
    FakeLock *lock = lockedTo(10, @"uid-mic", @"Mic");
    for (int attempt = 0; attempt < 7; attempt++) {
        CHECK([lock recordForceAttempt]);
    }
    CHECK(!lock.backingOff);
    CHECK(![lock recordForceAttempt]);
    CHECK(lock.backingOff);

    [lock resetContention];
    CHECK(!lock.backingOff);
    CHECK([lock recordForceAttempt]);
}

#pragma mark - Priority lists

static NSDictionary *entry(NSString *uid, NSString *name)
{
    return @{ AudioLockPriorityUIDKey: uid, AudioLockPriorityNameKey: name };
}

static NSArray<NSString *> *listUIDs(AudioLock *lock)
{
    return [lock.priorityList valueForKey:AudioLockPriorityUIDKey];
}

static FakeLock *priorityLock(NSArray *list)
{
    FakeLock *lock = lockedTo(UINT32_MAX, nil, nil);
    lock.priorityList = list;
    return lock;
}

static void testMatchesEntriesByUID(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-mic", @"Mic"), entry(@"uid-air", @"AirPods") ]);
    lock.uids = @{ @10: @"uid-air", @11: @"uid-mic" };
    lock.names = @{ @10: @"AirPods", @11: @"Mic" };
    const AudioDeviceID devices[] = { 10, 11 };
    NSArray *matches = [lock matchPriorityListInDevices:devices count:2];
    CHECK([matches isEqualToArray:(@[ @11, @10 ])]);
}

static void testDisconnectedEntryMatchesUnknown(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-mic", @"Mic") ]);
    lock.uids = @{ @11: @"uid-other" };
    lock.names = @{ @11: @"Other" };
    const AudioDeviceID devices[] = { 11 };
    NSArray *matches = [lock matchPriorityListInDevices:devices count:1];
    CHECK([matches[0] isEqual:@(kAudioDeviceUnknown)]);
}

// A USB device without a serial number gets a new UID on another port.
static void testNameFallbackRekeysEntry(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-old", @"USB Mic") ]);
    lock.uids = @{ @12: @"uid-new" };
    lock.names = @{ @12: @"USB Mic" };
    const AudioDeviceID devices[] = { 12 };
    NSArray *matches = [lock matchPriorityListInDevices:devices count:1];
    CHECK([matches[0] isEqual:@12]);
    CHECK(lock.priorityList.count == 1);
    CHECK([lock.priorityList[0][AudioLockPriorityUIDKey] isEqualToString:@"uid-new"]);
}

static void testNameFallbackSkipsClaimedDevice(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-a", @"USB Mic"), entry(@"uid-gone", @"USB Mic") ]);
    lock.uids = @{ @12: @"uid-a" };
    lock.names = @{ @12: @"USB Mic" };
    const AudioDeviceID devices[] = { 12 };
    NSArray *matches = [lock matchPriorityListInDevices:devices count:1];
    CHECK([matches isEqualToArray:(@[ @12, @(kAudioDeviceUnknown) ])]);
    CHECK([lock.priorityList[1][AudioLockPriorityUIDKey] isEqualToString:@"uid-gone"]);
}

static void testRefreshesStoredName(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-air", @"AirPods") ]);
    lock.uids = @{ @10: @"uid-air" };
    lock.names = @{ @10: @"AirPods Pro" };
    const AudioDeviceID devices[] = { 10 };
    [lock matchPriorityListInDevices:devices count:1];
    CHECK([lock.priorityList[0][AudioLockPriorityNameKey] isEqualToString:@"AirPods Pro"]);
}

static void testAppendsUnseenDeviceAtBottom(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-mic", @"Mic") ]);
    lock.uids = @{ @10: @"uid-mic", @11: @"uid-new" };
    lock.names = @{ @10: @"Mic", @11: @"New" };
    const AudioDeviceID devices[] = { 11, 10 };
    NSArray *matches = [lock matchPriorityListInDevices:devices count:2];
    CHECK(lock.priorityList.count == 2);
    CHECK([lock.priorityList[1][AudioLockPriorityUIDKey] isEqualToString:@"uid-new"]);
    CHECK([lock.priorityList[1][AudioLockPriorityNameKey] isEqualToString:@"New"]);
    CHECK([matches isEqualToArray:(@[ @10, @11 ])]);
}

static void testSkipsDevicesWithoutUIDOrOtherDirection(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-mic", @"Mic") ]);
    lock.uids = @{ @10: @"uid-mic", @12: @"uid-speaker" };
    lock.names = @{ @10: @"Mic", @11: @"Virtual", @12: @"Speaker" };
    lock.otherDirection = [NSSet setWithObject:@12];
    const AudioDeviceID devices[] = { 10, 11, 12 };
    NSArray *matches = [lock matchPriorityListInDevices:devices count:3];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"uid-mic" ])]);
    CHECK([matches isEqualToArray:(@[ @10 ])]);
}

static void testForgetKeepsOrder(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"A", @"A"), entry(@"B", @"B"), entry(@"C", @"C") ]);
    [lock forgetPriorityEntryAtIndex:1];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"A", @"C" ])]);
}

static NSArray *entries(NSArray<NSString *> *uids)
{
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *uid in uids) {
        [list addObject:entry(uid, uid)];
    }
    return list;
}

static void testMoveWithAllVisible(void)
{
    FakeLock *lock = priorityLock(entries(@[ @"A", @"B", @"C" ]));
    lock.priorityOverride = YES;
    [lock movePriorityRow:2 toRow:0 visibleIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 3)]];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"C", @"A", @"B" ])]);
    CHECK(!lock.priorityOverride);
}

// Hidden (disconnected) entries travel with the visible entry they follow.
static void testMoveCarriesHiddenEntries(void)
{
    NSMutableIndexSet *visible = [NSMutableIndexSet indexSetWithIndex:0];
    [visible addIndex:2];
    [visible addIndex:4];

    FakeLock *lock = priorityLock(entries(@[ @"A", @"b", @"C", @"d", @"E" ]));
    [lock movePriorityRow:2 toRow:0 visibleIndexes:visible];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"E", @"A", @"b", @"C", @"d" ])]);

    lock = priorityLock(entries(@[ @"A", @"b", @"C", @"d", @"E" ]));
    [lock movePriorityRow:0 toRow:3 visibleIndexes:visible];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"C", @"d", @"E", @"A", @"b" ])]);
}

static void testMoveKeepsLeadingHiddenInFront(void)
{
    FakeLock *lock = priorityLock(entries(@[ @"x", @"A", @"C" ]));
    [lock movePriorityRow:1 toRow:0 visibleIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 2)]];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"x", @"C", @"A" ])]);
}

// Ranked: usb(1) liberty(2) air(3) builtin(4), device ids 1..4 with matching UIDs.
static FakeLock *rankedLock(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-usb", @"USB"), entry(@"uid-liberty", @"Liberty"),
                                     entry(@"uid-air", @"AirPods"), entry(@"uid-builtin", @"Built-in") ]);
    lock.uids = @{ @1: @"uid-usb", @2: @"uid-liberty", @3: @"uid-air", @4: @"uid-builtin", @5: @"uid-new" };
    lock.names = @{ @1: @"USB", @2: @"Liberty", @3: @"AirPods", @4: @"Built-in", @5: @"New" };
    return lock;
}

static void testTopConnectedEntryWins(void)
{
    FakeLock *lock = rankedLock();
    const AudioDeviceID devices[] = { 4, 3 };
    CHECK([lock resolvePriorityTargetInDevices:devices count:2]);
    CHECK([lock.forcedUID isEqualToString:@"uid-air"]);
    CHECK(lock.forcedID == 3);
    CHECK([lock.forcedName isEqualToString:@"AirPods"]);
    CHECK(lock.forcedDeviceAvailable);
}

static void testFallsBackAndReturns(void)
{
    FakeLock *lock = rankedLock();
    const AudioDeviceID all[] = { 1, 3, 4 };
    CHECK([lock resolvePriorityTargetInDevices:all count:3]);
    CHECK([lock.forcedUID isEqualToString:@"uid-usb"]);
    const AudioDeviceID withoutUSB[] = { 3, 4 };
    CHECK([lock resolvePriorityTargetInDevices:withoutUSB count:2]);
    CHECK([lock.forcedUID isEqualToString:@"uid-air"]);
    CHECK([lock resolvePriorityTargetInDevices:all count:3]);
    CHECK([lock.forcedUID isEqualToString:@"uid-usb"]);
}

static void testOverrideHoldsWhileConnected(void)
{
    FakeLock *lock = rankedLock();
    lock.forcedID = 3; lock.forcedUID = @"uid-air"; lock.forcedName = @"AirPods";
    lock.priorityOverride = YES;
    const AudioDeviceID devices[] = { 1, 3, 4 };
    CHECK([lock resolvePriorityTargetInDevices:devices count:3]);
    CHECK([lock.forcedUID isEqualToString:@"uid-air"]);
    CHECK(lock.priorityOverride);
}

static void testOverrideEndsOnDisconnect(void)
{
    FakeLock *lock = rankedLock();
    lock.forcedID = 3; lock.forcedUID = @"uid-air"; lock.forcedName = @"AirPods";
    lock.priorityOverride = YES;
    const AudioDeviceID airGone[] = { 2, 4 };
    CHECK([lock resolvePriorityTargetInDevices:airGone count:2]);
    CHECK([lock.forcedUID isEqualToString:@"uid-liberty"]);
    CHECK(!lock.priorityOverride);
    const AudioDeviceID airBack[] = { 2, 3, 4 };
    CHECK([lock resolvePriorityTargetInDevices:airBack count:3]);
    CHECK([lock.forcedUID isEqualToString:@"uid-liberty"]);
}

static void testNoConnectedEntryResolvesToNothing(void)
{
    FakeLock *lock = priorityLock(@[ entry(@"uid-usb", @"USB") ]);
    lock.forcedID = 1; lock.forcedUID = @"uid-usb"; lock.forcedName = @"USB";
    lock.forcedDeviceAvailable = YES;
    const AudioDeviceID none[] = { 0 };
    CHECK(![lock resolvePriorityTargetInDevices:none count:0]);
    CHECK(!lock.forcedDeviceAvailable);
    CHECK([lock.forcedUID isEqualToString:@"uid-usb"]);
}

static void testNewDeviceDoesNotBeatBuiltIn(void)
{
    FakeLock *lock = rankedLock();
    lock.priorityList = @[ entry(@"uid-builtin", @"Built-in") ];
    const AudioDeviceID devices[] = { 5, 4 };
    CHECK([lock resolvePriorityTargetInDevices:devices count:2]);
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"uid-builtin", @"uid-new" ])]);
    CHECK([lock.forcedUID isEqualToString:@"uid-builtin"]);
}

static void testSeedOrder(void)
{
    FakeLock *lock = lockedTo(12, @"uid-12", @"Twelve");
    lock.uids = @{ @10: @"uid-10", @11: @"uid-11", @12: @"uid-12" };
    lock.names = @{ @10: @"Ten", @11: @"Eleven", @12: @"Twelve" };
    lock.builtIn = 10;
    const AudioDeviceID devices[] = { 10, 11, 12 };
    [lock seedPriorityInDevices:devices count:3];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"uid-12", @"uid-10", @"uid-11" ])]);
}

static void testSeedUsesCurrentDefaultWithoutSelection(void)
{
    FakeLock *lock = lockedTo(UINT32_MAX, nil, nil);
    lock.uids = @{ @10: @"uid-10", @11: @"uid-11", @12: @"uid-12" };
    lock.names = @{ @10: @"Ten", @11: @"Eleven", @12: @"Twelve" };
    lock.builtIn = 10;
    lock.currentDefault = 11;
    const AudioDeviceID devices[] = { 10, 11, 12 };
    [lock seedPriorityInDevices:devices count:3];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"uid-11", @"uid-10", @"uid-12" ])]);
}

// 2.2 users locked to a device that's unplugged when they first turn priority on.
static void testSeedKeepsDisconnectedLockedDevice(void)
{
    FakeLock *lock = lockedTo(42, @"uid-usb", @"USB Mic");
    lock.uids = @{ @10: @"uid-10", @11: @"uid-11" };
    lock.names = @{ @10: @"Ten", @11: @"Eleven" };
    lock.builtIn = 10;
    lock.currentDefault = 11;
    const AudioDeviceID devices[] = { 10, 11 };
    [lock seedPriorityInDevices:devices count:2];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"uid-usb", @"uid-10", @"uid-11" ])]);
    CHECK([lock.priorityList[0][AudioLockPriorityNameKey] isEqualToString:@"USB Mic"]);
}

// Dropping a row where it already was isn't a reorder.
static void testNoOpMoveKeepsOverride(void)
{
    NSIndexSet *all = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 3)];
    FakeLock *lock = priorityLock(entries(@[ @"A", @"B", @"C" ]));
    lock.priorityOverride = YES;
    [lock movePriorityRow:1 toRow:1 visibleIndexes:all];
    [lock movePriorityRow:1 toRow:2 visibleIndexes:all];
    CHECK([listUIDs(lock) isEqualToArray:(@[ @"A", @"B", @"C" ])]);
    CHECK(lock.priorityOverride);
}

#pragma mark - Mute when primary away

static FakeLock *muteLock(void)
{
    FakeLock *lock = rankedLock();
    lock.muteWhenPrimaryAway = YES;
    lock.mutedIDs = [NSMutableSet set];
    return lock;
}

#define DEVICES(...) const AudioDeviceID d[] = { __VA_ARGS__ }; int n = (int)(sizeof(d) / sizeof(d[0]))

static void testNoMuteWhenPrimaryConnected(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObject:@3];
    DEVICES(1, 3);
    CHECK([lock resolvePriorityTargetInDevices:d count:n]);
    CHECK([lock.forcedUID isEqualToString:@"uid-usb"]);
    CHECK(!lock.muteWanted);
}

static void testMutesHighestMutableFallback(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    DEVICES(2, 3, 4);
    CHECK([lock resolvePriorityTargetInDevices:d count:n]);
    CHECK([lock.forcedUID isEqualToString:@"uid-air"]);
    CHECK(lock.muteWanted);
    CHECK(!lock.muteUnavailable);
}

static void testNoMutableFallbackUsesNormalTarget(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet set];
    DEVICES(2, 4);
    CHECK([lock resolvePriorityTargetInDevices:d count:n]);
    CHECK([lock.forcedUID isEqualToString:@"uid-liberty"]);
    CHECK(!lock.muteWanted);
    CHECK(lock.muteUnavailable);
}

static void testOverrideNeverMuted(void)
{
    FakeLock *lock = muteLock();
    lock.forcedID = 2; lock.forcedUID = @"uid-liberty"; lock.forcedName = @"Liberty";
    lock.priorityOverride = YES;
    lock.mutableIDs = [NSSet setWithObject:@3];
    DEVICES(2, 3);
    CHECK([lock resolvePriorityTargetInDevices:d count:n]);
    CHECK([lock.forcedUID isEqualToString:@"uid-liberty"]);
    CHECK(!lock.muteWanted);
}

static void testMuteSettingOffKeepsNormalTarget(void)
{
    FakeLock *lock = muteLock();
    lock.muteWhenPrimaryAway = NO;
    lock.mutableIDs = [NSSet setWithObject:@3];
    DEVICES(2, 3);
    CHECK([lock resolvePriorityTargetInDevices:d count:n]);
    CHECK([lock.forcedUID isEqualToString:@"uid-liberty"]);
    CHECK(!lock.muteWanted);
}

// Resolves and reconciles in one step, the way enforcement does.
static BOOL step(FakeLock *lock, const AudioDeviceID *devices, int count)
{
    [lock resolvePriorityTargetInDevices:devices count:count];
    return [lock reconcileMuteInDevices:devices count:count];
}

static FakeLock *mutedAirLock(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    const AudioDeviceID d[] = { 3, 4 };
    step(lock, d, 2);
    return lock;
}

static void testReconcileMutesOnceAndRecords(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    DEVICES(3, 4);
    CHECK(step(lock, d, n));
    CHECK([lock.mutedIDs containsObject:@3]);
    CHECK([lock.mutedByLockUIDs isEqualToArray:(@[ @"uid-air" ])]);
    CHECK([lock.muteEngagedUID isEqualToString:@"uid-air"]);
}

static void testReconcileRespectsHandUnmute(void)
{
    FakeLock *lock = mutedAirLock();
    [lock.mutedIDs removeObject:@3];
    DEVICES(3, 4);
    CHECK(!step(lock, d, n));
    CHECK(![lock.mutedIDs containsObject:@3]);
}

static void testReconcileLeavesUserMutedDevice(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    [lock.mutedIDs addObject:@3];
    DEVICES(3, 4);
    CHECK(!step(lock, d, n));
    CHECK(lock.mutedByLockUIDs.count == 0);
    const AudioDeviceID back[] = { 1, 3 };
    step(lock, back, 2);
    CHECK([lock.mutedIDs containsObject:@3]);
}

static void testRecoveryUnmutes(void)
{
    FakeLock *lock = mutedAirLock();
    DEVICES(1, 3);
    step(lock, d, n);
    CHECK(![lock.mutedIDs containsObject:@3]);
    CHECK(lock.mutedByLockUIDs.count == 0);
    CHECK(lock.muteEngagedUID == nil);
}

static void testFallbackChangeMovesMute(void)
{
    FakeLock *lock = mutedAirLock();
    const AudioDeviceID airGone[] = { 4 };
    CHECK(step(lock, airGone, 1));
    CHECK([lock.mutedIDs containsObject:@4]);
    CHECK([lock.mutedByLockUIDs isEqualToArray:(@[ @"uid-air", @"uid-builtin" ])]);
    DEVICES(1, 3, 4);
    step(lock, d, n);
    CHECK(![lock.mutedIDs containsObject:@3]);
    CHECK(![lock.mutedIDs containsObject:@4]);
    CHECK(lock.mutedByLockUIDs.count == 0);
}

static void testDisconnectedMutedDeviceStaysRecorded(void)
{
    FakeLock *lock = mutedAirLock();
    const AudioDeviceID airAway[] = { 1 };
    step(lock, airAway, 1);
    CHECK([lock.mutedByLockUIDs isEqualToArray:(@[ @"uid-air" ])]);
    DEVICES(1, 3);
    step(lock, d, n);
    CHECK(![lock.mutedIDs containsObject:@3]);
    CHECK(lock.mutedByLockUIDs.count == 0);
}

static void testReleaseUnmutesConnected(void)
{
    FakeLock *lock = mutedAirLock();
    DEVICES(3);
    [lock releaseMuteInDevices:d count:n];
    CHECK(![lock.mutedIDs containsObject:@3]);
    CHECK(lock.mutedByLockUIDs.count == 0);
    CHECK(lock.muteEngagedUID == nil);
}

static void testRecordedDeviceNotReMutedAfterRelaunch(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    lock.mutedByLockUIDs = @[ @"uid-air" ];
    DEVICES(3, 4);
    CHECK(!step(lock, d, n));
    CHECK(![lock.mutedIDs containsObject:@3]);
    CHECK([lock.mutedByLockUIDs isEqualToArray:(@[ @"uid-air" ])]);
}

// A rejected mute isn't "engaged": the next pass tries again.
static void testFailedMuteIsRetried(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    lock.muteError = kAudioHardwareUnspecifiedError;
    DEVICES(3, 4);
    CHECK(!step(lock, d, n));
    CHECK(lock.muteEngagedUID == nil);
    lock.muteError = noErr;
    CHECK(step(lock, d, n));
    CHECK([lock.mutedIDs containsObject:@3]);
}

// Some channels muted, one rejected: still recorded, so it gets unmuted later.
static void testPartialMuteIsRecorded(void)
{
    FakeLock *lock = muteLock();
    lock.mutableIDs = [NSSet setWithObjects:@3, @4, nil];
    lock.muteError = kAudioHardwareUnspecifiedError;
    lock.muteAppliesDespiteError = YES;
    DEVICES(3, 4);
    step(lock, d, n);
    CHECK([lock.mutedByLockUIDs isEqualToArray:(@[ @"uid-air" ])]);
}

// Quitting keeps the record of a device the user unmuted by hand, so the next
// launch doesn't mute it again; a device still muted is unmuted on quit.
static void testQuitKeepsHandUnmutedRecord(void)
{
    FakeLock *lock = mutedAirLock();
    [lock.mutedIDs removeObject:@3];
    DEVICES(3, 4);
    [lock releaseMuteForQuitInDevices:d count:n];
    CHECK([lock.mutedByLockUIDs isEqualToArray:(@[ @"uid-air" ])]);

    FakeLock *relaunched = muteLock();
    relaunched.mutableIDs = lock.mutableIDs;
    relaunched.mutedIDs = lock.mutedIDs;
    relaunched.mutedByLockUIDs = lock.mutedByLockUIDs;
    CHECK(!step(relaunched, d, n));
    CHECK(![relaunched.mutedIDs containsObject:@3]);
}

static void testQuitUnmutesStillMuted(void)
{
    FakeLock *lock = mutedAirLock();
    DEVICES(3, 4);
    [lock releaseMuteForQuitInDevices:d count:n];
    CHECK(![lock.mutedIDs containsObject:@3]);
    CHECK(lock.mutedByLockUIDs.count == 0);
}

int main(void)
{
    @autoreleasepool {
        testKeepsConfirmedID();
        testRecycledIDFollowsUID();
        testRecoversByUIDAfterReconnect();
        testRecoversByNameAndBackfillsUID();
        testMissingDeviceKeepsSavedSelection();
        testIgnoresDeviceInOtherDirection();
        testNothingChosenResolvesToNothing();
        testContentionBacksOffOnEighthForce();
        testMatchesEntriesByUID();
        testDisconnectedEntryMatchesUnknown();
        testNameFallbackRekeysEntry();
        testNameFallbackSkipsClaimedDevice();
        testRefreshesStoredName();
        testAppendsUnseenDeviceAtBottom();
        testSkipsDevicesWithoutUIDOrOtherDirection();
        testForgetKeepsOrder();
        testMoveWithAllVisible();
        testMoveCarriesHiddenEntries();
        testMoveKeepsLeadingHiddenInFront();
        testTopConnectedEntryWins();
        testFallsBackAndReturns();
        testOverrideHoldsWhileConnected();
        testOverrideEndsOnDisconnect();
        testNoConnectedEntryResolvesToNothing();
        testNewDeviceDoesNotBeatBuiltIn();
        testSeedOrder();
        testSeedUsesCurrentDefaultWithoutSelection();
        testSeedKeepsDisconnectedLockedDevice();
        testNoOpMoveKeepsOverride();
        testNoMuteWhenPrimaryConnected();
        testMutesHighestMutableFallback();
        testNoMutableFallbackUsesNormalTarget();
        testOverrideNeverMuted();
        testMuteSettingOffKeepsNormalTarget();
        testReconcileMutesOnceAndRecords();
        testReconcileRespectsHandUnmute();
        testReconcileLeavesUserMutedDevice();
        testRecoveryUnmutes();
        testFallbackChangeMovesMute();
        testDisconnectedMutedDeviceStaysRecorded();
        testReleaseUnmutesConnected();
        testRecordedDeviceNotReMutedAfterRelaunch();
        testFailedMuteIsRetried();
        testPartialMuteIsRecorded();
        testQuitKeepsHandUnmutedRecord();
        testQuitUnmutesStillMuted();
    }
    printf(failures == 0 ? "AudioLock tests passed\n" : "%d check(s) failed\n", failures);
    return failures == 0 ? 0 : 1;
}
