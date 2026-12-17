#import <AppKit/AppKit.h>

@class DEModelController;

@interface DEDesignChatViewController : NSViewController

- (instancetype)initWithModelController:(DEModelController *)modelController;
- (void)invalidate;
- (void)focusComposer;

@end
