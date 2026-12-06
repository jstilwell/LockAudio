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
    void (^_onChange)(AudioLock *);
    NSSegmentedControl *_directionControl;
    NSTableView *_tableView;
    NSButton *_showDisconnectedCheckbox;
    NSSegmentedControl *_moveControl;
    NSButton *_muteCheckbox;
    // Connected AudioDeviceID per list entry (kAudioDeviceUnknown if away),
    // from the last reloadDevices, keyed by direction.
    NSDictionary<NSNumber *, NSArray<NSNumber *> *> *_matches;
    // List indexes shown as table rows, in order.
    NSArray<NSNumber *> *_rows;
}

- (instancetype)initWithInputLock:(AudioLock *)inputLock
                       outputLock:(AudioLock *)outputLock
                         onChange:(void (^)(AudioLock *lock))onChange
{
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 420, 360)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                           | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                                     backing:NSBackingStoreBuffered
                                                       defer:YES];
    window.title = @"Device Priority";
    window.releasedWhenClosed = NO;
    window.contentMinSize = NSMakeSize(340, 240);
    // Reopening from the menu brings it to the current Space, not back to the
    // Space it was opened on.
    window.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace;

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
    // A blue insertion line shows exactly where the row will land.
    _tableView.draggingDestinationFeedbackStyle = NSTableViewDraggingDestinationFeedbackStyleRegular;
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

    _moveControl = [NSSegmentedControl segmentedControlWithImages:@[
                        [NSImage imageWithSystemSymbolName:@"chevron.up" accessibilityDescription:@"Move Up"],
                        [NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:@"Move Down"] ]
                                                     trackingMode:NSSegmentSwitchTrackingMomentary
                                                           target:self
                                                           action:@selector(moveClicked:)];
    _moveControl.segmentStyle = NSSegmentStyleSmallSquare;
    [_moveControl setToolTip:@"Move the selected device up" forSegment:0];
    [_moveControl setToolTip:@"Move the selected device down" forSegment:1];

    _muteCheckbox = [NSButton checkboxWithTitle:@"" target:self action:@selector(muteChanged:)];

    NSStackView *controls = [NSStackView stackViewWithViews:@[ _moveControl, _showDisconnectedCheckbox ]];
    controls.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    controls.distribution = NSStackViewDistributionEqualCentering;

    NSTextField *hint = [NSTextField wrappingLabelWithString:@"Drag a device, or select it and use the arrows. When Device Priority is on, each lock uses the highest device that’s connected."];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];

    NSStackView *stack = [NSStackView stackViewWithViews:@[ _directionControl, scrollView, controls, _muteCheckbox, hint ]];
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
        [controls.widthAnchor constraintEqualToAnchor:scrollView.widthAnchor],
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
    NSString *selected = self.selectedUID;
    _rows = rows;
    [_tableView reloadData];
    [self selectUID:selected];

    AudioLock *lock = self.currentLock;
    _muteCheckbox.title = [NSString stringWithFormat:@"Mute %@ if primary device disconnects", lock.directionName];
    _muteCheckbox.state = lock.muteWhenPrimaryAway ? NSControlStateValueOn : NSControlStateValueOff;
}

- (nullable NSString *)selectedUID
{
    NSInteger row = _tableView.selectedRow;
    if (row < 0 || (NSUInteger)row >= _rows.count) {
        return nil;
    }
    return self.currentLock.priorityList[_rows[(NSUInteger)row].unsignedIntegerValue][AudioLockPriorityUIDKey];
}

