#import "DEDesignChatTranscriptView.h"

#include <cmath>

#import <QuartzCore/QuartzCore.h>

#import "DEDesignChatCollectionLayout.h"

static NSString *const DEChatBubbleIdentifier = @"DEDesignChatBubble";
static NSString *const DEChatThinkingIdentifier = @"DEDesignChatThinking";
static NSString *const DEChatThinkingPulse = @"typingDotPulse";
static const CGFloat DEChatThinkingHeight = 50;
static const CGFloat DEChatBubbleRadius = 22;
static const CGFloat DEChatTextInset = 13;
static const CGFloat DEChatTextVerticalInset = 10;
static const NSTimeInterval DEChatInsertionDuration = 0.6;

@interface DEChatBubble : NSView
- (void)configureWithText:(NSString *)text user:(BOOL)user;
+ (NSRect)bubbleFrameForText:(NSString *)text user:(BOOL)user width:(CGFloat)width;
@end

@implementation DEChatBubble {
  NSBox *_bubble;
  NSTextField *_label;
  BOOL _user;
}

- (BOOL)isFlipped
{
  return YES;
}

+ (NSRect)bubbleFrameForText:(NSString *)text user:(BOOL)user width:(CGFloat)width
{
  const CGFloat leading = 16;
  const CGFloat trailing = user ? 24 : 16;
  const CGFloat top = user ? 8 : 4;
  const CGFloat maxTextWidth = MAX(1, width - leading - trailing - 2 * DEChatTextInset);
  const NSRect measurement =
    [text boundingRectWithSize:NSMakeSize(maxTextWidth, CGFLOAT_MAX)
                       options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                    attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13]}];
  const CGFloat bubbleWidth = MIN(maxTextWidth, std::ceil(NSWidth(measurement)) + 4) + 2 * DEChatTextInset;
  return NSMakeRect(user ? width - trailing - bubbleWidth : leading,
                    top,
                    bubbleWidth,
                    std::ceil(MAX(16, NSHeight(measurement))) + 2 * DEChatTextVerticalInset);
}

- (void)configureWithText:(NSString *)text user:(BOOL)user
{
  if (!_bubble) {
    _bubble = [NSBox new];
    _bubble.boxType = NSBoxCustom;
    _bubble.borderWidth = 0;
    _bubble.cornerRadius = DEChatBubbleRadius;
    _bubble.contentViewMargins = NSZeroSize;
    [self addSubview:_bubble];
    _label = [NSTextField wrappingLabelWithString:@""];
    _label.font = [NSFont systemFontOfSize:13];
    _label.selectable = YES;
    [_bubble.contentView addSubview:_label];
  }
  _user = user;
  [self.layer removeAnimationForKey:@"replySlide"];
  _label.stringValue = text;
  _label.textColor = user ? NSColor.whiteColor : NSColor.labelColor;
  _bubble.fillColor = user
    ? [NSColor colorWithDisplayP3Red:26.0 / 255 green:26.0 / 255 blue:26.0 / 255 alpha:1]
    : [NSColor colorWithName:nil
             dynamicProvider:^NSColor *(NSAppearance *appearance) {
               BOOL const dark =
                 [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
                   isEqualToString:NSAppearanceNameDarkAqua];
               return [NSColor colorWithDisplayP3Red:(dark ? 38.0 : 233.0) / 255
                                               green:(dark ? 38.0 : 233.0) / 255
                                                blue:(dark ? 41.0 : 234.0) / 255
                                               alpha:1];
             }];
  self.needsLayout = YES;
}

- (void)layout
{
  [super layout];
  _bubble.frame = [DEChatBubble bubbleFrameForText:_label.stringValue user:_user width:NSWidth(self.bounds)];
  _label.frame = NSInsetRect(_bubble.contentView.bounds, DEChatTextInset, DEChatTextVerticalInset);
}

@end

@interface DEChatTranscriptItem : NSCollectionViewItem
@end

