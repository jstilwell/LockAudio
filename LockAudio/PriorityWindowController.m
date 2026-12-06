//
//  PriorityWindowController.m
//  LockAudio
//

#import "PriorityWindowController.h"

static NSString* const kPrefShowDisconnectedPriorityDevices = @"ShowDisconnectedPriorityDevices";
static NSString* const kPrefSkipForgetDeviceConfirmation = @"SkipForgetDeviceConfirmation";
static NSPasteboardType const kPriorityRowType = @"com.lockaudio.priority-row";

@interface PriorityWindowController () <NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation PriorityWindowController
{
    AudioLock *_inputLock;
    AudioLock *_outputLock;
    void (^_onChange)(void);
    NSSegmentedControl *_directionControl;
    NSTableView *_tableView;
    NSButton *_showDisconnectedCheckbox;
    // Connected AudioDeviceID per list entry (kAudioDeviceUnknown if away),
    // from the last reloadDevices, keyed by direction.
    NSDictionary<NSNumber *, NSArray<NSNumber *> *> *_matches;
    // List indexes shown as table rows, in order.
    NSArray<NSNumber *> *_rows;
}

- (instancetype)initWithInputLock:(AudioLock *)inputLock
                       outputLock:(AudioLock *)outputLock
                         onChange:(void (^)(void))onChange
{
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 360)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                           | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                                     backing:NSBackingStoreBuffered
                                                       defer:YES];
    window.title = @"Device Priority";
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(340, 240);

    self = [super initWithWindow:window];
    if (self) {
        _inputLock = inputLock;
        _outputLock = outputLock;
        _onChange = [onChange copy];
        _matches = @{};
        _rows = @[];
        [self buildContent];
        [window center];
    }
    return self;
}

- (void)buildContent
{
    _directionControl = [NSSegmentedControl segmentedControlWithLabels:@[ @"Input", @"Output" ]
                                                          trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                target:self
                                                                action:@selector(directionChanged:)];
    _directionControl.selectedSegment = 0;

    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"device"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    _tableView = [[NSTableView alloc] init];
    [_tableView addTableColumn:column];
    _tableView.headerView = nil;
    _tableView.rowHeight = 28;
    _tableView.style = NSTableViewStyleInset;
    _tableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.verticalMotionCanBeginDrag = YES;
    _tableView.draggingDestinationFeedbackStyle = NSTableViewDraggingDestinationFeedbackStyleGap;
    [_tableView registerForDraggedTypes:@[ kPriorityRowType ]];
    [_tableView setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
    _tableView.accessibilityLabel = @"Device priority, best first";

    NSScrollView *scrollView = [[NSScrollView alloc] init];
    scrollView.documentView = _tableView;
    scrollView.hasVerticalScroller = YES;
    scrollView.borderType = NSBezelBorder;

    _showDisconnectedCheckbox = [NSButton checkboxWithTitle:@"Show disconnected devices"
                                                     target:self
                                                     action:@selector(showDisconnectedChanged:)];
    _showDisconnectedCheckbox.state = [[NSUserDefaults standardUserDefaults] boolForKey:kPrefShowDisconnectedPriorityDevices]
        ? NSControlStateValueOn : NSControlStateValueOff;

    NSTextField *hint = [NSTextField wrappingLabelWithString:@"Drag to reorder. Each lock uses the highest device that’s connected."];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];

    NSStackView *stack = [NSStackView stackViewWithViews:@[ _directionControl, scrollView, hint, _showDisconnectedCheckbox ]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.edgeInsets = NSEdgeInsetsMake(16, 20, 16, 20);
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    NSView *content = self.window.contentView;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [_directionControl.centerXAnchor constraintEqualToAnchor:stack.centerXAnchor],
        [scrollView.widthAnchor constraintEqualToAnchor:stack.widthAnchor constant:-40],
        [hint.widthAnchor constraintEqualToAnchor:scrollView.widthAnchor],
    ]];
    [scrollView setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationVertical];
}

#pragma mark - State

- (AudioLock *)currentLock
{
    return _directionControl.selectedSegment == 1 ? _outputLock : _inputLock;
}

