/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

#import "DEEditorToolbarController.h"

#import <DesktopUIUtils/NSImage+Color.h>
#import <EditorLib/DECanvasController.h>
#import <EditorLib/DEDevicePickerController.h>
#import <EditorLib/DEDocument.h>
#import <EditorLib/DEEditor.h>
#import <EditorLib/DEEditorControllerToolbarInterface.h>
#import <EditorLib/DEEditorState.h>
#import <EditorLib/DEInsertionMenuController.h>
#import <EditorLib/DEModelController.h>
#import <EditorLib/DEResourceManager.h>
#import <EditorLib/DESplitViewController.h>
#import <EditorLib/DESplitViewSpacerToolbarItem.h>
#import <EditorLib/DEStyle.h>
#import <EditorLib/DEToolbarDisplayMode.h>
#import <EditorUtils/DEEditorDefines.h>
#import <EditorUtils/NSBundle+ImageLoading.h>
#import <EditorUtils/NSURL+ExternalRoutes.h>
#import <GraphLib/DEPatchEditorViewController.h>
#import <HelpLinksCore/DEHelpLink.h>
#import <HelpLinksCore/DEHelpLinks.h>
#import <HelpLinksCore/DEHelpLinksProvider.h>
#import <LayerHierarchyLib/DELayerListViewController.h>
#import <LoginCore/DELogin.h>
#import <LoginCore/DELoginProvider.h>
#import <LoginCore/DELoginToolbarButton.h>
#import <Model/DEComposition.h>
#import <OrigamiStyles/NSColor+DEColors.h>
#import <DiamondPreferences/DEPreference+Mutations.h>
#import <DiamondPreferences/DEPreferences.h>
#import <Utils/DBuildInfo.h>
#import <Utils/DRunLoopObserver.h>
#import <Utils/DSetterDefines.h>
#import <Utils/NSArray+DAdditions.h>
#import <Utils/NSString+DAdditions.h>
#import <ViewerEditorLib/DEFloatingViewerController.h>
#import <ViewerEditorLib/DEViewerController.h>

#import "DEEditorWindowController.h"
#import "DEShareController.h"

static NSString *const kDEToolbarItemDevicePicker = @"DEToolbarItemDevicePicker";
static NSString *const kDEToolbarItemDeviceUSB = @"DEToolbarItemDeviceUSB";
static NSString *const kDEToolbarItemShare = @"DEToolbarItemShare";
static NSString *const kDEToolbarItemHelp = @"DEToolbarItemHelp";
static NSString *const kDEToolbarItemFixedSpacer = @"kDEToolbarItemFixedSpacer";
static NSString *const kDEToolbarItemCanvasPatchGraphSplitControl = @"DEToolbarItemCanvasPatchGraphSplitControl";
static NSString *const kDEToolbarItemLogin = @"kDEToolbarItemLogin";
static NSString *const kDEToolbarItemInsertion = @"kDEToolbarItemInsertion";
static NSString *const kDEToolbarItemToggleViewer = @"kDEToolbarItemToggleViewer";
static NSString *const kDEToolbarItemDesignChat = @"DEToolbarItemDesignChat";

@interface DEEditorToolbarController () <NSToolbarDelegate,
                                         DECanvasDrawingToolObserver,
                                         DESplitViewControllerDivideObserver,
                                         DELoginToolbarButtonDelegate,
                                         DEEditorObserver>

@end

@implementation DEEditorToolbarController {
  __weak id<DEEditorControllerToolbarInterface, DECanvasDrawingToolSubscriber> _editorInterface;

  DEEditor *_editor;

  NSToolbar *_toolbar;

  id<DELoginToolbarButton> _loginToolbarButton;
  DEInsertionMenuController *_insertionMenuController;

  NSSegmentedControl *_editorSplitStateControl;
}

- (instancetype)
  initWithEditorInterface:
    (id<DEEditorControllerToolbarInterface, DECanvasDrawingToolSubscriber, DEInsertionMenuControllerDelegate>)
      editorInterface
                   editor:(DEEditor *)editor
{
  self = [super init];
  if (!self) {
    return nil;
  }

  _editorInterface = editorInterface;
  _editor = editor;

  _loginToolbarButton = [DELogin.provider newToolbarButton];
  _loginToolbarButton.delegate = self;

  _insertionMenuController = [[DEInsertionMenuController alloc] initWithEditorInterface:editorInterface];
  _insertionMenuController.delegate = editorInterface;
  [_editor addEditorObserver:self];
  [editorInterface addDrawingToolObserver:self];

  // Set ourselves up to be notified about split view changes
  [_editorInterface.canvasPatchSplitViewController addDivideObserver:self forDividerAtIndex:0];

  return self;
}

