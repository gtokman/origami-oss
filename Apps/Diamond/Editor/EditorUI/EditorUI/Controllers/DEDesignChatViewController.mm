#import "DEDesignChatViewController.h"

#import <QuartzCore/QuartzCore.h>

#import <AIGenerationProviderLib/DEAIGenerationCredentialStore.h>
#import <EditorMCP/DEDesignChat.h>

static NSString *DEDesignChatAPIKey(void)
{
  NSString *const key =
    [[DEAIGenerationCredentialStore sharedStore] credentialForIdentifier:DEDesignChatCredentialIdentifier error:nil];
  return key.length ? key : NSProcessInfo.processInfo.environment[@"AI_GATEWAY_API_KEY"];
}

@interface DEDesignChatTranscriptView : NSView
@end

@implementation DEDesignChatTranscriptView

- (BOOL)isFlipped
{
  return YES;
}

@end

@implementation DEDesignChatViewController {
  DEDesignChat *_chat;
  __weak DEModelController *_modelController;
  DEPatchContainer *_Nullable (^_currentContainer)(void);
  DEPatchContainer *_requestContainer;
  NSScrollView *_scroll;
  NSStackView *_messages;
  NSTextField *_composer;
  NSTextField *_status;
  NSButton *_send;
  NSButton *_settings;
}

- (instancetype)initWithModelController:(DEModelController *)modelController
                       currentContainer:(DEPatchContainer *_Nullable (^)(void))currentContainer
{
  self = [super initWithNibName:nil bundle:nil];
  if (self) {
    _modelController = modelController;
    _currentContainer = [currentContainer copy];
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
  _scroll = [NSScrollView new];
  _scroll.drawsBackground = NO;
  _scroll.hasVerticalScroller = YES;
  _scroll.autohidesScrollers = YES;
  DEDesignChatTranscriptView *const transcript = [DEDesignChatTranscriptView new];
  transcript.translatesAutoresizingMaskIntoConstraints = NO;
  _scroll.documentView = transcript;
  _messages = [NSStackView new];
  _messages.orientation = NSUserInterfaceLayoutOrientationVertical;
  _messages.alignment = NSLayoutAttributeLeading;
  _messages.spacing = 12;
  _messages.translatesAutoresizingMaskIntoConstraints = NO;
  [transcript addSubview:_messages];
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
  for (NSView *view in @[ header, _scroll, _status, inputBackground ]) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
      [view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
      [view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
    ]];
  }
  [NSLayoutConstraint activateConstraints:@[
    [header.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:10],
    [_scroll.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:8],
    [_status.topAnchor constraintEqualToAnchor:_scroll.bottomAnchor constant:5],
    [inputBackground.topAnchor constraintEqualToAnchor:_status.bottomAnchor constant:6],
    [inputBackground.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
    [inputBackground.heightAnchor constraintGreaterThanOrEqualToConstant:42],
    [inputRow.leadingAnchor constraintEqualToAnchor:inputBackground.leadingAnchor],
    [inputRow.trailingAnchor constraintEqualToAnchor:inputBackground.trailingAnchor],
    [inputRow.centerYAnchor constraintEqualToAnchor:inputBackground.centerYAnchor],
    [transcript.topAnchor constraintEqualToAnchor:_scroll.contentView.topAnchor],
    [transcript.leadingAnchor constraintEqualToAnchor:_scroll.contentView.leadingAnchor],
    [transcript.widthAnchor constraintEqualToAnchor:_scroll.contentView.widthAnchor],
    [_messages.topAnchor constraintEqualToAnchor:transcript.topAnchor constant:8],
    [_messages.leadingAnchor constraintEqualToAnchor:transcript.leadingAnchor],
    [_messages.trailingAnchor constraintEqualToAnchor:transcript.trailingAnchor],
    [_messages.bottomAnchor constraintEqualToAnchor:transcript.bottomAnchor constant:-8],
  ]];
  [self _addMessage:NSLocalizedString(@"What would you like to make? Try “Make a card that fades on tap.”", nil)
               user:NO];
}

- (void)invalidate
{
  [_chat cancel];
  _modelController = nil;
  _requestContainer = nil;
}

- (void)focusComposer
{
  [self.view.window makeFirstResponder:_composer];
}

- (void)_addMessage:(NSString *)message user:(BOOL)user
{
  NSView *const row = [NSView new];
  NSBox *const bubble = [NSBox new];
  bubble.boxType = NSBoxCustom;
  bubble.borderWidth = 0;
  bubble.cornerRadius = 22;
  bubble.contentViewMargins = NSZeroSize;
  bubble.fillColor = user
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
  NSTextField *const label = [NSTextField wrappingLabelWithString:message];
  label.selectable = YES;
  label.textColor = user ? NSColor.whiteColor : NSColor.labelColor;
  bubble.translatesAutoresizingMaskIntoConstraints = NO;
  label.translatesAutoresizingMaskIntoConstraints = NO;
  [row addSubview:bubble];
  [bubble.contentView addSubview:label];
  [_messages addArrangedSubview:row];
  [NSLayoutConstraint activateConstraints:@[
    [row.widthAnchor constraintEqualToAnchor:_messages.widthAnchor],
    [bubble.topAnchor constraintEqualToAnchor:row.topAnchor],
    [bubble.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    [bubble.widthAnchor constraintLessThanOrEqualToAnchor:row.widthAnchor multiplier:0.92],
    user ? [bubble.trailingAnchor constraintEqualToAnchor:row.trailingAnchor]
         : [bubble.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
    [label.topAnchor constraintEqualToAnchor:bubble.contentView.topAnchor constant:10],
    [label.bottomAnchor constraintEqualToAnchor:bubble.contentView.bottomAnchor constant:-10],
    [label.leadingAnchor constraintEqualToAnchor:bubble.contentView.leadingAnchor constant:13],
    [label.trailingAnchor constraintEqualToAnchor:bubble.contentView.trailingAnchor constant:-13],
  ]];
  [_scroll layoutSubtreeIfNeeded];
  [_scroll.documentView
    scrollPoint:NSMakePoint(0, MAX(0, NSHeight(_scroll.documentView.bounds) - NSHeight(_scroll.contentView.bounds)))];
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
  DEPatchContainer *const container = _currentContainer();
  if (!container) {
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
      return controller ? controller->_requestContainer : nil;
    });
    _chat = [[DEDesignChat alloc] initWithTransport:transport tool:tool];
  }
  _requestContainer = container;
  _composer.stringValue = @"";
  _send.enabled = NO;
  _settings.enabled = NO;
  _status.stringValue = NSLocalizedString(@"Working on your design…", nil);
  [self _addMessage:message user:YES];
  [_chat send:message
    completion:^(NSString *reply, NSError *error) {
      DEDesignChatViewController *const controller = weakSelf;
      if (!controller || !controller->_modelController) {
        return;
      }
      controller->_requestContainer = nil;
      controller->_status.stringValue = @"";
      controller->_settings.enabled = YES;
      controller->_send.enabled = YES;
      [controller _addMessage:reply ?: error.localizedDescription user:NO];
    }];
}

@end