- (NSArray<NSNumber *> *)currentMatches
{
    return _matches[@(self.currentLock.direction)] ?: @[];
}

- (BOOL)isConnectedAtListIndex:(NSUInteger)index
{
    NSArray<NSNumber *> *matches = self.currentMatches;
    return index < matches.count && matches[index].unsignedIntValue != kAudioDeviceUnknown;
}

- (void)reloadDevices
{
    NSData *deviceData = [AudioLock connectedDeviceIDs];
    if (deviceData == nil) {
        return;
    }
    const AudioDeviceID *devices = deviceData.bytes;
    int numberOfDevices = (int)(deviceData.length / sizeof(AudioDeviceID));

    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    for (AudioLock *lock in @[ _inputLock, _outputLock ]) {
        [lock invalidateDeviceCache];
        matches[@(lock.direction)] = [lock matchPriorityListInDevices:devices count:numberOfDevices];
    }
    _matches = matches;
    [self rebuildRows];
}

- (void)rebuildRows
{
    BOOL showDisconnected = _showDisconnectedCheckbox.state == NSControlStateValueOn;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger index = 0; index < self.currentLock.priorityList.count; index++) {
        if (showDisconnected || [self isConnectedAtListIndex:index]) {
            [rows addObject:@(index)];
        }
    }
    _rows = rows;
    [_tableView reloadData];
}

- (NSIndexSet *)visibleIndexes
{
    NSMutableIndexSet *indexes = [NSMutableIndexSet indexSet];
    for (NSNumber *index in _rows) {
        [indexes addIndex:index.unsignedIntegerValue];
    }
    return indexes;
}

- (NSUInteger)rowForUID:(NSString *)uid
{
    NSArray *list = self.currentLock.priorityList;
    for (NSUInteger row = 0; row < _rows.count; row++) {
        if ([list[_rows[row].unsignedIntegerValue][AudioLockPriorityUIDKey] isEqualToString:uid]) {
            return row;
        }
    }
    return NSNotFound;
}

- (void)listChanged
{
    [self reloadDevices];
    if (_onChange) {
        _onChange();
    }
}

#pragma mark - Actions

- (void)directionChanged:(id)sender
{
    [self rebuildRows];
}

- (void)showDisconnectedChanged:(id)sender
{
    [[NSUserDefaults standardUserDefaults] setBool:_showDisconnectedCheckbox.state == NSControlStateValueOn
                                            forKey:kPrefShowDisconnectedPriorityDevices];
    [self rebuildRows];
}

- (void)forgetClicked:(NSButton *)sender
{
    AudioLock *lock = self.currentLock;
    NSString *uid = sender.identifier;
    NSUInteger index = [[lock.priorityList valueForKey:AudioLockPriorityUIDKey] indexOfObject:uid];
    if (index == NSNotFound) {
        return;
    }
    NSString *name = lock.priorityList[index][AudioLockPriorityNameKey];

    void (^forget)(void) = ^{
        // Look it up again: the list may have changed while the alert was up.
        NSUInteger current = [[lock.priorityList valueForKey:AudioLockPriorityUIDKey] indexOfObject:uid];
        if (current != NSNotFound) {
            [lock forgetPriorityEntryAtIndex:current];
            [self listChanged];
        }
    };

    NSUserDefaults *prefs = [NSUserDefaults standardUserDefaults];
    if ([prefs boolForKey:kPrefSkipForgetDeviceConfirmation]) {
        forget();
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"Forget “%@”?", name];
    alert.informativeText = [NSString stringWithFormat:@"It will be removed from the %@ priority list. If it connects again, it’s added back at the bottom.", lock.directionName];
    [alert addButtonWithTitle:@"Forget"];
    [alert addButtonWithTitle:@"Cancel"];
    alert.showsSuppressionButton = YES;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSAlertFirstButtonReturn) {
            return;
        }
        if (alert.suppressionButton.state == NSControlStateValueOn) {
            [prefs setBool:YES forKey:kPrefSkipForgetDeviceConfirmation];
        }
        forget();
    }];
}