@implementation DEChatTranscriptItem
- (void)loadView
{
  self.view = [DEChatBubble new];
}
@end

@interface DEChatTranscriptCollection : NSCollectionView
@end

@interface DEChatThinkingView : NSView
@end

@implementation DEChatThinkingView {
  CALayer *_bubble;
  NSArray<CALayer *> *_dots;
}

- (BOOL)isFlipped
{
  return YES;
}

- (instancetype)initWithFrame:(NSRect)frame
{
  self = [super initWithFrame:frame];
  if (self) {
    self.wantsLayer = YES;
    [self setAccessibilityElement:YES];
    [self setAccessibilityRole:NSAccessibilityStaticTextRole];
    [self setAccessibilityLabel:NSLocalizedString(@"Thinking…", nil)];
    _bubble = [CALayer layer];
    _bubble.cornerRadius = 20;
    _bubble.cornerCurve = kCACornerCurveContinuous;
    [self.layer addSublayer:_bubble];
    _dots = @[ [CALayer layer], [CALayer layer], [CALayer layer] ];
    for (CALayer *dot in _dots) {
      dot.cornerRadius = 4;
      [_bubble addSublayer:dot];
    }
  }
  return self;
}

- (void)layout
{
  [super layout];
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  _bubble.frame = NSMakeRect(16, 4, 67, 42);
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    _bubble.backgroundColor = NSColor.quaternaryLabelColor.CGColor;
    for (NSUInteger i = 0; i < _dots.count; i++) {
      CALayer *const dot = _dots[i];
      dot.frame = NSMakeRect(17.5 + i * 12, 17, 8, 8);
      dot.backgroundColor = NSColor.secondaryLabelColor.CGColor;
    }
  }];
  [CATransaction commit];
}

- (void)viewDidChangeEffectiveAppearance
{
  [super viewDidChangeEffectiveAppearance];
  self.needsLayout = YES;
}

- (void)viewDidMoveToWindow
{
  [super viewDidMoveToWindow];
  const BOOL animating = self.window && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  const CFTimeInterval started = CACurrentMediaTime();
  for (NSUInteger i = 0; i < _dots.count; i++) {
    CALayer *const dot = _dots[i];
    [dot removeAnimationForKey:DEChatThinkingPulse];
    dot.opacity = animating ? 0.3 : 1;
    if (animating) {
      CAKeyframeAnimation *const pulse = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
      pulse.values = @[ @0.3, @1, @0.3 ];
      pulse.keyTimes = @[ @0, @0.5, @1 ];
      CAMediaTimingFunction *const ease = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      pulse.timingFunctions = @[ ease, ease ];
      pulse.duration = 1.2;
      pulse.beginTime = [dot convertTime:started fromLayer:nil] + i * 0.2;
      pulse.repeatCount = HUGE_VALF;
      [dot addAnimation:pulse forKey:DEChatThinkingPulse];
    }
  }
}

@end

@interface DEChatThinkingItem : NSCollectionViewItem
@end

@implementation DEChatThinkingItem
- (void)loadView
{
  self.view = [DEChatThinkingView new];
}
@end

@implementation DEChatTranscriptCollection
- (BOOL)isFlipped
{
  return YES;
}
@end

static CGFloat DEChatSpring(CGFloat time, CGFloat damping, CGFloat response, CGFloat velocity)
{
  const CGFloat frequency = 2 * M_PI / response;
  const CGFloat damped = frequency * std::sqrt(1 - damping * damping);
  return 1 -
    std::exp(-damping * frequency * time) *
    (std::cos(damped * time) + (damping * frequency - velocity) / damped * std::sin(damped * time));
}

@interface DEDesignChatTranscriptView () <DEDesignChatCollectionLayoutProvider, NSCollectionViewDataSource>
@end