- (void)dealloc
{
  [_editorInterface removeDrawingToolObserver:self];
  [_editorInterface.canvasPatchSplitViewController removeDivideObserver:self];
  [_editor removeEditorObserver:self];
}

- (NSToolbar *)toolbar
{
  if (!_toolbar) {
    // Use a unique identifier because we mutate the toolbar per-document and otherwise, the changes
    // will be propagated across documents causing things to not be correct. If we ever allow
    // customization of the toolbar, this is going to be a problem as this identifier will be used
    // to store customization.
    NSString *toolbarIdentifier = [[NSUUID UUID] UUIDString];
    _toolbar = [[NSToolbar alloc] initWithIdentifier:toolbarIdentifier];
    _toolbar.displayMode = toolbarDisplayModeToNS(DEPreferences.toolbarDisplayMode);
    _toolbar.delegate = self;

    if (@available(macOS 13.0, *)) {
      NSMutableArray<NSToolbarItemIdentifier> *const centeredItems = [NSMutableArray new];
      [centeredItems addObjectsFromArray:[self toolbarCenterItems]];
      _toolbar.centeredItemIdentifiers = [NSSet setWithArray:centeredItems];
    }
  }
  return _toolbar;
}

#pragma mark - NSToolbarDelegate

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar
      itemForItemIdentifier:(NSString *)itemIdentifier
  willBeInsertedIntoToolbar:(BOOL)flag
{
  NSView *toolbarItemView;
  // nil toolbar item label by default since not every toolbar item needs a label (i.e. spacers)
  NSString *toolbarItemLabel = nil;
  if (itemIdentifier == kDEToolbarItemDevicePicker) {
    NSPopUpButton *button = [[NSPopUpButton alloc] initWithFrame:toolbarButtonFrame(DENewToolbarDevicePickerButtonWidth)
                                                       pullsDown:NO];
    button.bordered = YES;
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.toolTip = NSLocalizedString(@"Pick Device", nil);
    toolbarItemView = button;
    toolbarItemLabel = NSLocalizedString(@"Device", nil);
    _editorInterface.devicePickerController.devicePickerButton = button;
  } else if (itemIdentifier == kDEToolbarItemDeviceUSB) {
    const BOOL hasValidDestination = [_editorInterface.shareController hasValidDestination];
    NSImage *const image =
      [self.class bundleImageNamed:hasValidDestination ? @"toolbar_export_live_badge" : @"toolbar_export"];
    [image setTemplate:YES];
    NSButton *button = [[NSButton alloc] initWithFrame:toolbarButtonFrame(DENewToolbarDefaultButtonWidth)];
    button.image = image;
    button.imageScaling = NSImageScaleNone;
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.target = _editorInterface;
    button.action = @selector(editorToolbarExportToDeviceClicked:);
    toolbarItemView = button;

    if (hasValidDestination) {
      [_editorInterface.shareController addLiveBadgeToBaseView:toolbarItemView];
    }

    toolbarItemLabel = NSLocalizedString(@"Origami Live", nil);
  } else if (itemIdentifier == kDEToolbarItemShare) {
    NSButton *button = [[NSButton alloc] initWithFrame:toolbarButtonFrame(DENewToolbarDefaultButtonWidth)];
    NSImage *image = [self.class bundleImageNamed:@"toolbar_share"];
    [image setTemplate:YES];
    button.image = image;
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.target = _editorInterface;
    button.action = @selector(editorToolbarNativeShareClicked:);
    [button sendActionOn:NSEventMaskLeftMouseDown]; // NSShareServicePicker wants mouse down
    toolbarItemView = button;
    toolbarItemLabel = NSLocalizedString(@"Share", nil);
  } else if (itemIdentifier == kDEToolbarItemHelp) {
    NSPopUpButton *button;
    CGFloat buttonWidth = DENewToolbarDefaultButtonWidth + 6;
    button = [[NSPopUpButton alloc] initWithFrame:toolbarButtonFrame(buttonWidth) pullsDown:YES];
    NSMenu *menu = [NSMenu new];
    NSMenuItem *icon = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
    NSImage *image = [self.class bundleImageNamed:@"toolbar_help"];
    [image setTemplate:YES];
    icon.image = image;
    [menu addItem:icon];
    [menu addItem:[self menuItemWithTitle:NSLocalizedString(@"Documentation", nil)
                        representedObject:nil
                                   target:NSApp.delegate
                                   action:@selector(showHelp:)
                            keyEquivalent:@""]];
    id<DEHelpLinksProvider> const helpLinksProvider = DEHelpLinks.provider;
    NSURL *const supportGroupURL = helpLinksProvider.supportGroupURL ?: [NSURL supportGroupURL];
    [menu addItem:[self menuItemWithTitle:NSLocalizedString(@"Support Group", nil)
                        representedObject:supportGroupURL
                                   target:self
                                   action:@selector(linkClicked:)
                            keyEquivalent:@""]];
    for (DEHelpLink *const link in helpLinksProvider.helpMenuLinks) {
      [menu addItem:[self menuItemWithTitle:link.title
                          representedObject:link.URL
                                     target:self
                                     action:@selector(linkClicked:)
                              keyEquivalent:@""]];
    }
    button.menu = menu;
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.target = NSApp.delegate;
    button.action = @selector(showHelp:);
    toolbarItemView = button;
    toolbarItemLabel = NSLocalizedString(@"Docs", nil);
  } else if (itemIdentifier == kDEToolbarItemCanvasPatchGraphSplitControl) {
    NSSegmentedControl *segmentedControl =
      [[NSSegmentedControl alloc] initWithFrame:toolbarButtonFrame(DENewToolbarSegmentedButtonWidth)];
    segmentedControl.segmentCount = 3;
    segmentedControl.target = _editorInterface;
    segmentedControl.action = @selector(editorSplitStateControlChanged:);

    // Canvas only segment
    [segmentedControl setToolTip:NSLocalizedString(@"Show Canvas Only", nil) forSegment:DEEditorSplitStateCanvasOnly];
    [segmentedControl setImage:[self.class bundleImageNamed:@"toolbar_canvas"] forSegment:DEEditorSplitStateCanvasOnly];
    [[segmentedControl imageForSegment:DEEditorSplitStateCanvasOnly] setTemplate:YES];

    // Patch graph only segment
    [segmentedControl setToolTip:NSLocalizedString(@"Show Patch Graph", nil)
                      forSegment:DEEditorSplitStatePatchGraphOnly];
    [segmentedControl setImage:[self.class bundleImageNamed:@"toolbar_graph"]
                    forSegment:DEEditorSplitStatePatchGraphOnly];
    [[segmentedControl imageForSegment:DEEditorSplitStatePatchGraphOnly] setTemplate:YES];

    // Split segment
    [segmentedControl setToolTip:NSLocalizedString(@"Show Canvas and Patch Graph", nil)
                      forSegment:DEEditorSplitStateMixed];
    [segmentedControl setImage:[self.class bundleImageNamed:@"toolbar_split"] forSegment:DEEditorSplitStateMixed];
    [[segmentedControl imageForSegment:DEEditorSplitStateMixed] setTemplate:YES];

    _editorSplitStateControl = segmentedControl;
    toolbarItemView = segmentedControl;
    toolbarItemLabel = NSLocalizedString(@"Canvas", nil);
  } else if (itemIdentifier == kDEToolbarItemToggleViewer) {
    NSButton *button = [[NSButton alloc] initWithFrame:toolbarButtonFrame(DENewToolbarSmallButtonWidth)];
    NSImage *image = [self.class bundleImageNamed:@"ToolbarViewer"];
    [image setTemplate:YES];
    button.image = image;
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.target = _editorInterface;
    button.action = @selector(toggleViewerWindow:);
    button.toolTip = NSLocalizedString(@"Toggle Viewer", nil);
    toolbarItemView = button;
    toolbarItemLabel = NSLocalizedString(@"Viewer", nil);
  } else if ([itemIdentifier isEqualToString:kDEToolbarItemDesignChat]) {
    NSButton *button = [[NSButton alloc] initWithFrame:toolbarButtonFrame(DENewToolbarSmallButtonWidth)];
    button.image = [NSImage imageWithSystemSymbolName:@"bubble.left.and.bubble.right"
                             accessibilityDescription:NSLocalizedString(@"Design Chat", nil)];
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.target = _editorInterface;
    button.action = @selector(toggleDesignChat:);
    button.toolTip = NSLocalizedString(@"Toggle Design Chat", nil);
    toolbarItemView = button;
    toolbarItemLabel = NSLocalizedString(@"Design Chat", nil);
  } else if (itemIdentifier == kDEToolbarItemLogin) {
    toolbarItemView = [_loginToolbarButton buttonWithHeight:DEToolbarButtonHeight];
    toolbarItemLabel = NSLocalizedString(@"Account", nil);
  } else if (itemIdentifier == kDEToolbarItemInsertion) {
    NSPopUpButton *button = [[NSPopUpButton alloc] initWithFrame:toolbarButtonFrame(DEToolbarDefaultButtonWidth)
                                                       pullsDown:YES];
    button.bezelStyle = NSBezelStyleTexturedRounded;
    button.bordered = NO;
    button.menu = _insertionMenuController.menu;
    toolbarItemView = button;
    toolbarItemLabel = NSLocalizedString(@"Insert", nil);
  } else if (itemIdentifier == kDEToolbarItemFixedSpacer) {
    toolbarItemView =
      [[DEView alloc] initWithFrame:(CGRect) {{0, 0}, {DEToolbarInterButtonSpacing * 2.0, DEToolbarButtonHeight}}];
  }

  NSToolbarItem *toolbarItem;
  if (toolbarItemView) {
    toolbarItem = [[NSToolbarItem alloc] initWithItemIdentifier:itemIdentifier];
    toolbarItem.view = toolbarItemView;
    toolbarItem.label = toolbarItemLabel;
    if (itemIdentifier == kDEToolbarItemInsertion) {
      [toolbarItem setNavigational:YES];
    } else if (itemIdentifier == kDEToolbarItemFixedSpacer) {
      // On macOS Tahoe some buttons can be auto grouped and show over glass
      // We don't ever want this for spacers, so make sure we flag tha here.
      toolbarItem.bordered = NO;
    }
  }

  if (itemIdentifier == kDEToolbarItemDeviceUSB) {
    _editorInterface.shareController.exportToolbarItem = toolbarItem;
  } else if (itemIdentifier == kDEToolbarItemToggleViewer) {
    _editorInterface.floatingViewerController.toolbarMenuItem = toolbarItem;
  }
  return toolbarItem;
}

