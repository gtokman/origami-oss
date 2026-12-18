#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface DEDesignChatTranscriptView : NSView
- (void)appendMessage:(NSString *)text user:(BOOL)user launchRectInWindow:(NSRect)launchRect;
- (void)showThinking;
- (void)dismissThinking;
@end

NS_ASSUME_NONNULL_END
