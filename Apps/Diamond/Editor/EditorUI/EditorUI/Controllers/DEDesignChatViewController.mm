#import "DEDesignChatViewController.h"
#import "DEDesignChatTranscriptView.h"

#import <QuartzCore/QuartzCore.h>

#import <AIGenerationProviderLib/DEAIGenerationCredentialStore.h>
#import <EditorLib/DEEditor.h>
#import <EditorLib/DEModelController.h>
#import <EditorMCP/DEDesignChat.h>

static NSString *DEDesignChatAPIKey(void)
{
  NSString *const key =
    [[DEAIGenerationCredentialStore sharedStore] credentialForIdentifier:DEDesignChatCredentialIdentifier error:nil];
  return key.length ? key : NSProcessInfo.processInfo.environment[@"AI_GATEWAY_API_KEY"];
}

@implementation DEDesignChatViewController {
  DEDesignChat *_chat;
  __weak DEModelController *_modelController;
  DEIdentifier _requestContainerID;
  DEDesignChatTranscriptView *_transcript;
  NSTextField *_composer;
  NSTextField *_status;
  NSButton *_send;
  NSButton *_settings;
}

- (instancetype)initWithModelController:(DEModelController *)modelController
{
  self = [super initWithNibName:nil bundle:nil];
  if (self) {
    _modelController = modelController;
  }
  return self;
}

- (void)loadView
{
  self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 330, 500)];
  NSTextField *const title = [NSTextField labelWithString:NSLocalizedString(@"Design Chat", nil)];
  title.font = [NSFont boldSystemFontOfSize:15];
  _settings = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"gearshape"
                                                  accessibilityDescription:NSLocalizedString(@"Gateway Settings", nil)]
                                 target:self
                                 action:@selector(_configureKey:)];
  _settings.bordered = NO;
  _settings.toolTip = NSLocalizedString(@"Set AI Gateway API Key", nil);
  NSStackView *const header = [NSStackView stackViewWithViews:@[ title, _settings ]];
  [title setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
  [_settings setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  _transcript = [DEDesignChatTranscriptView new];
  _composer = [NSTextField textFieldWithString:@""];
  _composer.placeholderString = NSLocalizedString(@"Ask for a design change…", nil);
  _composer.bezeled = NO;
  _composer.drawsBackground = NO;
  _composer.focusRingType = NSFocusRingTypeNone;
  _composer.target = self;
  _composer.action = @selector(_sendMessage:);
  [_composer setContentHuggingPriority:NSLayoutPriorityDefaultLow
                        forOrientation:NSLayoutConstraintOrientationHorizontal];
  _send = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:@"arrow.up.circle.fill"
                                              accessibilityDescription:NSLocalizedString(@"Send", nil)]
                             target:self
                             action:@selector(_sendMessage:)];
  _send.bordered = NO;
  _send.font = [NSFont systemFontOfSize:25];
  [_send setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
  NSStackView *const inputRow = [NSStackView stackViewWithViews:@[ _composer, _send ]];
  inputRow.edgeInsets = NSEdgeInsetsMake(7, 13, 7, 8);
  NSVisualEffectView *const inputBackground = [NSVisualEffectView new];
  inputBackground.material = NSVisualEffectMaterialHUDWindow;
  inputBackground.blendingMode = NSVisualEffectBlendingModeWithinWindow;
  inputBackground.wantsLayer = YES;
  inputBackground.layer.cornerRadius = 22;
  inputBackground.layer.masksToBounds = YES;
  inputRow.translatesAutoresizingMaskIntoConstraints = NO;
  [inputBackground addSubview:inputRow];
  _status = [NSTextField labelWithString:@""];
  _status.textColor = NSColor.secondaryLabelColor;
  _status.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
  _status.lineBreakMode = NSLineBreakByTruncatingTail;
  for (NSView *view in @[ header, _transcript, _status, inputBackground ]) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
      [view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
      [view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
    ]];
  }
  [NSLayoutConstraint activateConstraints:@[
    [header.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:10],
    [_transcript.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:8],
    [_status.topAnchor constraintEqualToAnchor:_transcript.bottomAnchor constant:5],
    [inputBackground.topAnchor constraintEqualToAnchor:_status.bottomAnchor constant:6],
    [inputBackground.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
    [inputBackground.heightAnchor constraintEqualToConstant:42],
    [inputRow.leadingAnchor constraintEqualToAnchor:inputBackground.leadingAnchor],
    [inputRow.trailingAnchor constraintEqualToAnchor:inputBackground.trailingAnchor],
    [inputRow.centerYAnchor constraintEqualToAnchor:inputBackground.centerYAnchor],
  ]];
  [self _addMessage:NSLocalizedString(@"What would you like to make? Try “Make a card that fades on tap.”", nil)
               user:NO];
}