@implementation DEDesignChatTranscriptView {
  NSScrollView *_scroll;
  NSCollectionView *_collection;
  NSMutableArray<NSString *> *_messages;
  NSMutableIndexSet *_users;
  BOOL _thinking;
  BOOL _thinkingPending;
  NSIndexPath *_pendingReplyPath;
  NSButton *_jump;
  BOOL _jumpVisible;
  NSTimer *_motion;
  NSIndexPath *_flyingPath;
  DEChatBubble *_flyingBubble;
}

- (BOOL)isFlipped
{
  return YES;
}

- (instancetype)initWithFrame:(NSRect)frame
{
  self = [super initWithFrame:frame];
  if (!self) {
    return nil;
  }
  self.clipsToBounds = NO;
  self.wantsLayer = YES;
  _messages = [NSMutableArray array];
  _users = [NSMutableIndexSet indexSet];
  _scroll = [NSScrollView new];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _collection = [DEChatTranscriptCollection new];
  _collection.autoresizingMask = NSViewWidthSizable;
  _collection.backgroundColors = @[ NSColor.clearColor ];
  DEDesignChatCollectionLayout *const layout = [DEDesignChatCollectionLayout new];
  layout.provider = self;
  _collection.collectionViewLayout = layout;
  [_collection registerClass:DEChatTranscriptItem.class forItemWithIdentifier:DEChatBubbleIdentifier];
  [_collection registerClass:DEChatThinkingItem.class forItemWithIdentifier:DEChatThinkingIdentifier];
  _collection.dataSource = self;
  _scroll.documentView = _collection;
  _scroll.contentView.postsBoundsChangedNotifications = YES;
  [self addSubview:_scroll];

  _jump = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.down"
                                              accessibilityDescription:NSLocalizedString(@"Scroll to Bottom", nil)]
                             target:self
                             action:@selector(_jumpToBottom:)];
  _jump.bordered = NO;
  _jump.image = [_jump.image
    imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:15
                                                                                 weight:NSFontWeightSemibold]];
  _jump.contentTintColor = NSColor.labelColor;
  _jump.wantsLayer = YES;
  _jump.layer.cornerRadius = 17;
  _jump.layer.shadowColor = NSColor.blackColor.CGColor;
  _jump.layer.shadowOpacity = 0.28;
  _jump.layer.shadowRadius = 6;
  _jump.layer.shadowOffset = CGSizeMake(0, -2);
  [self _updateJumpAppearance];
  _jump.hidden = YES;
  [self addSubview:_jump positioned:NSWindowAbove relativeTo:_scroll];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(_updateJumpVisibility:)
                                             name:NSViewBoundsDidChangeNotification
                                           object:_scroll.contentView];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(_willStartLiveScroll:)
                                             name:NSScrollViewWillStartLiveScrollNotification
                                           object:_scroll];
  return self;
}

- (void)_updateJumpAppearance
{
  [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
    _jump.layer.backgroundColor = NSColor.controlBackgroundColor.CGColor;
    _jump.layer.borderColor = NSColor.separatorColor.CGColor;
    _jump.layer.borderWidth = 1;
  }];
}

- (void)viewDidChangeEffectiveAppearance
{
  [super viewDidChangeEffectiveAppearance];
  [self _updateJumpAppearance];
}

- (void)layout
{
  [super layout];
  if (!NSEqualRects(_scroll.frame, self.bounds)) {
    _scroll.frame = self.bounds;
    [_collection.collectionViewLayout invalidateLayout];
  }
  _jump.frame = NSMakeRect((NSWidth(self.bounds) - 34) / 2, MAX(0, NSHeight(self.bounds) - 46), 34, 34);
  [self _updateJumpVisibility:nil];
}

- (BOOL)isUserMessageAtIndex:(NSUInteger)index
{
  return [_users containsIndex:index];
}

