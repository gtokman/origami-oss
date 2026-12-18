#import <XCTest/XCTest.h>
#import <QuartzCore/QuartzCore.h>

#import <EditorUI/DEDesignChatCollectionLayout.h>
#import <EditorUI/DEDesignChatTranscriptView.h>

#import "../EditorUI/Controllers/DEDesignChatViewController.h"

@interface DEChatLayoutTestItem : NSCollectionViewItem
@end

@interface DEChatRecordingLayout : DEDesignChatCollectionLayout
@property (nonatomic) NSRect initialReplyFrame;
@property (nonatomic) NSTimeInterval updateDuration;
@property (nonatomic) BOOL allowsImplicitAnimation;
@end

@implementation DEChatRecordingLayout
- (void)prepareForCollectionViewUpdates:(NSArray<NSCollectionViewUpdateItem *> *)updates
{
  [super prepareForCollectionViewUpdates:updates];
  self.updateDuration = NSAnimationContext.currentContext.duration;
  self.allowsImplicitAnimation = NSAnimationContext.currentContext.allowsImplicitAnimation;
}

- (NSCollectionViewLayoutAttributes *)initialLayoutAttributesForAppearingItemAtIndexPath:(NSIndexPath *)path
{
  NSCollectionViewLayoutAttributes *const initial = [super initialLayoutAttributesForAppearingItemAtIndexPath:path];
  if (path.item == 1) {
    self.initialReplyFrame = initial.frame;
  }
  return initial;
}
@end

@implementation DEChatLayoutTestItem
- (void)loadView
{
  self.view = [NSView new];
}
@end

@interface DEDesignChatCollectionLayoutTests : XCTestCase <DEDesignChatCollectionLayoutProvider>
@property (nonatomic) CGFloat updatedHeight;
@property (nonatomic) NSUInteger measureCount;
@end

@implementation DEDesignChatCollectionLayoutTests

- (BOOL)isUserMessageAtIndex:(NSUInteger)index
{
  return index == 2;
}

- (CGFloat)heightForMessageAtIndex:(NSUInteger)index width:(CGFloat)width
{
  self.measureCount++;
  return index == 3 && self.updatedHeight ? self.updatedHeight : 20 + 10 * index;
}

- (void)testFramesAndLastUserAnchor
{
  NSScrollView *const scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 320, 200)];
  NSCollectionView *const collection = [[NSCollectionView alloc] initWithFrame:scroll.bounds];
  DEDesignChatCollectionLayout *const layout = [DEDesignChatCollectionLayout new];
  layout.provider = self;
  collection.collectionViewLayout = layout;
  scroll.documentView = collection;
  [collection registerClass:DEChatLayoutTestItem.class forItemWithIdentifier:@"message"];
  NSCollectionViewDiffableDataSource *const dataSource = [[NSCollectionViewDiffableDataSource alloc]
    initWithCollectionView:collection
              itemProvider:^NSCollectionViewItem *(NSCollectionView *view, NSIndexPath *path, NSNumber *identifier) {
                return [view makeItemWithIdentifier:@"message" forIndexPath:path];
              }];
  NSDiffableDataSourceSnapshot *const snapshot = [NSDiffableDataSourceSnapshot new];
  [snapshot appendSectionsWithIdentifiers:@[ @0 ]];
  [snapshot appendItemsWithIdentifiers:@[ @0, @1, @2, @3 ]];
  [dataSource applySnapshot:snapshot animatingDifferences:NO];
  [layout prepareLayout];
  NSIndexPath *const user = [NSIndexPath indexPathForItem:2 inSection:0];
  NSIndexPath *const answer = [NSIndexPath indexPathForItem:3 inSection:0];
  XCTAssertTrue(NSEqualRects([layout layoutAttributesForItemAtIndexPath:user].frame, NSMakeRect(0, 66, 320, 40)));
  XCTAssertTrue(NSEqualRects([layout layoutAttributesForItemAtIndexPath:answer].frame, NSMakeRect(0, 118, 320, 50)));
  XCTAssertEqual(layout.collectionViewContentSize.height, 266);
  XCTAssertEqual([layout layoutAttributesForElementsInRect:NSMakeRect(0, 90, 320, 20)].count, 1U);

  self.updatedHeight = 170;
  self.measureCount = 0;
  [layout invalidateMessageAtIndexPath:answer];
  [layout prepareLayout];
  XCTAssertEqual(self.measureCount, 1U);
  XCTAssertEqual(layout.collectionViewContentSize.height, 306);
  XCTAssertEqual(NSHeight([layout layoutAttributesForItemAtIndexPath:answer].frame), 170);
}