static CGRect toolbarButtonFrame(CGFloat width)
{
  return CGRectMake(0, 0, width, DEToolbarButtonHeight);
}

- (void)updateToolbarItemLabel:(NSString *)identifier label:(NSString *)label
{
  for (NSToolbarItem *item in _toolbar.items) {
    if (item.itemIdentifier == identifier) {
      item.label = label;
      break;
    }
  }
}

#pragma mark - DESplitViewControllerObserver

- (void)splitViewController:(DESplitViewController *)controller
             dividerAtIndex:(NSUInteger)index
            updatedPosition:(CGFloat)position
{
  if (controller == _editorInterface.canvasPatchSplitViewController) {
    const BOOL canvasShowing =
      ![_editorInterface.canvasPatchSplitViewController itemWithIdentifier:DECanvasController.splitViewItemIdentifier]
         .isCollapsed;
    const BOOL patchGraphShowing = ![_editorInterface.canvasPatchSplitViewController
                                      itemWithIdentifier:DEPatchEditorViewController.splitViewItemIdentifier]
                                      .isCollapsed;

    NSString *splitViewControllerLabel;
    if (canvasShowing && patchGraphShowing) {
      self.editorSplitState = DEEditorSplitStateMixed;
      splitViewControllerLabel = NSLocalizedString(@"Split View", nil);
    } else if (canvasShowing) {
      self.editorSplitState = DEEditorSplitStateCanvasOnly;
      splitViewControllerLabel = NSLocalizedString(@"Canvas View", nil);
    } else {
      self.editorSplitState = DEEditorSplitStatePatchGraphOnly;
      splitViewControllerLabel = NSLocalizedString(@"Patch Editor View", nil);
    }
    [self updateToolbarItemLabel:kDEToolbarItemCanvasPatchGraphSplitControl label:splitViewControllerLabel];
  }
}

