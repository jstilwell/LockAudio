//
//  PriorityWindowController.h
//  LockAudio
//
//  The "Device Priority" window: one draggable ranked list per direction,
//  with remembered (disconnected) devices that can be shown and forgotten.
//

#import <Cocoa/Cocoa.h>
#import "AudioLock.h"

NS_ASSUME_NONNULL_BEGIN

@interface PriorityWindowController : NSWindowController

/// `onChange` runs after every reorder or forget with the edited lock;
/// AppDelegate re-enforces so the new order applies immediately.
- (instancetype)initWithInputLock:(AudioLock *)inputLock
                       outputLock:(AudioLock *)outputLock
                         onChange:(void (^)(AudioLock *lock))onChange;

/// Re-matches both lists against the connected devices and redraws. Does
/// nothing while CoreAudio can't be queried, so the last state stays shown.
- (void)reloadDevices;

@end

NS_ASSUME_NONNULL_END
