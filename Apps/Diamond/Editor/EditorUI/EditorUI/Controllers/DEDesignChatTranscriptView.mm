#import "DEDesignChatTranscriptView.h"

#include <cmath>

#import <QuartzCore/QuartzCore.h>

#import "DEDesignChatCollectionLayout.h"

static NSString *const DEChatBubbleIdentifier = @"DEDesignChatBubble";
static const CGFloat DEChatBubbleRadius = 22;
static const CGFloat DEChatTextInset = 13;
static const CGFloat DEChatTextVerticalInset = 10;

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

@interface DEDesignChatTranscriptView () <DEDesignChatCollectionLayoutProvider>
@end

@implementation DEDesignChatTranscriptView {
  NSScrollView *_scroll;
  NSCollectionView *_collection;
  DEDesignChatCollectionLayout *_transcriptLayout;
  NSCollectionViewDiffableDataSource<NSNumber *, NSUUID *> *_dataSource;
  NSMutableArray<NSUUID *> *_identifiers;
  NSMutableDictionary<NSUUID *, NSString *> *_text;
  NSMutableSet<NSUUID *> *_users;
  NSButton *_jump;
  BOOL _jumpVisible;
  NSTimer *_motion;
  NSUUID *_flyingIdentifier;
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
  _identifiers = [NSMutableArray array];
  _text = [NSMutableDictionary dictionary];
  _users = [NSMutableSet set];
  _scroll = [NSScrollView new];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  _collection = [DEChatTranscriptCollection new];
  _collection.autoresizingMask = NSViewWidthSizable;
  _collection.backgroundColors = @[ NSColor.clearColor ];
  _transcriptLayout = [DEDesignChatCollectionLayout new];
  _transcriptLayout.provider = self;
  _collection.collectionViewLayout = _transcriptLayout;
  [_collection registerClass:DEChatTranscriptItem.class forItemWithIdentifier:DEChatBubbleIdentifier];
  _scroll.documentView = _collection;
  _scroll.contentView.postsBoundsChangedNotifications = YES;
  [self addSubview:_scroll];

  __weak DEDesignChatTranscriptView *const weakSelf = self;
  _dataSource = [[NSCollectionViewDiffableDataSource alloc]
    initWithCollectionView:_collection
              itemProvider:^NSCollectionViewItem *(
                NSCollectionView *collection, NSIndexPath *path, NSUUID *identifier) {
                DEDesignChatTranscriptView *const owner = weakSelf;
                if (!owner) {
                  return nil;
                }
                NSCollectionViewItem *const item = [collection makeItemWithIdentifier:DEChatBubbleIdentifier
                                                                         forIndexPath:path];
                [(DEChatBubble *)item.view configureWithText:owner->_text[identifier]
                                                        user:[owner->_users containsObject:identifier]];
                item.view.hidden = [owner->_flyingIdentifier isEqual:identifier];
                return item;
              }];
  _jump = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.down.circle.fill"
                                              accessibilityDescription:NSLocalizedString(@"Scroll to Bottom", nil)]
                             target:self
                             action:@selector(_jumpToBottom:)];
  _jump.bordered = NO;
  _jump.font = [NSFont systemFontOfSize:26];
  _jump.wantsLayer = YES;
  _jump.hidden = YES;
  [self addSubview:_jump positioned:NSWindowAbove relativeTo:_scroll];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(_updateJumpVisibility:)
                                             name:NSViewBoundsDidChangeNotification
                                           object:_scroll.contentView];
  [NSNotificationCenter.defaultCenter addObserver:self
                                         selector:@selector(_interruptMotion:)
                                             name:NSScrollViewWillStartLiveScrollNotification
                                           object:_scroll];
  return self;
}

- (void)layout
{
  [super layout];
  if (!NSEqualRects(_scroll.frame, self.bounds)) {
    _scroll.frame = self.bounds;
    [_transcriptLayout invalidateLayout];
  }
  _jump.frame = NSMakeRect((NSWidth(self.bounds) - 34) / 2, MAX(0, NSHeight(self.bounds) - 46), 34, 34);
  [self _updateJumpVisibility:nil];
}

- (BOOL)isUserMessageAtIndex:(NSUInteger)index
{
  return index < _identifiers.count && [_users containsObject:_identifiers[index]];
}

- (CGFloat)heightForMessageAtIndex:(NSUInteger)index width:(CGFloat)width
{
  if (index >= _identifiers.count) {
    return 0;
  }
  const BOOL user = [self isUserMessageAtIndex:index];
  return NSHeight([DEChatBubble bubbleFrameForText:_text[_identifiers[index]] user:user width:width]) + (user ? 16 : 8);
}

- (CGFloat)_bottomOffset
{
  return MAX(0, _transcriptLayout.collectionViewContentSize.height - NSHeight(_scroll.contentView.bounds));
}

