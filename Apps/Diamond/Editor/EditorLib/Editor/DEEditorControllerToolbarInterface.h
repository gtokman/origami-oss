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

#import <Foundation/Foundation.h>

@class DECanvasController;
@class DEDevicePickerController;
@class DEFloatingViewerController;
@class DEPatchEditorViewController;
@class DEShareController;
@class DESplitViewController;
@protocol DEInsertionControllerInterface;

// This is passed to the main toolbar to allow items to call back into the Editor.
// This is a well defined prototcol and allows us to know exactly what actions our toolbar items will use
@protocol DEEditorControllerToolbarInterface <NSObject>

// Used to align toolbar items
- (DESplitViewController *)splitViewController;
- (DESplitViewController *)canvasPatchSplitViewController;

// Devices
- (DEDevicePickerController *)devicePickerController;
- (void)editorToolbarExportToDeviceClicked:(id)sender;

// Sharing
- (DEShareController *)shareController;
- (void)editorToolbarNativeShareClicked:(id)sender;
- (void)editorToolbarPixelcloudShareClicked:(id)sender;

// Layer Insertion
- (id<DEInsertionControllerInterface>)layerPickerController;

// Patch editor toggle
- (void)editorSplitStateControlChanged:(id)sender;
- (DEPatchEditorViewController *)patchEditorController;

- (DECanvasController *)canvasController;

- (void)toggleViewerWindow:(id)sender;
- (void)toggleDesignChat:(id)sender;
- (void)setBottomHUDExpanded:(BOOL)expanded;
@property (nonatomic, readonly, strong) DEFloatingViewerController *floatingViewerController;

@end