#pragma mark - Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return (NSInteger)_rows.count;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row
{
    AudioLock *lock = self.currentLock;
    NSUInteger index = _rows[(NSUInteger)row].unsignedIntegerValue;
    NSDictionary *entry = lock.priorityList[index];
    NSString *uid = entry[AudioLockPriorityUIDKey];
    BOOL connected = [self isConnectedAtListIndex:index];
    BOOL inUse = connected && lock.enabled && lock.forcedDeviceAvailable && [lock.forcedUID isEqualToString:uid];

    NSTextField *rank = [NSTextField labelWithString:[NSString stringWithFormat:@"%ld", (long)row + 1]];
    rank.textColor = [NSColor secondaryLabelColor];
    rank.font = [NSFont monospacedDigitSystemFontOfSize:[NSFont systemFontSize] weight:NSFontWeightRegular];
    [rank.widthAnchor constraintEqualToConstant:22].active = YES;

    NSTextField *name = [NSTextField labelWithString:entry[AudioLockPriorityNameKey]];
    name.lineBreakMode = NSLineBreakByTruncatingTail;
    name.textColor = connected ? [NSColor labelColor] : [NSColor secondaryLabelColor];
    [name setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObjects:rank, name, nil];
    NSView *spacer = [[NSView alloc] init];
    [spacer setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [views addObject:spacer];

    if (inUse) {
        NSImageView *check = [NSImageView imageViewWithImage:
            [NSImage imageWithSystemSymbolName:@"checkmark" accessibilityDescription:@"In use"]];
        check.toolTip = @"In use";
        [views addObject:check];
    }
    if (connected) {
        NSImageView *dot = [NSImageView imageViewWithImage:
            [NSImage imageWithSystemSymbolName:@"circle.fill" accessibilityDescription:@"Connected"]];
        dot.contentTintColor = [NSColor systemGreenColor];
        dot.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:7 weight:NSFontWeightRegular];
        dot.toolTip = @"Connected";
        [views addObject:dot];
    } else {
        NSButton *trash = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"trash" accessibilityDescription:@"Forget device"]
                                             target:self
                                             action:@selector(forgetClicked:)];
        trash.bordered = NO;
        trash.identifier = uid;
        trash.toolTip = @"Forget this device";
        [views addObject:trash];
    }

    NSStackView *cell = [NSStackView stackViewWithViews:views];
    cell.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    cell.spacing = 8;
    cell.edgeInsets = NSEdgeInsetsMake(0, 4, 0, 6);
    return cell;
}

- (id<NSPasteboardWriting>)tableView:(NSTableView *)tableView pasteboardWriterForRow:(NSInteger)row
{
    NSPasteboardItem *item = [[NSPasteboardItem alloc] init];
    NSDictionary *entry = self.currentLock.priorityList[_rows[(NSUInteger)row].unsignedIntegerValue];
    [item setString:entry[AudioLockPriorityUIDKey] forType:kPriorityRowType];
    return item;
}

- (NSDragOperation)tableView:(NSTableView *)tableView
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)dropOperation
{
    if (info.draggingSource != tableView) {
        return NSDragOperationNone;
    }
    if (dropOperation == NSTableViewDropOn) {
        [tableView setDropRow:row dropOperation:NSTableViewDropAbove];
    }
    return NSDragOperationMove;
}

- (BOOL)tableView:(NSTableView *)tableView
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)dropRow
    dropOperation:(NSTableViewDropOperation)dropOperation
{
    // Find the dragged entry by UID: the rows may have changed during the drag.
    NSString *uid = [info.draggingPasteboard.pasteboardItems.firstObject stringForType:kPriorityRowType];
    NSUInteger fromRow = uid != nil ? [self rowForUID:uid] : NSNotFound;
    if (fromRow == NSNotFound || dropRow < 0 || (NSUInteger)dropRow > _rows.count) {
        return NO;
    }
    [self.currentLock movePriorityRow:fromRow toRow:(NSUInteger)dropRow visibleIndexes:self.visibleIndexes];
    [self listChanged];
    return YES;
}

@end