- (void)selectUID:(nullable NSString *)uid
{
    NSUInteger row = uid != nil ? [self rowForUID:uid] : NSNotFound;
    if (row == NSNotFound) {
        [_tableView deselectAll:nil];
    } else {
        [_tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [_tableView scrollRowToVisible:(NSInteger)row];
    }
    [self updateMoveControl];
}

- (void)updateMoveControl
{
    NSInteger row = _tableView.selectedRow;
    [_moveControl setEnabled:row > 0 forSegment:0];
    [_moveControl setEnabled:row >= 0 && (NSUInteger)row + 1 < _rows.count forSegment:1];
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

// `selectUID` is captured by the caller before the edit: once the list has
// changed, the table's selected row maps to a different entry.
- (void)listChangedForLock:(AudioLock *)lock selecting:(nullable NSString *)selectUID
{
    // The old matches no longer line up with the edited list. Rebuild from the
    // list itself first, so a reload that can't reach CoreAudio leaves no
    // out-of-range rows behind.
    _matches = @{};
    [self rebuildRows];
    [self reloadDevices];
    if (_onChange) {
        _onChange(lock);
    }
    [self selectUID:selectUID];
}

// Moves the entry with `uid` by one visible row (keyboard/VoiceOver path).
- (BOOL)moveEntryWithUID:(NSString *)uid by:(NSInteger)delta
{
    NSUInteger row = [self rowForUID:uid];
    if (row == NSNotFound || (delta < 0 && row == 0) || (delta > 0 && row + 1 >= _rows.count)) {
        return NO;
    }
    AudioLock *lock = self.currentLock;
    [lock movePriorityRow:row toRow:(delta < 0 ? row - 1 : row + 2) visibleIndexes:self.visibleIndexes];
    [self listChangedForLock:lock selecting:uid];
    return YES;
}

#pragma mark - Actions

- (void)moveClicked:(NSSegmentedControl *)sender
{
    NSString *uid = self.selectedUID;
    if (uid != nil) {
        [self moveEntryWithUID:uid by:(sender.selectedSegment == 0 ? -1 : 1)];
    }
}

- (void)muteChanged:(id)sender
{
    AudioLock *lock = self.currentLock;
    lock.muteWhenPrimaryAway = _muteCheckbox.state == NSControlStateValueOn;
    [lock savePriorityToDefaults];
    if (_onChange) {
        _onChange(lock);
    }
}

- (void)directionChanged:(id)sender
{
    [_tableView deselectAll:nil];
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
            NSString *selected = self.selectedUID;
            [lock forgetPriorityEntryAtIndex:current];
            [self listChangedForLock:lock selecting:selected];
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

    // Dragging is mouse-only, so VoiceOver and keyboard users reorder and
    // forget through the row's actions.
    cell.accessibilityElement = YES;
    cell.accessibilityRole = NSAccessibilityGroupRole;
    cell.accessibilityLabel = [NSString stringWithFormat:@"%ld, %@, %@%@", (long)row + 1, entry[AudioLockPriorityNameKey],
                               connected ? @"connected" : @"not connected", inUse ? @", in use" : @""];
    __weak typeof(self) weakSelf = self;
    NSMutableArray *actions = [NSMutableArray array];
    if (row > 0) {
        [actions addObject:[[NSAccessibilityCustomAction alloc] initWithName:@"Move Up" handler:^BOOL{
            return [weakSelf moveEntryWithUID:uid by:-1];
        }]];
    }
    if ((NSUInteger)row + 1 < _rows.count) {
        [actions addObject:[[NSAccessibilityCustomAction alloc] initWithName:@"Move Down" handler:^BOOL{
            return [weakSelf moveEntryWithUID:uid by:1];
        }]];
    }
    if (!connected) {
        NSButton *trash = (NSButton *)views.lastObject;
        [actions addObject:[[NSAccessibilityCustomAction alloc] initWithName:@"Forget" handler:^BOOL{
            [weakSelf forgetClicked:trash];
            return YES;
        }]];
    }
    cell.accessibilityCustomActions = actions;
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
    [self updateMoveControl];
}

// Drags show a labelled card for the device instead of a faint row snapshot.
- (void)tableView:(NSTableView *)tableView
  draggingSession:(NSDraggingSession *)session
 willBeginAtPoint:(NSPoint)screenPoint
    forRowIndexes:(NSIndexSet *)rowIndexes
{
    session.animatesToStartingPositionsOnCancelOrFail = YES;
    CGFloat width = MAX(160, tableView.bounds.size.width - 24);
    [session enumerateDraggingItemsWithOptions:0
                                       forView:tableView
                                       classes:@[ [NSPasteboardItem class] ]
                                 searchOptions:@{}
                                    usingBlock:^(NSDraggingItem *item, NSInteger index, BOOL *stop) {
        NSString *uid = [(NSPasteboardItem *)item.item stringForType:kPriorityRowType];
        NSUInteger listIndex = [[self.currentLock.priorityList valueForKey:AudioLockPriorityUIDKey] indexOfObject:uid];
        if (listIndex == NSNotFound) {
            return;
        }
        NSImage *image = [self dragImageForName:self.currentLock.priorityList[listIndex][AudioLockPriorityNameKey] width:width];
        NSRect frame = item.draggingFrame;
        [item setDraggingFrame:NSMakeRect(NSMinX(frame) + 12, NSMinY(frame), image.size.width, image.size.height) contents:image];
    }];
}

- (NSImage *)dragImageForName:(NSString *)name width:(CGFloat)width
{
    return [NSImage imageWithSize:NSMakeSize(width, 30) flipped:NO drawingHandler:^BOOL(NSRect rect) {
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 1, 1) xRadius:7 yRadius:7];
        [[NSColor controlBackgroundColor] setFill];
        [card fill];
        [[NSColor controlAccentColor] setStroke];
        card.lineWidth = 1.5;
        [card stroke];

        NSImage *grip = [NSImage imageWithSystemSymbolName:@"line.3.horizontal" accessibilityDescription:nil];
        NSImageSymbolConfiguration *tint = [NSImageSymbolConfiguration configurationWithHierarchicalColor:[NSColor secondaryLabelColor]];
        [[grip imageWithSymbolConfiguration:tint] drawInRect:NSMakeRect(10, (NSHeight(rect) - 10) / 2, 14, 10)];

        NSDictionary *attributes = @{ NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
                                      NSForegroundColorAttributeName: [NSColor labelColor] };
        NSSize textSize = [name sizeWithAttributes:attributes];
        NSRect textRect = NSMakeRect(32, (NSHeight(rect) - textSize.height) / 2, NSWidth(rect) - 42, textSize.height);
        NSMutableParagraphStyle *truncate = [[NSMutableParagraphStyle alloc] init];
        truncate.lineBreakMode = NSLineBreakByTruncatingTail;
        NSMutableDictionary *drawAttributes = [attributes mutableCopy];
        drawAttributes[NSParagraphStyleAttributeName] = truncate;
        [name drawInRect:textRect withAttributes:drawAttributes];
        return YES;
    }];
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
    AudioLock *lock = self.currentLock;
    [lock movePriorityRow:fromRow toRow:(NSUInteger)dropRow visibleIndexes:self.visibleIndexes];
    [self listChangedForLock:lock selecting:uid];
    return YES;
}

@end