- (void)testInsertedMessageStartsBelowViewportWithoutFading
{
  const NSRect frame = NSMakeRect(0, 125, 320, 50);
  NSCollectionViewLayoutAttributes *const finalAttributes = [NSCollectionViewLayoutAttributes
    layoutAttributesForItemWithIndexPath:[NSIndexPath indexPathForItem:3 inSection:0]];
  finalAttributes.frame = frame;
  NSCollectionViewLayoutAttributes *const slide =
    [DEDesignChatCollectionLayout initialAttributesForAttributes:finalAttributes viewportBottom:300 slidesIn:YES];
  NSCollectionViewLayoutAttributes *const inPlace =
    [DEDesignChatCollectionLayout initialAttributesForAttributes:finalAttributes viewportBottom:300 slidesIn:NO];
  XCTAssertTrue(NSEqualRects(slide.frame, NSMakeRect(0, 400, 320, 50)));
  XCTAssertEqual(slide.alpha, finalAttributes.alpha);
  XCTAssertTrue(NSEqualRects(inPlace.frame, frame));
  XCTAssertTrue(NSEqualRects(finalAttributes.frame, frame));
}

- (void)testInitialPanelKeepsComposerCompactAndDisplaysGreeting
{
  DEDesignChatViewController *const controller = [[DEDesignChatViewController alloc] initWithModelController:nil];
  NSView *const panel = controller.view;
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:panel.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:panel];
  [window.contentView layoutSubtreeIfNeeded];

  DEDesignChatTranscriptView *transcript = nil;
  NSVisualEffectView *composer = nil;
  for (NSView *view in panel.subviews) {
    if ([view isKindOfClass:DEDesignChatTranscriptView.class]) {
      transcript = (DEDesignChatTranscriptView *)view;
    } else if ([view isKindOfClass:NSVisualEffectView.class]) {
      composer = (NSVisualEffectView *)view;
    }
  }
  XCTAssertNotNil(transcript);
  XCTAssertNotNil(composer);
  XCTAssertGreaterThanOrEqual(NSHeight(composer.frame), 42);
  XCTAssertLessThan(NSHeight(composer.frame), 60);
  XCTAssertGreaterThan(NSHeight(transcript.frame), NSHeight(panel.frame) * 0.75);

  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  XCTAssertEqual([collection numberOfItemsInSection:0], 1);
  XCTAssertEqual(collection.visibleItems.count, 1U);
  NSCollectionViewItem *const greeting = collection.visibleItems.firstObject;
  XCTAssertFalse(greeting.view.hidden);
  XCTAssertTrue(NSIntersectsRect(greeting.view.frame, collection.visibleRect));
}

