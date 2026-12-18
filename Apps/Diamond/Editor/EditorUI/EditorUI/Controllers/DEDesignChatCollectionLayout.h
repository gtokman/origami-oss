#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@protocol DEDesignChatCollectionLayoutProvider <NSObject>
- (BOOL)isUserMessageAtIndex:(NSUInteger)index;
- (CGFloat)heightForMessageAtIndex:(NSUInteger)index width:(CGFloat)width;
@end

@interface DEDesignChatCollectionLayout : NSCollectionViewLayout
@property (nonatomic, weak, nullable) id<DEDesignChatCollectionLayoutProvider> provider;
@property (nonatomic, copy, nullable) NSIndexPath *inPlaceInsertion;
- (void)invalidateMessageAtIndexPath:(NSIndexPath *)indexPath;
+ (NSCollectionViewLayoutAttributes *)initialAttributesForAttributes:(NSCollectionViewLayoutAttributes *)attributes
                                                      viewportBottom:(CGFloat)viewportBottom
                                                            slidesIn:(BOOL)slidesIn;
@end

NS_ASSUME_NONNULL_END
