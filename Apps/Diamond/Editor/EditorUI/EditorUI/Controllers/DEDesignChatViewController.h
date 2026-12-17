#import <AppKit/AppKit.h>

@class DEModelController;
@class DEPatchContainer;

@interface DEDesignChatViewController : NSViewController

- (instancetype)initWithModelController:(DEModelController *)modelController
                       currentContainer:(DEPatchContainer *_Nullable (^)(void))currentContainer;
- (void)invalidate;
- (void)focusComposer;

@end