- (void)testReplyAndEarlierBubblesRemainVisibleAfterStatusResizesTranscript
{
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 320, 330)
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 300)];
  [window.contentView addSubview:transcript];
  [transcript layoutSubtreeIfNeeded];
  [transcript appendMessage:@"Make a card that fades on tap." user:YES launchRectInWindow:NSZeroRect];
  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  const CGFloat promptOffset = NSMinY(scroll.contentView.bounds);

  transcript.frame = NSMakeRect(0, 0, 320, 320);
  [transcript appendMessage:@"The card now fades out on tap." user:NO launchRectInWindow:NSZeroRect];

  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  XCTestExpectation *const replyVisible = [self expectationWithDescription:@"Reply insertion completed"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [window.contentView layoutSubtreeIfNeeded];
    XCTAssertEqual(NSMinY(scroll.contentView.bounds), promptOffset);
    XCTAssertEqual(collection.visibleItems.count, 2U);
    for (NSUInteger i = 0; i < 2; i++) {
      NSCollectionViewItem *const item = [collection itemAtIndexPath:[NSIndexPath indexPathForItem:i inSection:0]];
      XCTAssertNotNil(item);
      XCTAssertFalse(item.view.hidden);
      XCTAssertTrue(NSIntersectsRect(item.view.frame, collection.visibleRect));
    }
    [replyVisible fulfill];
  });
  [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testReplyBatchKeepsNativeFrameInPlaceForLayerSlide
{
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    XCTSkip(@"Reduce Motion is enabled");
  }
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 380)];
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:transcript.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:transcript];
  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  DEChatRecordingLayout *const layout = [DEChatRecordingLayout new];
  layout.provider = (id<DEDesignChatCollectionLayoutProvider>)transcript;
  collection.collectionViewLayout = layout;
  [transcript appendMessage:@"Make a card." user:YES launchRectInWindow:NSZeroRect];
  [transcript appendMessage:@"The card is ready." user:NO launchRectInWindow:NSZeroRect];
  XCTAssertTrue(layout.allowsImplicitAnimation);
  XCTAssertEqualWithAccuracy(layout.updateDuration, 0.6, 0.001);
  NSIndexPath *const path = [NSIndexPath indexPathForItem:1 inSection:0];
  XCTAssertTrue(NSEqualRects(layout.initialReplyFrame, [layout layoutAttributesForItemAtIndexPath:path].frame));
}

- (void)testThinkingRowIsReplacedByAnAnimatedReply
{
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 380)];
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:transcript.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:transcript];
  NSCollectionView *const collection =
    (NSCollectionView *)[(NSScrollView *)transcript.subviews.firstObject documentView];
  DEChatRecordingLayout *const layout = [DEChatRecordingLayout new];
  layout.provider = (id<DEDesignChatCollectionLayoutProvider>)transcript;
  collection.collectionViewLayout = layout;
  [transcript appendMessage:@"Make a card." user:YES launchRectInWindow:NSZeroRect];

  [transcript showThinking];
  [transcript showThinking];
  NSIndexPath *const responsePath = [NSIndexPath indexPathForItem:1 inSection:0];
  XCTAssertEqual([collection numberOfItemsInSection:0], 2);
  NSCollectionViewItem *const thinking = [collection itemAtIndexPath:responsePath];
  XCTAssertNotNil(thinking);
  XCTAssertEqualObjects(thinking.identifier, @"DEDesignChatThinking");
  const NSRect placeholderFrame = [layout layoutAttributesForItemAtIndexPath:responsePath].frame;
  const NSRect promptFrame =
    [layout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]].frame;
  XCTAssertGreaterThan(NSMinY(placeholderFrame), NSMaxY(promptFrame));
  XCTAssertTrue(NSIntersectsRect(placeholderFrame, collection.visibleRect));

  [transcript
         appendMessage:@"The card is ready.\nTap it to fade.\nTap again to restore it.\nYou can edit it in the graph."
                  user:NO
    launchRectInWindow:NSZeroRect];
  const NSRect replyFrame = [layout layoutAttributesForItemAtIndexPath:responsePath].frame;
  if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    XCTAssertTrue(layout.allowsImplicitAnimation);
    XCTAssertTrue(NSEqualRects(layout.initialReplyFrame, replyFrame));
    NSView *const reply = [collection itemAtIndexPath:responsePath].view;
    CABasicAnimation *const motion = (CABasicAnimation *)[reply.layer animationForKey:@"replySlide"];
    XCTAssertNotNil(motion, @"No reply motion installed; native cell animations: %@", reply.layer.animationKeys);
    XCTAssertEqualObjects(motion.keyPath, @"transform.translation.y");
    XCTAssertEqualWithAccuracy(
      NSMinY(replyFrame) + [motion.fromValue doubleValue], NSMaxY(collection.visibleRect) + 100, 1);
    XCTAssertEqualObjects(motion.toValue, @0);
    XCTAssertEqualWithAccuracy(motion.duration, 0.6, 0.001);
  }
  XCTAssertEqual(NSMinY(replyFrame), NSMinY(placeholderFrame));
  XCTAssertGreaterThan(NSHeight(replyFrame), NSHeight(placeholderFrame));
  XCTestExpectation *const replaced = [self expectationWithDescription:@"The reply replaces the pending row"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    XCTAssertEqual([collection numberOfItemsInSection:0], 2);
    XCTAssertEqualObjects([collection itemAtIndexPath:responsePath].identifier, @"DEDesignChatBubble");
    XCTAssertNil([[collection itemAtIndexPath:responsePath].view.layer animationForKey:@"replySlide"]);
    [replaced fulfill];
  });
  [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testThinkingRowCanBeDismissedWithoutAReply
{
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 380)];
  [transcript appendMessage:@"Make a card." user:YES launchRectInWindow:NSZeroRect];
  NSCollectionView *const collection =
    (NSCollectionView *)[(NSScrollView *)transcript.subviews.firstObject documentView];
  [transcript showThinking];
  XCTAssertEqual([collection numberOfItemsInSection:0], 2);
  [transcript dismissThinking];
  XCTAssertEqual([collection numberOfItemsInSection:0], 1);
}