- (NSInteger)collectionView:(NSCollectionView *)collection numberOfItemsInSection:(NSInteger)section
{
  return _messages.count + _thinking;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collection
     itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path
{
  if (_thinking && path.item == _messages.count) {
    return [collection makeItemWithIdentifier:DEChatThinkingIdentifier forIndexPath:path];
  }
  NSCollectionViewItem *const item = [collection makeItemWithIdentifier:DEChatBubbleIdentifier forIndexPath:path];
  [(DEChatBubble *)item.view configureWithText:_messages[path.item] user:[self isUserMessageAtIndex:path.item]];
  item.view.hidden = [_flyingPath isEqual:path];
  return item;
}

- (CGFloat)heightForMessageAtIndex:(NSUInteger)index width:(CGFloat)width
{
  if (index >= _messages.count) {
    return _thinking && index == _messages.count ? DEChatThinkingHeight : 0;
  }
  const BOOL user = [self isUserMessageAtIndex:index];
  return NSHeight([DEChatBubble bubbleFrameForText:_messages[index] user:user width:width]) + (user ? 16 : 8);
}

- (CGFloat)_bottomOffset
{
  return MAX(0,
             _collection.collectionViewLayout.collectionViewContentSize.height - NSHeight(_scroll.contentView.bounds));
}

- (CGFloat)_distanceToDocumentBottom
{
  return NSMaxY(_collection.bounds) - NSMaxY(_scroll.documentVisibleRect);
}

- (void)_updateJumpVisibility:(NSNotification *)notification
{
  const CGFloat distance = [self _distanceToDocumentBottom];
  const BOOL showing = distance > (_jumpVisible ? 8 : 140);
  if (showing == _jumpVisible) {
    return;
  }
  _jumpVisible = showing;
  [_jump.layer removeAnimationForKey:@"jumpScale"];
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    _jump.hidden = !showing;
    return;
  }
  if (showing) {
    _jump.hidden = NO;
    CASpringAnimation *const spring = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    spring.fromValue = @0.6;
    spring.toValue = @1;
    spring.damping = 14;
    spring.initialVelocity = 0.3;
    spring.duration = 0.3;
    [_jump.layer addAnimation:spring forKey:@"jumpScale"];
  } else {
    [CATransaction begin];
    __weak DEDesignChatTranscriptView *const weakSelf = self;
    [CATransaction setCompletionBlock:^{
      DEDesignChatTranscriptView *const owner = weakSelf;
      if (owner && !owner->_jumpVisible) {
        owner->_jump.hidden = YES;
      }
    }];
    CABasicAnimation *const shrink = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    shrink.fromValue = @1;
    shrink.toValue = @0.6;
    shrink.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
    shrink.duration = 0.12;
    [_jump.layer addAnimation:shrink forKey:@"jumpScale"];
    [CATransaction commit];
  }
}

- (void)_interruptMotion
{
  [_motion invalidate];
  _motion = nil;
  if (_flyingPath) {
    [_collection itemAtIndexPath:_flyingPath].view.hidden = NO;
    _flyingPath = nil;
  }
  [_flyingBubble removeFromSuperview];
  _flyingBubble = nil;
}

- (void)_finishMotionRevealingMessages:(BOOL)reveal
{
  [self _interruptMotion];
  if (_thinkingPending) {
    [self _insertThinkingRevealing:reveal];
  }
  if (_pendingReplyPath) {
    NSIndexPath *const path = _pendingReplyPath;
    _pendingReplyPath = nil;
    if (reveal) {
      [self _revealMessageIfBelowViewportAtIndexPath:path];
      [self _animateReplyAtIndexPath:path];
    }
  }
}

- (void)_willStartLiveScroll:(NSNotification *)notification
{
  [self _finishMotionRevealingMessages:NO];
}

- (void)_setOffset:(CGFloat)y
{
  [_scroll.contentView scrollToPoint:NSMakePoint(0, y)];
  [_scroll reflectScrolledClipView:_scroll.contentView];
  [self _updateJumpVisibility:nil];
}