- (void)_updateJumpVisibility:(NSNotification *)notification
{
  const CGFloat distance = NSMaxY(_collection.bounds) - NSMaxY(_scroll.documentVisibleRect);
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

- (void)_interruptMotion:(NSNotification *)notification
{
  [_motion invalidate];
  _motion = nil;
  if (_flyingIdentifier) {
    NSIndexPath *const path = [_dataSource indexPathForItemIdentifier:_flyingIdentifier];
    if (path) {
      [_collection itemAtIndexPath:path].view.hidden = NO;
    }
    _flyingIdentifier = nil;
  }
  [_flyingBubble removeFromSuperview];
  _flyingBubble = nil;
}

- (void)_setOffset:(CGFloat)y
{
  [_scroll.contentView scrollToPoint:NSMakePoint(0, y)];
  [_scroll reflectScrolledClipView:_scroll.contentView];
}

- (void)_jumpToBottom:(id)sender
{
  [self _interruptMotion:nil];
  if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
    [self _setOffset:[self _bottomOffset]];
    return;
  }
  [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
    context.duration = 0.25;
    context.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_scroll.contentView.animator setBoundsOrigin:NSMakePoint(0, [self _bottomOffset])];
  }];
}

- (void)appendMessage:(NSString *)text user:(BOOL)user launchRectInWindow:(NSRect)launchRect
{
  if (!text.length) {
    return;
  }
  [self layoutSubtreeIfNeeded];
  const BOOL animated =
    _identifiers.count > 0 && self.window && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
  const BOOL flight = animated && user && !NSIsEmptyRect(launchRect);
  if (user) {
    [self _interruptMotion:nil];
  }
  NSUUID *const identifier = [NSUUID UUID];
  NSIndexPath *const path = [NSIndexPath indexPathForItem:_identifiers.count inSection:0];
  [_identifiers addObject:identifier];
  _text[identifier] = text;
  if (user) {
    [_users addObject:identifier];
  }
  if (flight) {
    _flyingIdentifier = identifier;
    _transcriptLayout.inPlaceInsertion = path;
  }
  NSDiffableDataSourceSnapshot *const snapshot = [_dataSource snapshot];
  if (snapshot.numberOfSections == 0) {
    [snapshot appendSectionsWithIdentifiers:@[ @0 ]];
  }
  [snapshot appendItemsWithIdentifiers:@[ identifier ]];
  [_dataSource applySnapshot:snapshot animatingDifferences:animated];
  [_collection layoutSubtreeIfNeeded];
  if (user) {
    [self _scrollToSentMessage:path text:text launchRect:launchRect animated:animated flight:flight];
  } else {
    NSCollectionViewLayoutAttributes *const reply = [_transcriptLayout layoutAttributesForItemAtIndexPath:path];
    if (reply && NSMinY(reply.frame) >= NSMaxY(_collection.visibleRect)) {
      [self _interruptMotion:nil];
      [self _setOffset:MIN([self _bottomOffset], NSMinY(reply.frame))];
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
  NSCollectionViewLayoutAttributes *const attributes = [_transcriptLayout layoutAttributesForItemAtIndexPath:path];
  if (!attributes) {
    [self _interruptMotion:nil];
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
    _flyingBubble = [[DEChatBubble alloc] initWithFrame:launch];
    [_flyingBubble configureWithText:text user:YES];
    [self addSubview:_flyingBubble positioned:NSWindowAbove relativeTo:nil];
  }
  const CFTimeInterval started = CACurrentMediaTime();
  __weak DEDesignChatTranscriptView *const weakSelf = self;
  _motion = [NSTimer
    timerWithTimeInterval:1.0 / 60
                  repeats:YES
                    block:^(NSTimer *timer) {
                      DEDesignChatTranscriptView *const owner = weakSelf;
                      if (!owner) {
                        [timer invalidate];
                        return;
                      }
                      const CGFloat elapsed = CACurrentMediaTime() - started;
                      if (elapsed >= 0.6) {
                        [owner _setOffset:to];
                        [owner _interruptMotion:nil];
                        return;
                      }
                      const CGFloat scrollProgress = DEChatSpring(elapsed, 0.88, 0.6, 0.5);
                      [owner _setOffset:from + (to - from) * scrollProgress];
                      if (flight) {
                        const CGFloat t = DEChatSpring(elapsed, 0.9, 0.42, 0);
                        const CGFloat u = 1 - t;
                        NSRect frame = landing;
                        frame.origin.x = u * u * NSMinX(launch) + 2 * u * t * control.x + t * t * NSMinX(landing);
                        frame.origin.y = u * u * NSMinY(launch) + 2 * u * t * control.y + t * t * NSMinY(landing);
                        owner->_flyingBubble.frame = frame;
                      }
                    }];
  [NSRunLoop.mainRunLoop addTimer:_motion forMode:NSRunLoopCommonModes];
}

@end