- (void)invalidate
{
  [_chat cancel];
  [_transcript dismissThinking];
  _modelController = nil;
  _requestContainerID = DEIdentifierInvalid;
}

- (void)focusComposer
{
  [self.view.window makeFirstResponder:_composer];
}

- (void)_addMessage:(NSString *)message user:(BOOL)user
{
  NSRect launch = NSZeroRect;
  if (user && _composer.window) {
    NSTextView *const editor = (NSTextView *)_composer.currentEditor;
    if (editor) {
      launch = [_composer.window convertRectFromScreen:[editor firstRectForCharacterRange:NSMakeRange(0, 0)
                                                                              actualRange:NULL]];
      launch.size.width = MAX(1, launch.size.width);
    }
    if (NSIsEmptyRect(launch)) {
      launch = [_composer convertRect:[_composer.cell drawingRectForBounds:_composer.bounds] toView:nil];
    }
  }
  [_transcript appendMessage:message user:user launchRectInWindow:launch];
}

- (void)_configureKey:(id)sender
{
  NSAlert *const alert = [NSAlert new];
  alert.messageText = NSLocalizedString(@"AI Gateway API Key", nil);
  alert.informativeText = NSLocalizedString(
    @"Design Chat sends your messages and relevant document data to Vercel AI Gateway. Your key is stored in Keychain. Leave it blank to remove the stored key.",
    nil);
  [alert addButtonWithTitle:NSLocalizedString(@"Save", nil)];
  [alert addButtonWithTitle:NSLocalizedString(@"Cancel", nil)];
  NSSecureTextField *const field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)];
  field.placeholderString = NSLocalizedString(@"AI Gateway API Key", nil);
  alert.accessoryView = field;
  [alert.window setInitialFirstResponder:field];
  __weak DEDesignChatViewController *const weakSelf = self;
  [alert beginSheetModalForWindow:self.view.window
                completionHandler:^(NSModalResponse result) {
                  DEDesignChatViewController *const controller = weakSelf;
                  if (result != NSAlertFirstButtonReturn || !controller) {
                    return;
                  }
                  NSString *const key =
                    [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                  NSError *error = nil;
                  DEAIGenerationCredentialStore *const store = [DEAIGenerationCredentialStore sharedStore];
                  BOOL const saved = key.length
                    ? [store saveCredential:key forIdentifier:DEDesignChatCredentialIdentifier error:&error]
                    : [store removeCredentialForIdentifier:DEDesignChatCredentialIdentifier error:&error];
                  if (saved) {
                    controller->_status.stringValue = key.length ? NSLocalizedString(@"API key saved.", nil)
                                                                 : NSLocalizedString(@"Stored API key removed.", nil);
                  } else {
                    [controller
                      _addMessage:error.localizedDescription ?: NSLocalizedString(@"Could not update Keychain.", nil)
                             user:NO];
                  }
                }];
}

- (void)_sendMessage:(id)sender
{
  if (!_send.enabled || !_modelController) {
    return;
  }
  NSString *const message =
    [_composer.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
  if (!message.length) {
    return;
  }
  DEEditor *const editor = _modelController.editor;
  if (!editor.currentContainer) {
    return;
  }
  if (!DEDesignChatAPIKey().length) {
    [self _configureKey:nil];
    return;
  }
  __weak DEDesignChatViewController *const weakSelf = self;
  if (!_chat) {
    DEDesignChatTransport const transport = [DEDesignChat gatewayTransportWithAPIKeyProvider:^{
      return DEDesignChatAPIKey();
    }];
    DEDesignChatTool const tool = DEDesignChatDocumentTools(_modelController, ^{
      DEDesignChatViewController *const controller = weakSelf;
      return controller ? controller->_requestContainerID : DEIdentifierInvalid;
    });
    _chat = [[DEDesignChat alloc] initWithTransport:transport tool:tool];
  }
  _requestContainerID = editor.currentContainerID;
  _status.stringValue = @"";
  [self.view layoutSubtreeIfNeeded];
  [self _addMessage:message user:YES];
  [_transcript showThinking];
  _composer.stringValue = @"";
  _send.enabled = NO;
  _settings.enabled = NO;
  [_chat send:message
    completion:^(NSString *reply, NSError *error) {
      DEDesignChatViewController *const controller = weakSelf;
      if (!controller || !controller->_modelController) {
        return;
      }
      controller->_requestContainerID = DEIdentifierInvalid;
      controller->_settings.enabled = YES;
      controller->_send.enabled = YES;
      NSString *const response = reply ?: error.localizedDescription;
      if (response.length) {
        [controller _addMessage:response user:NO];
      } else {
        [controller->_transcript dismissThinking];
      }
    }];
}

@end