- (void)_jumpToBottom:(id)sender
{
  [self _finishMotionRevealingMessages:NO];
  const CGFloat destination = NSMinY(_scroll.contentView.bounds) + [self _distanceToDocumentBottom];
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    [self _setOffset:destination];
    return;
  }
  __weak DEDesignChatTranscriptView *const weakSelf = self;
  [NSAnimationContext
    runAnimationGroup:^(NSAnimationContext *context) {
      context.duration = 0.25;
      context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
      [_scroll.contentView.animator setBoundsOrigin:NSMakePoint(0, destination)];
    }
    completionHandler:^{
      DEDesignChatTranscriptView *const owner = weakSelf;
      if (owner) {
        [owner->_scroll reflectScrolledClipView:owner->_scroll.contentView];
        [owner _updateJumpVisibility:nil];
      }
    }];
}

- (void)_revealMessageIfBelowViewportAtIndexPath:(NSIndexPath *)path
{
  NSCollectionViewLayoutAttributes *const attributes =
    [_collection.collectionViewLayout layoutAttributesForItemAtIndexPath:path];
  const NSRect visible = _collection.visibleRect;
  if (attributes && NSMinY(attributes.frame) >= NSMaxY(visible)) {
    const CGFloat revealHeight = MIN(NSHeight(attributes.frame), NSHeight(visible) / 2);
    const CGFloat delta = NSMinY(attributes.frame) + revealHeight - NSMaxY(visible);
    [self _setOffset:MIN([self _bottomOffset], NSMinY(_scroll.contentView.bounds) + delta)];
    [_collection layoutSubtreeIfNeeded];
  }
}

- (void)_animateReplyAtIndexPath:(NSIndexPath *)path
{
  NSView *const view = [_collection itemAtIndexPath:path].view;
  NSCollectionViewLayoutAttributes *const final =
    [_collection.collectionViewLayout layoutAttributesForItemAtIndexPath:path];
  if (!view || !final) {
    return;
  }
  NSCollectionViewLayoutAttributes *const initial =
    [DEDesignChatCollectionLayout initialAttributesForAttributes:final
                                                  viewportBottom:NSMaxY(_collection.visibleRect)
                                                        slidesIn:YES];
  const CGFloat distance = NSMinY(initial.frame) - NSMinY(final.frame);
  if (distance <= 0) {
    return;
  }
  view.wantsLayer = YES;
  [view layoutSubtreeIfNeeded];
  CABasicAnimation *const slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
  slide.fromValue = @(distance);
  slide.toValue = @0;
  slide.duration = DEChatInsertionDuration;
  slide.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2:0.75:0.25:1];
  [view.layer addAnimation:slide forKey:@"replySlide"];
}

- (void)showThinking
{
  if (_thinking || _thinkingPending || ![self isUserMessageAtIndex:_messages.count - 1]) {
    return;
  }
  if (_motion) {
    _thinkingPending = YES;
    return;
  }
  [self _insertThinkingRevealing:YES];
}

- (void)_insertThinkingRevealing:(BOOL)reveal
{
  _thinkingPending = NO;
  _thinking = YES;
  NSIndexPath *const path = [NSIndexPath indexPathForItem:_messages.count inSection:0];
  if (self.window) {
    [_collection insertItemsAtIndexPaths:[NSSet setWithObject:path]];
  } else {
    [_collection reloadData];
  }
  [_collection layoutSubtreeIfNeeded];
  if (reveal) {
    [self _revealMessageIfBelowViewportAtIndexPath:path];
  }
  if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    CALayer *const layer = [_collection itemAtIndexPath:path].view.layer;
    CABasicAnimation *const fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0;
    fade.toValue = @1;
    fade.duration = 0.18;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [layer addAnimation:fade forKey:@"thinkingFade"];
  }
  [self _updateJumpVisibility:nil];
}