- (void)testSendFlightStartsAtComposerAndHandsOffAtAnchor
{
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    XCTSkip(@"Reduce Motion is enabled");
  }
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 380)];
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:transcript.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:transcript];
  [transcript appendMessage:@"What would you like to make?" user:NO launchRectInWindow:NSZeroRect];
  const NSRect launch = [transcript convertRect:NSMakeRect(15, 390, 10, 18) toView:nil];
  [transcript appendMessage:@"Make a card." user:YES launchRectInWindow:launch];
  [transcript showThinking];

  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  NSIndexPath *const thinkingPath = [NSIndexPath indexPathForItem:2 inSection:0];
  XCTAssertEqual([collection numberOfItemsInSection:0], 2);
  XCTAssertNil([collection itemAtIndexPath:thinkingPath]);
  NSView *const flight = transcript.subviews.lastObject;
  CAKeyframeAnimation *const animation = (CAKeyframeAnimation *)[flight.layer animationForKey:@"sendFlight"];
  XCTAssertNotNil(animation);
  XCTAssertEqualWithAccuracy(animation.duration, 0.6, 0.001);
  const CGFloat start = [animation.values.firstObject CATransform3DValue].m42;
  const CGFloat middle = [animation.values[15] CATransform3DValue].m42;
  XCTAssertGreaterThan(start, middle);
  XCTAssertGreaterThan(middle, 0);
  XCTAssertEqual([animation.values.lastObject CATransform3DValue].m42, 0);
  const NSRect landing = flight.frame;

  XCTestExpectation *const landed = [self expectationWithDescription:@"Send flight landed without a reply"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    NSCollectionViewItem *const item = [collection itemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
    XCTAssertNotNil(item);
    XCTAssertFalse(item.view.hidden);
    XCTAssertNil(flight.superview);
    XCTAssertEqualObjects([collection itemAtIndexPath:thinkingPath].identifier, @"DEDesignChatThinking");
    XCTAssertEqualWithAccuracy(
      NSMinY([transcript convertRect:item.view.frame fromView:collection]), NSMinY(landing), 1);
    [landed fulfill];
  });
  [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testScrollToBottomButtonTracksClipViewScrolling
{
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 380)];
  [transcript appendMessage:@"What would you like to make?" user:NO launchRectInWindow:NSZeroRect];
  NSString *const prompt = [@"" stringByPaddingToLength:5129
                                             withString:@"Make a card that fades on tap. "
                                        startingAtIndex:0];
  [transcript appendMessage:prompt user:YES launchRectInWindow:NSZeroRect];
  [transcript appendMessage:@"The card now fades out on tap." user:NO launchRectInWindow:NSZeroRect];
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:transcript.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:transcript];
  [window.contentView layoutSubtreeIfNeeded];

  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSButton *const jump = (NSButton *)transcript.subviews.lastObject;
  NSClipView *const clip = scroll.contentView;
  const CGFloat bottom = NSHeight(scroll.documentView.frame) - NSHeight(clip.bounds);
  XCTAssertGreaterThan(bottom, 140);
  XCTAssertTrue(clip.postsBoundsChangedNotifications);
  [clip scrollToPoint:NSMakePoint(0, 0)];
  XCTAssertEqualWithAccuracy(NSMinY(clip.bounds), 0, 1);
  XCTAssertFalse(jump.hidden);
  XCTAssertNotNil((__bridge id)jump.layer.backgroundColor);
  XCTAssertEqualWithAccuracy(CGColorGetAlpha(jump.layer.backgroundColor), 1, 0.01);
  XCTAssertGreaterThan(jump.layer.shadowOpacity, 0);
  const NSPoint center = NSMakePoint(NSMidX(jump.frame), NSMidY(jump.frame));
  XCTAssertTrue(NSPointInRect(center, transcript.visibleRect));
  const NSPoint hitPoint = [transcript convertPoint:center toView:transcript.superview];
  XCTAssertEqual([transcript hitTest:hitPoint], jump);
  [clip scrollToPoint:NSMakePoint(0, bottom - 60)];
  XCTAssertFalse(jump.hidden);

  [jump performClick:nil];
  XCTestExpectation *const reachedBottom = [self expectationWithDescription:@"Jump reaches bottom and hides"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    XCTAssertEqualWithAccuracy(NSMinY(clip.bounds), bottom, 1);
    XCTAssertTrue(jump.hidden);
    [clip scrollToPoint:NSMakePoint(0, bottom - 60)];
    XCTAssertTrue(jump.hidden);
    [clip scrollToPoint:NSZeroPoint];
    XCTAssertFalse(jump.hidden);
    [clip scrollToPoint:NSMakePoint(0, bottom)];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
      XCTAssertTrue(jump.hidden);
      [reachedBottom fulfill];
    });
  });
  [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testThinkingBelowLongPromptScrollsIntoViewAfterSend
{
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    XCTSkip(@"Reduce Motion is enabled");
  }
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:transcript.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:transcript];
  [transcript appendMessage:@"What would you like to make?" user:NO launchRectInWindow:NSZeroRect];
  const NSRect launch = [transcript convertRect:NSMakeRect(15, 248, 10, 18) toView:nil];
  NSString *const prompt = [@"" stringByPaddingToLength:2500
                                             withString:@"Make a card that fades on tap. "
                                        startingAtIndex:0];
  [transcript appendMessage:prompt user:YES launchRectInWindow:launch];
  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  const NSRect before = collection.visibleRect;
  [transcript showThinking];
  NSIndexPath *const path = [NSIndexPath indexPathForItem:2 inSection:0];
  NSIndexPath *const promptPath = [NSIndexPath indexPathForItem:1 inSection:0];
  XCTAssertEqual([collection numberOfItemsInSection:0], 2);
  NSPredicate *const indicatorFading = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
    NSCollectionViewItem *const item = [collection itemAtIndexPath:path];
    CABasicAnimation *const fade = (CABasicAnimation *)[item.view.layer animationForKey:@"thinkingFade"];
    if (!fade) {
      return NO;
    }
    XCTAssertEqualObjects(item.identifier, @"DEDesignChatThinking");
    XCTAssertEqualObjects(fade.fromValue, @0);
    XCTAssertEqualObjects(fade.toValue, @1);
    XCTAssertEqualWithAccuracy(fade.duration, 0.18, 0.001);
    const NSRect visible = collection.visibleRect;
    const NSRect promptFrame = [collection.collectionViewLayout layoutAttributesForItemAtIndexPath:promptPath].frame;
    XCTAssertGreaterThanOrEqual(NSMinY(item.view.frame), NSMaxY(before));
    XCTAssertGreaterThan(NSMaxY(promptFrame), NSMinY(visible));
    XCTAssertEqualWithAccuracy(NSMaxY(item.view.frame), NSMaxY(visible), 1);
    return YES;
  }];
  [self expectationForPredicate:indicatorFading evaluatedWithObject:nil handler:nil];
  [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testReplyBeforeFlightLandsSkipsThinking
{
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    XCTSkip(@"Reduce Motion is enabled");
  }
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
  NSWindow *const window = [[NSWindow alloc] initWithContentRect:transcript.frame
                                                       styleMask:NSWindowStyleMaskBorderless
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
  [window.contentView addSubview:transcript];
  [transcript appendMessage:@"What would you like to make?" user:NO launchRectInWindow:NSZeroRect];
  const NSRect launch = [transcript convertRect:NSMakeRect(15, 248, 10, 18) toView:nil];
  NSString *const prompt = [@"" stringByPaddingToLength:2500 withString:@"Make a card. " startingAtIndex:0];
  [transcript appendMessage:prompt user:YES launchRectInWindow:launch];
  [transcript showThinking];
  NSView *const flight = transcript.subviews.lastObject;
  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  [transcript appendMessage:@"The card is ready." user:NO launchRectInWindow:NSZeroRect];
  XCTAssertNotNil(flight.superview);
  XCTAssertEqual([collection numberOfItemsInSection:0], 3);

  XCTestExpectation *const landed = [self expectationWithDescription:@"The reply replaces pending thinking"];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 800 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
    XCTAssertNil(flight.superview);
    XCTAssertEqual([collection numberOfItemsInSection:0], 3);
    NSCollectionViewItem *const reply = [collection itemAtIndexPath:[NSIndexPath indexPathForItem:2 inSection:0]];
    XCTAssertEqualObjects(reply.identifier, @"DEDesignChatBubble");
    XCTAssertEqualWithAccuracy(NSMaxY(reply.view.frame), NSMaxY(collection.visibleRect), 1);
    [landed fulfill];
  });
  [self waitForExpectationsWithTimeout:3 handler:nil];
}