- (NSMenuItem *)menuItemWithTitle:(NSString *)title
                representedObject:(id)representedObject
                           target:(id)target
                           action:(SEL)action
                    keyEquivalent:(NSString *)key
{
  NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
  item.representedObject = representedObject;
  item.target = target;
  return item;
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar
{
  NSMutableArray<NSString *> *items = [NSMutableArray new];
  [items addObjectsFromArray:[self toolbarLeftItems]];
  [items addObjectsFromArray:[self toolbarCenterItems]];
  [items addObjectsFromArray:[self toolbarRightItems]];
  if (@available(macOS 14.0, *)) {
    [items addObject:NSToolbarInspectorTrackingSeparatorItemIdentifier];
    [items addObject:NSToolbarFlexibleSpaceItemIdentifier];
    [items addObject:NSToolbarToggleInspectorItemIdentifier];
  }
  return [items copy];
}

- (NSArray<NSString *> *)toolbarLeftItems
{
  return @[
    kDEToolbarItemInsertion, // this one appears as a navigational item to the left of window title
  ];
}

- (NSArray<NSString *> *)toolbarCenterItems
{
  NSMutableArray *const items = [NSMutableArray new];
  [items addObject:kDEToolbarItemCanvasPatchGraphSplitControl];
  [items addObject:kDEToolbarItemDevicePicker];
  [items addObject:kDEToolbarItemToggleViewer];
  [items addObject:kDEToolbarItemDeviceUSB];

  [items addObject:NSToolbarFlexibleSpaceItemIdentifier];
  return [items copy];
}

- (NSArray<NSString *> *)toolbarRightItems
{
  NSMutableArray *const items = [NSMutableArray arrayWithArray:@[ kDEToolbarItemDesignChat, kDEToolbarItemShare ]];
  [items addObject:kDEToolbarItemHelp];
  if (_loginToolbarButton) {
    [items addObject:kDEToolbarItemLogin];
  }

  return [items copy];
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar
{
  return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (void)linkClicked:(NSMenuItem *)sender
{
  if ([sender.representedObject isKindOfClass:[NSURL class]] && [sender.representedObject URLHostIsAllowlisted]) {
    [[NSWorkspace sharedWorkspace] openURL:sender.representedObject];
  }
}

#pragma mark - DEEditorObserver

- (void)editor:(DEEditor *)editor
   didUpdateState:(DEEditorState *)editorState
             from:(DEEditorState *)oldEditorState
  compositionDiff:(nullable DECompositionDiff *)compositionDiff
{
  _insertionMenuController.focus = editorState.focus;

  if (editorState.currentContainerID != oldEditorState.currentContainerID) {
    // Patch Graph toggle is enabled if the current container is a layer or is the root, as either of them can
    // show the patch graph and canvas. If a non-layer non-root patch, then only the patch graph is visible.
    _editorSplitStateControl.enabled = editor.currentContainer.type == DEPatchTypeLayer ||
      [editor.modelController.composition isRoot:editor.currentContainerID];
  }
}

#pragma mark - DECanvasDrawingToolObserver

- (void)canvasDrawingToolDidChangeFrom:(DECanvasDrawingToolbarItem *)oldTool to:(DECanvasDrawingToolbarItem *)newTool
{
  _insertionMenuController.selectedTool = newTool;
}

- (void)reloadHelpToolbarItem
{
  [self _reloadToolbarItem:kDEToolbarItemHelp];
}

- (void)_reloadToolbarItem:(NSString *const)toolbarItem
{
  const auto indexOfItem = [_toolbar.items
    indexOfObjectPassingTest:^BOOL(__kindof NSToolbarItem *_Nonnull obj, NSUInteger idx, BOOL *_Nonnull stop) {
      return [obj.itemIdentifier isEqualToString:toolbarItem];
    }];
  if (indexOfItem != NSNotFound) {
    [_toolbar removeItemAtIndex:indexOfItem];
    [_toolbar insertItemWithItemIdentifier:toolbarItem atIndex:indexOfItem];
  }
}

#pragma mark - DELoginToolbarButtonDelegate

- (void)loginToolbarButtonShouldReload:(id<DELoginToolbarButton>)loginToolbarButton
{
  dispatch_async(dispatch_get_main_queue(), ^{
    [self _reloadToolbarItem:kDEToolbarItemLogin];
  });
}

#pragma mark - Getters / Setters

- (DEEditorSplitState)editorSplitState
{
  return (DEEditorSplitState)_editorSplitStateControl.selectedSegment;
}

- (void)setEditorSplitState:(DEEditorSplitState)editorSplitState
{
  DSetterReturnIfSameValue(editorSplitState, self.editorSplitState);
  _editorSplitStateControl.selectedSegment = (NSInteger)editorSplitState;
}

@end