- (void)dismissThinking
{
  _thinkingPending = NO;
  if (!_thinking) {
    return;
  }
  _thinking = NO;
  if (self.window) {
    NSIndexPath *const path = [NSIndexPath indexPathForItem:_messages.count inSection:0];
    [_collection deleteItemsAtIndexPaths:[NSSet setWithObject:path]];
  } else {
    [_collection reloadData];
  }
  [_collection layoutSubtreeIfNeeded];
  [self _updateJumpVisibility:nil];
}

- (void)appendMessage:(NSString *)text user:(BOOL)user launchRectInWindow:(NSRect)launchRect
{
  if (!text.length) {
    return;
  }
  [self layoutSubtreeIfNeeded];
  const BOOL animated =
    _messages.count > 0 && self.window && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  const BOOL flight = animated && user && !NSIsEmptyRect(launchRect);
  if (user) {
    [self dismissThinking];
    [self _finishMotionRevealingMessages:NO];
  }
  const BOOL replacesThinking = !user && _thinking;
  NSIndexPath *const path = [NSIndexPath indexPathForItem:_messages.count inSection:0];
  if (flight) {
    _flyingPath = path;
  }
  if (flight || (!user && animated)) {
    ((DEDesignChatCollectionLayout *)_collection.collectionViewLayout).inPlaceInsertion = path;
  }
  void (^const append)(void) = ^{
    _thinking = NO;
    _thinkingPending = NO;
    [_messages addObject:text];
    if (user) {
      [_users addIndex:path.item];
    }
  };
  if (!self.window) {
    append();
    [_collection reloadData];
  } else if (animated && !flight) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
      context.duration = DEChatInsertionDuration;
      context.allowsImplicitAnimation = YES;
      context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2:0.75:0.25:1];
      [_collection
        performBatchUpdates:^{
          append();
          if (replacesThinking) {
            [_collection deleteItemsAtIndexPaths:[NSSet setWithObject:path]];
          }
          [_collection insertItemsAtIndexPaths:[NSSet setWithObject:path]];
        }
          completionHandler:nil];
    }];
  } else {
    append();
    if (replacesThinking) {
      [_collection reloadItemsAtIndexPaths:[NSSet setWithObject:path]];
    } else {
      [_collection insertItemsAtIndexPaths:[NSSet setWithObject:path]];
    }
  }
  [_collection layoutSubtreeIfNeeded];
  if (user) {
    [self _scrollToSentMessage:path text:text launchRect:launchRect animated:animated flight:flight];
  } else if (_motion && animated &&
             NSMinY([_collection.collectionViewLayout layoutAttributesForItemAtIndexPath:path].frame) >=
               NSMaxY(_collection.visibleRect)) {
    _pendingReplyPath = path;
  } else {
    [self _revealMessageIfBelowViewportAtIndexPath:path];
    if (animated) {
      [self _animateReplyAtIndexPath:path];
    }
  }
  [self _updateJumpVisibility:nil];
}