- (void)testReplyBelowLongPromptScrollsIntoView
{
  DEDesignChatTranscriptView *const transcript =
    [[DEDesignChatTranscriptView alloc] initWithFrame:NSMakeRect(0, 0, 320, 240)];
  NSString *const prompt = [@"" stringByPaddingToLength:2500
                                             withString:@"Make a card that fades on tap. "
                                        startingAtIndex:0];
  [transcript appendMessage:prompt user:YES launchRectInWindow:NSZeroRect];
  NSScrollView *const scroll = (NSScrollView *)transcript.subviews.firstObject;
  NSCollectionView *const collection = (NSCollectionView *)scroll.documentView;
  const NSRect before = collection.visibleRect;

  [transcript appendMessage:@"The card now fades out on tap." user:NO launchRectInWindow:NSZeroRect];
  NSCollectionViewLayoutAttributes *const reply =
    [collection.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:1 inSection:0]];
  XCTAssertNotNil(reply);
  const CGFloat replyTop = NSMinY(reply.frame);
  XCTAssertGreaterThanOrEqual(replyTop, NSMaxY(before));
  XCTAssertLessThanOrEqual(NSMinY(collection.visibleRect), replyTop);
  XCTAssertGreaterThan(NSMaxY(collection.visibleRect), replyTop);
  const NSRect promptFrame =
    [collection.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:0]]
      .frame;
  XCTAssertGreaterThan(NSMaxY(promptFrame), NSMinY(collection.visibleRect));
  XCTAssertEqualWithAccuracy(NSMaxY(reply.frame), NSMaxY(collection.visibleRect), 1);
}

@end
