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
@end

@implementation FakeLock
- (BOOL)deviceParticipates:(AudioDeviceID)deviceID { return ![self.otherDirection containsObject:@(deviceID)]; }
- (NSString *)uidForDevice:(AudioDeviceID)deviceID { return self.uids[@(deviceID)]; }
- (NSString *)nameForDevice:(AudioDeviceID)deviceID { return self.names[@(deviceID)]; }
- (void)saveToDefaults {} // keep the tests out of NSUserDefaults
- (void)savePriorityToDefaults {}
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
    }
    printf(failures == 0 ? "AudioLock tests passed\n" : "%d check(s) failed\n", failures);
    return failures == 0 ? 0 : 1;
}