- (void)_scrollToSentMessage:(NSIndexPath *)path
                        text:(NSString *)text
                  launchRect:(NSRect)launchRect
                    animated:(BOOL)animated
                      flight:(BOOL)flight
{
  NSCollectionViewLayoutAttributes *const attributes =
    [_collection.collectionViewLayout layoutAttributesForItemAtIndexPath:path];
  if (!attributes) {
    [self _interruptMotion];
    return;
  }
  const CGFloat from = NSMinY(_scroll.contentView.bounds);
  const CGFloat to = MIN([self _bottomOffset], NSMinY(attributes.frame));
  if (!animated) {
    [self _setOffset:to];
    return;
  }
  const NSRect landing = NSOffsetRect([self convertRect:attributes.frame fromView:_collection], 0, from - to);
  NSRect launch = landing;
  NSPoint control = NSZeroPoint;
  if (flight) {
    const NSRect textOrigin = [self convertRect:launchRect fromView:nil];
    const NSRect bubble = [DEChatBubble bubbleFrameForText:text user:YES width:NSWidth(landing)];
    launch.origin.x = NSMinX(textOrigin) - NSMinX(bubble) - DEChatTextInset;
    launch.origin.y = NSMinY(textOrigin) - NSMinY(bubble) - DEChatTextVerticalInset;
    const CGFloat dx = NSMinX(landing) - NSMinX(launch);
    const CGFloat dy = NSMinY(landing) - NSMinY(launch);
    const CGFloat length = MAX(1, std::hypot(dx, dy));
    const CGFloat normalX = -dy / length;
    const CGFloat baseX = NSMinX(launch) + dx * 0.61;
    CGFloat bulge = 120;
    if (std::abs(normalX) > 0.001) {
      for (NSUInteger sample = 1; sample < 24; sample++) {
        const CGFloat t = sample / 24.0;
        const CGFloat u = 1 - t;
        const CGFloat unbent = u * u * NSMinX(launch) + 2 * u * t * baseX + t * t * NSMinX(landing);
        const CGFloat room =
          normalX > 0 ? NSWidth(self.bounds) - 8 - NSMaxX(bubble) - unbent : unbent + NSMinX(bubble) - 8;
        bulge = MIN(bulge, room / std::abs(2 * u * t * normalX));
      }
    }
    bulge = MAX(0, bulge);
    control = NSMakePoint(baseX + normalX * bulge, NSMinY(launch) + dy * 0.61 + dx / length * bulge);
    _flyingBubble = [[DEChatBubble alloc] initWithFrame:landing];
    _flyingBubble.wantsLayer = YES;
    [_flyingBubble configureWithText:text user:YES];
    [self addSubview:_flyingBubble positioned:NSWindowAbove relativeTo:nil];
    [_flyingBubble layoutSubtreeIfNeeded];
    CAKeyframeAnimation *const spring = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    NSMutableArray<NSValue *> *const offsets = [NSMutableArray array];
    constexpr NSUInteger samples = 60;
    for (NSUInteger sample = 0; sample <= samples; sample++) {
      const CGFloat t = sample == samples ? 1 : DEChatSpring(DEChatInsertionDuration * sample / samples, 0.9, 0.42, 0);
      const CGFloat u = 1 - t;
      const CGFloat x = u * u * (NSMinX(launch) - NSMinX(landing)) + 2 * u * t * (control.x - NSMinX(landing));
      const CGFloat y = u * u * (NSMinY(launch) - NSMinY(landing)) + 2 * u * t * (control.y - NSMinY(landing));
      [offsets addObject:[NSValue valueWithCATransform3D:CATransform3DMakeTranslation(x, y, 0)]];
    }
    spring.values = offsets;
    spring.duration = DEChatInsertionDuration;
    [_flyingBubble.layer addAnimation:spring forKey:@"sendFlight"];
  }
  const CFTimeInterval started = CACurrentMediaTime();
  __weak DEDesignChatTranscriptView *const weakSelf = self;
  _motion = [NSTimer timerWithTimeInterval:1.0 / 60
                                   repeats:YES
                                     block:^(NSTimer *timer) {
                                       DEDesignChatTranscriptView *const owner = weakSelf;
                                       if (!owner) {
                                         [timer invalidate];
                                         return;
                                       }
                                       const CGFloat elapsed = CACurrentMediaTime() - started;
                                       if (elapsed >= DEChatInsertionDuration) {
                                         [owner _setOffset:to];
                                         [owner->_collection layoutSubtreeIfNeeded];
                                         [owner _finishMotionRevealingMessages:YES];
                                         return;
                                       }
                                       const CGFloat scrollProgress =
                                         DEChatSpring(elapsed, 0.88, DEChatInsertionDuration, 0.5);
                                       [owner _setOffset:from + (to - from) * scrollProgress];
                                     }];
  [NSRunLoop.mainRunLoop addTimer:_motion forMode:NSRunLoopCommonModes];
}

@end
