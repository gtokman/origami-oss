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

#import <EditorMCP/DEMCPEditResult.h>
#import <Model/DEIdentifier.h>
#import <Utils/DDefines.h>

@class DEInsertionModel;
@class DEModelController;
@class DEPatchContainer;
@class DEPatchInstance;
@class DERendererInspector;
@class DEResourceInfo;
@class DEValue;

NS_ASSUME_NONNULL_BEGIN

/// The undo group a call's changes go in, one undo step for the user.
FOUNDATION_EXPORT NSString *const DEMCPEditUndoGroup;

/**
 One `edit` call while its operations run (`Docs/plans/OrigamiMCPWriteFormat.md`): resolves containers and the ids
 operations name (short ids as read shows them, or `$name` for what an earlier operation created with `as`), applies each
 change through the editor, and remembers the names operations give. Containers are read from the document when asked
 for, so each operation sees what the ones before it did. Main thread only.
 */
D_FINAL_CLASS
@interface DEMCPEditRun : NSObject

D_INIT_AND_NEW_UNAVAILABLE

/// `canvasInspector` measures what the canvas shows; nil takes it from the document's editor window.
- (instancetype)initWithModelController:(DEModelController *)modelController
                        canvasInspector:(nullable DERendererInspector *)canvasInspector NS_DESIGNATED_INITIALIZER;

@property (nonatomic, readonly, strong) DEModelController *modelController;

@property (nonatomic, assign) BOOL autoPlaceNewNodes;

/// The geometry of what the canvas shows (the container on screen), as the editor's Group measures it; nil without a canvas.
@property (nullable, nonatomic, readonly, strong) DERendererInspector *canvasInspector;

/// Whether `container` is the one the editor shows.
- (BOOL)isContainerOnScreen:(DEPatchContainer *)container;

/// The root (`"root"`) or a document component's main, by prototype or as `$name` for one this call created, as it is now.
/// External components cannot be edited.
- (DEMCPEditResult<DEPatchContainer *> *)containerNamed:(NSString *)name;

/// The patch or layer `reference` names in `container`: a short id, or `$name` for something this call created there.
- (DEMCPEditResult<DEPatchInstance *> *)patchForReference:(id)reference inContainer:(DEPatchContainer *)container;

/// An insertion model for changing `container` that leaves the user's selection alone.
- (DEInsertionModel *)insertionModelForContainer:(DEPatchContainer *)container;

/// Applies the change through the editor, one undo step inside the call's. A message when the editor refused it.
- (nullable NSString *)insert:(DEInsertionModel *)insertionModel;

/// Like insert:, and the patches the change adds to `container` (bindings, for one) get laid out by the patch editor.
- (nullable NSString *)insertLayingOutNewPatches:(DEInsertionModel *)insertionModel since:(DEPatchContainer *)container;

- (void)preservePositionOfPatch:(DEIdentifier)patch;
- (CGPoint)placementAnchorForContainer:(DEPatchContainer *)container;
- (nullable NSString *)placeNewNodesInContainer:(DEPatchContainer *)container
                                          since:(DEPatchContainer *)before
                                         anchor:(CGPoint)anchor;
- (void)revealNewNodesInContainer:(DEPatchContainer *)container since:(DEPatchContainer *)before;

/// The static values of the ports in `container`, as they are now.
- (NSDictionary<NSNumber *, DEValue *> *)staticValuesOfContainer:(DEPatchContainer *)container;

/// Remembers what an operation created, under the name its `as` gave.
- (void)setPatch:(DEIdentifier)patch inContainer:(DEPatchContainer *)container forName:(NSString *)name;

/// Remembers a component this call created, so later operations can name its main as their `"container": "$name"`.
- (void)setComponentPrototype:(NSString *)prototype forName:(NSString *)name;
/// Each `as` name of a created component and its prototype.
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *createdComponents;

#pragma mark - Resources

/// The files the call's `addResource` operations name, made into resources before the call runs, by path as given.
@property (nonatomic, copy) NSDictionary<NSString *, DEResourceInfo *> *resolvedResources;
/// The value each resolved resource takes on a port, by resource opaque.
@property (nonatomic, copy) NSDictionary<NSNumber *, DEValue *> *resolvedResourceValues;

/// Names a resource the call adds (`addResource`'s `as`), so values can use it as `{ "resource": "$name" }`. It enters the
/// document with the first change that uses it (insert: attaches it).
- (void)setResource:(DEResourceInfo *)resource forName:(NSString *)name;
/// The value each named resource takes on a port, by name.
@property (nonatomic, readonly, copy) NSDictionary<NSString *, DEValue *> *resourceValuesByName;
/// The names of resources no change used yet.
- (NSArray<NSString *> *)unusedResourceNames;

/// Remembers a patch whose source a `setSource` changed, so the call can report what it logs once it runs.
- (void)noteChangedSourceOfPatch:(DEIdentifier)patch inContainer:(DEPatchContainer *)container;

/// The patches whose source changed, identifier → container name.
@property (nonatomic, readonly, copy) NSDictionary<NSNumber *, NSString *> *changedSourcePatches;

/// Whether the call's undo group (DEMCPEditUndoGroup) was opened, which happens before its first change. The caller closes it.
@property (nonatomic, readonly, assign) BOOL openedUndoGroup;

/// How many changes were applied: a call that applied none has nothing to roll back.
@property (nonatomic, readonly, assign) NSUInteger insertionCount;

/// What the call did that the agent should know although it succeeded (the answer's `notes`).
@property (nonatomic, readonly, copy) NSArray<NSString *> *notes;

- (void)addNote:(NSString *)note;

/// Each `as` name and the short id read shows for what it names now.
- (NSDictionary<NSString *, NSString *> *)createdNames;

@end

NS_ASSUME_NONNULL_END
