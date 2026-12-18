#import "DEDesignChatCollectionLayout.h"

@implementation DEDesignChatCollectionLayout {
  NSMutableArray<NSCollectionViewLayoutAttributes *> *_attributes;
  NSMutableSet<NSIndexPath *> *_insertions;
  NSUInteger _dirtyIndex;
  CGFloat _width;
  CGFloat _viewportHeight;
  CGFloat _contentHeight;
}

- (instancetype)init
{
  self = [super init];
  if (self) {
    _attributes = [NSMutableArray array];
    _insertions = [NSMutableSet set];
  }
  return self;
}

- (void)prepareLayout
{
  [super prepareLayout];
  NSCollectionView *const collection = self.collectionView;
  id<DEDesignChatCollectionLayoutProvider> const provider = self.provider;
  const NSSize viewport =
    collection.enclosingScrollView ? collection.enclosingScrollView.contentView.bounds.size : collection.bounds.size;
  const NSUInteger count = collection.numberOfSections > 0 && provider ? [collection numberOfItemsInSection:0] : 0;
  const NSUInteger start = _width == viewport.width ? MIN(MIN(_dirtyIndex, _attributes.count), count) : 0;
  _width = viewport.width;
  _viewportHeight = viewport.height;
  _dirtyIndex = NSUIntegerMax;
  [_attributes removeObjectsInRange:NSMakeRange(start, _attributes.count - start)];
  CGFloat y = NSMaxY(_attributes.lastObject.frame);
  BOOL previousUser = start > 0 && [provider isUserMessageAtIndex:start - 1];
  for (NSUInteger index = start; index < count; index++) {
    const BOOL user = [provider isUserMessageAtIndex:index];
    if (index > 0) {
      y += previousUser == user ? 4 : 12;
    }
    NSCollectionViewLayoutAttributes *const attributes = [NSCollectionViewLayoutAttributes
      layoutAttributesForItemWithIndexPath:[NSIndexPath indexPathForItem:index inSection:0]];
    const CGFloat height = [provider heightForMessageAtIndex:index width:_width];
    attributes.frame = NSMakeRect(0, y, _width, height);
    [_attributes addObject:attributes];
    y += height;
    previousUser = user;
  }
  _contentHeight = y;
  for (NSUInteger i = count; i > 0; i--) {
    if ([provider isUserMessageAtIndex:i - 1]) {
      const NSRect frame = _attributes[i - 1].frame;
      const CGFloat fromTop = y - NSMinY(frame);
      const CGFloat relevant = fromTop > _viewportHeight ? y - NSMaxY(frame) : fromTop;
      _contentHeight += MAX(0, _viewportHeight - relevant);
      break;
    }
  }
}

- (NSSize)collectionViewContentSize
{
  return NSMakeSize(_width, _contentHeight);
}

- (NSArray<NSCollectionViewLayoutAttributes *> *)layoutAttributesForElementsInRect:(NSRect)rect
{
  NSUInteger low = 0;
  NSUInteger high = _attributes.count;
  while (low < high) {
    const NSUInteger mid = low + (high - low) / 2;
    if (NSMaxY(_attributes[mid].frame) < NSMinY(rect)) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  NSMutableArray *const matches = [NSMutableArray array];
  for (NSUInteger i = low; i < _attributes.count; i++) {
    NSCollectionViewLayoutAttributes *const attributes = _attributes[i];
    if (NSMinY(attributes.frame) > NSMaxY(rect)) {
      break;
    }
    if (NSIntersectsRect(attributes.frame, rect)) {
      [matches addObject:attributes];
    }
  }
  return matches;
}

- (NSCollectionViewLayoutAttributes *)layoutAttributesForItemAtIndexPath:(NSIndexPath *)indexPath
{
  return indexPath.section == 0 && indexPath.item < _attributes.count ? _attributes[indexPath.item] : nil;
}

- (BOOL)shouldInvalidateLayoutForBoundsChange:(NSRect)newBounds
{
  return NSWidth(newBounds) != _width ||
    NSHeight(self.collectionView.enclosingScrollView.contentView.bounds) != _viewportHeight;
}

- (void)invalidateLayoutWithContext:(NSCollectionViewLayoutInvalidationContext *)context
{
  if (context.invalidateEverything || context.invalidateDataSourceCounts || !context.invalidatedItemIndexPaths.count) {
    _dirtyIndex = 0;
  } else {
    for (NSIndexPath *path in context.invalidatedItemIndexPaths) {
      _dirtyIndex = MIN(_dirtyIndex, path.item);
    }
  }
  [super invalidateLayoutWithContext:context];
}

- (void)invalidateMessageAtIndexPath:(NSIndexPath *)indexPath
{
  NSCollectionViewLayoutInvalidationContext *const context = [NSCollectionViewLayoutInvalidationContext new];
  [context invalidateItemsAtIndexPaths:[NSSet setWithObject:indexPath]];
  [self invalidateLayoutWithContext:context];
}

- (void)prepareForCollectionViewUpdates:(NSArray<NSCollectionViewUpdateItem *> *)updates
{
  [super prepareForCollectionViewUpdates:updates];
  [_insertions removeAllObjects];
  for (NSCollectionViewUpdateItem *update in updates) {
    if (update.updateAction == NSCollectionUpdateActionInsert && update.indexPathAfterUpdate) {
      [_insertions addObject:update.indexPathAfterUpdate];
    }
  }
}

+ (NSCollectionViewLayoutAttributes *)initialAttributesForAttributes:(NSCollectionViewLayoutAttributes *)attributes
                                                      viewportBottom:(CGFloat)viewportBottom
                                                            slidesIn:(BOOL)slidesIn
{
  NSCollectionViewLayoutAttributes *const initial = [attributes copy];
  if (slidesIn) {
    NSRect frame = initial.frame;
    frame.origin.y = viewportBottom + 100;
    initial.frame = frame;
  }
  return initial;
}

- (NSCollectionViewLayoutAttributes *)initialLayoutAttributesForAppearingItemAtIndexPath:(NSIndexPath *)indexPath
{
  NSCollectionViewLayoutAttributes *const attributes = [self layoutAttributesForItemAtIndexPath:indexPath];
  return attributes
    ? [DEDesignChatCollectionLayout initialAttributesForAttributes:attributes
                                                    viewportBottom:NSMaxY(self.collectionView.visibleRect)
                                                          slidesIn:[_insertions containsObject:indexPath] &&
                                                          ![self.inPlaceInsertion isEqual:indexPath]]
    : [super initialLayoutAttributesForAppearingItemAtIndexPath:indexPath];
}

- (void)finalizeCollectionViewUpdates
{
  [super finalizeCollectionViewUpdates];
  [_insertions removeAllObjects];
  self.inPlaceInsertion = nil;
}

@end
