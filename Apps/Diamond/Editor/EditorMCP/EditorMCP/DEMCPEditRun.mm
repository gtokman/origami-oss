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

#import "DEMCPEditRun.h"

#include <cmath>

#import <EditorLib/DEEditor.h>
#import <EditorLib/DEEditorControllerInterface.h>
#import <EditorLib/DEModelController.h>
#import <EditorLib/DEPatchViewLayout.h>
#import <EditorLib/DEStyle.h>
#import <EditorMCP/DEMCPDocumentComponent.h>
#import <EditorMCP/DEMCPInstanceTarget.h>
#import <EditorMCP/DEMCPPatchLocation.h>
#import <EditorModel/DEInsertionModel.h>
#import <EditorUtils/DEPatchLayoutCoordinator.h>
#import <EditorUtils/DEUndoManager.h>
#import <Model/DECompactIdentifierRegistry.h>
#import <Model/DEComposition.h>
#import <Model/DEPatchEditorData.h>
#import <Model/DEPatchEditorData+Mutations.h>
#import <Model/DEPatchEditorData+Utils.h>
#import <Model/DEPatchGraph.h>
#import <Model/DEPatchModel.h>
#import <Model/DEPatchModel+Classifications.h>
#import <Model/DEPatchModel+Mutations.h>
#import <Model/DEPatchModel+Search.h>
#import <Model/DEResourceInfo.h>
#import <Model/DEValue.h>
#import <Model/DEValue+ResourceUtils.h>
#import <Model/NSNumber+DEIdentifier.h>
#import <Utils/DESafeAccess.h>
#import <Utils/NSArray+DAdditions.h>

NS_ASSUME_NONNULL_BEGIN

NSString *const DEMCPEditUndoGroup = @"DEMCPEdit";

static NSString *const kDEMCPRootContainerName = @"root";
static NSString *const kDEMCPNameContainerKey = @"container";
static NSString *const kDEMCPNameIdentifierKey = @"identifier";

@implementation DEMCPEditRun {
  NSMutableSet<NSNumber *> *_explicitPositions;
  /// `as` name → `{ container, identifier }`.
  NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *_names;
  NSMutableDictionary<NSNumber *, NSString *> *_changedSourcePatches;
  /// `as` name → resource, for the resources this call adds.
  NSMutableDictionary<NSString *, DEResourceInfo *> *_resourcesByName;
  /// The opaques of named resources no change has used yet.
  NSMutableSet<NSNumber *> *_pendingResources;
  NSMutableDictionary<NSString *, NSString *> *_componentPrototypes;
  NSMutableOrderedSet<NSString *> *_notes;
}

- (instancetype)initWithModelController:(DEModelController *)modelController
                        canvasInspector:(nullable DERendererInspector *)canvasInspector
{
  self = [super init];
  if (self) {
    _modelController = modelController;
    _canvasInspector = canvasInspector
      ?: DESafeCastToProtocol(modelController.editor.delegate, DEEditorControllerInterface).rendererInspector;
    _names = [NSMutableDictionary dictionary];
    _changedSourcePatches = [NSMutableDictionary dictionary];
    _resourcesByName = [NSMutableDictionary dictionary];
    _pendingResources = [NSMutableSet set];
    _componentPrototypes = [NSMutableDictionary dictionary];
    _resolvedResources = @{};
    _resolvedResourceValues = @{};
  }
  return self;
}

#pragma mark - Resources

- (void)setResource:(DEResourceInfo *)resource forName:(NSString *)name
{
  _resourcesByName[name] = resource;
  [_pendingResources addObject:@(resource.opaque)];
}

- (NSDictionary<NSString *, DEValue *> *)resourceValuesByName
{
  NSMutableDictionary<NSString *, DEValue *> *const values = [NSMutableDictionary dictionary];
  [_resourcesByName enumerateKeysAndObjectsUsingBlock:^(NSString *name, DEResourceInfo *resource, BOOL *stop) {
    values[name] = self->_resolvedResourceValues[@(resource.opaque)];
  }];
  return values;
}

- (NSArray<NSString *> *)unusedResourceNames
{
  return [[_resourcesByName.allKeys filter:^BOOL(NSString *name) {
    return [self->_pendingResources containsObject:@(self->_resourcesByName[name].opaque)];
  }] sortedArrayUsingSelector:@selector(compare:)];
}

/// The change, carrying the named resources its values use that are not in the document yet.
- (DEInsertionModel *)_insertionModelAttachingPendingResources:(DEInsertionModel *)insertionModel
{
  if (_pendingResources.count == 0) {
    return insertionModel;
  }
  NSMutableSet<NSNumber *> *const used = [NSMutableSet set];
  for (DEValue *value in insertionModel.values.allValues) {
    [used unionSet:value.possibleResourceIDs];
  }
  [used intersectSet:_pendingResources];
  NSSet<NSNumber *> *const attached = [(insertionModel.resources ?: @[]) mapToSet:^id(DEResourceInfo *resource) {
    return @(resource.opaque);
  }];
  NSArray<DEResourceInfo *> *const toAttach = [_resourcesByName.allValues filter:^BOOL(DEResourceInfo *resource) {
    return [used containsObject:@(resource.opaque)] && ![attached containsObject:@(resource.opaque)];
  }];
  return toAttach.count > 0
    ? [insertionModel
        insertionModelWithResources:[(insertionModel.resources ?: @[]) arrayByAddingObjectsFromArray:toAttach]]
    : insertionModel;
}

- (BOOL)isContainerOnScreen:(DEPatchContainer *)container
{
  DEPatchContainer *const shown = _modelController.editor.currentContainer;
  return shown != nil && shown.identifier == container.identifier;
}

- (NSArray<NSString *> *)notes
{
  return _notes.array ?: @[];
}

- (void)addNote:(NSString *)note
{
  _notes = _notes ?: [NSMutableOrderedSet orderedSet];
  [_notes addObject:note];
}

- (void)setComponentPrototype:(NSString *)prototype forName:(NSString *)name
{
  _componentPrototypes[name] = prototype;
}

- (NSDictionary<NSString *, NSString *> *)createdComponents
{
  return [_componentPrototypes copy];
}

- (DEMCPEditResult<DEPatchContainer *> *)containerNamed:(NSString *)containerName
{
  NSString *name = containerName;
  if ([containerName hasPrefix:@"$"]) {
    NSString *const prototype = _componentPrototypes[[containerName substringFromIndex:1]];
    if (!prototype) {
      return [DEMCPEditResult
        resultWithErrorMessage:[NSString
                                 stringWithFormat:@"%@ names no component this call created (createComponent's `as`).",
                                                  containerName]];
    }
    name = prototype;
  }
  DEComposition *const composition = _modelController.composition;
  if ([name isEqualToString:kDEMCPRootContainerName]) {
    return [DEMCPEditResult resultWithValue:composition.root];
  }
  DEMCPDocumentComponent *const component = [DEMCPDocumentComponent componentWithPrototype:name
                                                                               composition:composition];
  if (!component) {
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString stringWithFormat:@"Unknown container: %@. Use \"root\" or a component "
                                                        @"prototype from list_components.",
                                                        name]];
  }
  if (component.external) {
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString stringWithFormat:@"%@ is an external component, which cannot be "
                                                        @"edited.",
                                                        name]];
  }
  return [DEMCPEditResult resultWithValue:component.component];
}

- (DEMCPEditResult<DEPatchInstance *> *)patchForReference:(id)reference inContainer:(DEPatchContainer *)container
{
  NSString *const string = DESafeString(reference);
  if (string.length == 0) {
    return [DEMCPEditResult
      resultWithErrorMessage:@"Expected an id as read shows it, or $name for something this call created."];
  }
  if ([string hasPrefix:@"$"]) {
    NSString *const name = [string substringFromIndex:1];
    NSDictionary<NSString *, id> *const named = _names[name];
    if (!named) {
      return [DEMCPEditResult
        resultWithErrorMessage:[NSString stringWithFormat:@"No operation before this one created %@ (with "
                                                          @"\"as\": \"%@\").",
                                                          string,
                                                          name]];
    }
    if (![named[kDEMCPNameContainerKey] isEqualToString:DEMCPContainerKey(container)]) {
      return [DEMCPEditResult resultWithErrorMessage:[NSString stringWithFormat:@"%@ is in %@, not %@.",
                                                                                string,
                                                                                named[kDEMCPNameContainerKey],
                                                                                DEMCPContainerKey(container)]];
    }
    DEPatchInstance *const patch =
      [container findPatchWithIdentifier:DESafeNumber(named[kDEMCPNameIdentifierKey]).deIdentifierValue];
    return patch ? [DEMCPEditResult resultWithValue:patch]
                 : [DEMCPEditResult resultWithErrorMessage:[NSString stringWithFormat:@"%@ is no longer in %@.",
                                                                                      string,
                                                                                      DEMCPContainerKey(container)]];
  }
  DEPatchInstance *const patch = DEMCPPatchForShortID(string, container, _modelController);
  return patch ? [DEMCPEditResult resultWithValue:patch]
               : [DEMCPEditResult resultWithErrorMessage:[NSString stringWithFormat:@"No patch or layer %@ in %@.",
                                                                                    string,
                                                                                    DEMCPContainerKey(container)]];
}

- (DEInsertionModel *)insertionModelForContainer:(DEPatchContainer *)container
{
  return [DEInsertionModel modelWithPatch:container];
}

- (nullable NSString *)insert:(DEInsertionModel *)insertionModel
{
  DEEditor *const editor = _modelController.editor;
  if (!editor) {
    return @"The document has no editor open.";
  }
  if (![editor canEditModelInCurrentContainer]) {
    return @"Origami is showing an external component, and nothing can be edited while it is: ask the user to leave it, or "
           @"call show for the root, then try again.";
  }
  if (!_openedUndoGroup) {
    // Opened on the first change, so a call that changes nothing leaves the user's undo stack as it was.
    [_modelController.undoManager beginUndoGroupingWithIdentifier:DEMCPEditUndoGroup];
    _openedUndoGroup = YES;
  }
  insertionModel = [self _insertionModelAttachingPendingResources:insertionModel];
  NSError *error = nil;
  if (![editor insertInsertionModel:insertionModel priorityRenderer:nil error:&error]) {
    return error.localizedFailureReason ?: error.localizedDescription ?: @"Origami refused the change.";
  }
  _insertionCount += 1;
  for (DEResourceInfo *resource in insertionModel.resources ?: @[]) {
    [_pendingResources removeObject:@(resource.opaque)];
  }
  return nil;
}

- (nullable NSString *)insertLayingOutNewPatches:(DEInsertionModel *)insertionModel since:(DEPatchContainer *)container
{
  DEPatchContainer *const updated = insertionModel.patch;
  NSDictionary<NSNumber *, DEPatchInstance *> *const laidOut =
    [[updated.patchGraph.patches filter:^BOOL(DEPatchInstance *patch) {
      return !patch.editorData.hidden && [container.patchGraph findPatchWithIdentifier:patch.identifier] == nil;
    }] indexBy:^id<NSCopying>(DEPatchInstance *patch) {
      return @(patch.identifier);
    }];
  NSMutableDictionary<NSNumber *, DEPatchInstance *> *const updates = [NSMutableDictionary dictionary];
  [laidOut enumerateKeysAndObjectsUsingBlock:^(NSNumber *identifier, DEPatchInstance *patch, BOOL *stop) {
    updates[identifier] =
      [patch modelByApplyingEditorData:[(patch.editorData ?: [DEPatchEditorData emptyRootEditorData])
                                         withNeedsAutoLayout:!self.autoPlaceNewNodes]];
  }];
  return [self insert:updates.count > 0 ? [insertionModel insertionModelWithPatch:[updated modelWithUpdates:updates]]
                                        : insertionModel];
}

- (void)preservePositionOfPatch:(DEIdentifier)patch
{
  if (self.autoPlaceNewNodes) {
    _explicitPositions = _explicitPositions ?: [NSMutableSet set];
    [_explicitPositions addObject:@(patch)];
  }
}

- (CGPoint)placementAnchorForContainer:(DEPatchContainer *)container
{
  id<DEPatchLayoutCoordinator> const layout =
    [self isContainerOnScreen:container] ? _modelController.editor.patchLayoutCoordinator : nil;
  if (layout) {
    const CGPoint center = layout.centerInsertionPoint;
    if (std::isfinite(center.x) && std::isfinite(center.y) && std::abs(center.x) <= 1e9 && std::abs(center.y) <= 1e9) {
      return center;
    }
  }
  for (DEPatchInstance *patch in container.patchGraph.patches) {
    if (!patch.isLayer && patch.editorData && !patch.editorData.hidden) {
      return patch.editorData.position;
    }
  }
  return CGPointZero;
}

- (nullable NSString *)placeNewNodesInContainer:(DEPatchContainer *)container
                                          since:(DEPatchContainer *)before
                                         anchor:(CGPoint)anchor
{
  constexpr NSUInteger columns = 3;
  constexpr CGFloat columnGap = 4;
  constexpr CGFloat rowGap = 2;
  DIdentifierDictionary<DEPatchViewLayout *> *const layouts = [_modelController patchLayoutsForContainer:container];
  NSMutableArray<NSValue *> *const occupied = [NSMutableArray array];
  NSMutableArray<DEPatchInstance *> *const unplaced = [NSMutableArray array];
  CGRect existingBounds = CGRectNull;
  for (DEPatchInstance *patch in container.patchGraph.patches) {
    DEPatchViewLayout *const layout = layouts[patch.identifier];
    const BOOL existing = [before.patchGraph findPatchWithIdentifier:patch.identifier] != nil;
    if (existing || [_explicitPositions containsObject:@(patch.identifier)]) {
      if (layout && !CGRectIsEmpty(layout.frame)) {
        const CGRect frame = layout.frame;
        const CGRect gridFrame = CGRectMake(frame.origin.x / DEGraphGrid.width,
                                            frame.origin.y / DEGraphGrid.height,
                                            frame.size.width / DEGraphGrid.width,
                                            frame.size.height / DEGraphGrid.height);
        [occupied addObject:[NSValue valueWithRect:gridFrame]];
        if (existing) {
          existingBounds = CGRectUnion(existingBounds, gridFrame);
        }
      }
    } else if (layout || patch.isLayer) {
      [unplaced addObject:patch];
    }
  }
  const BOOL hasExistingGraph = !CGRectIsNull(existingBounds);
  CGFloat y = hasExistingGraph ? std::ceil(CGRectGetMaxY(existingBounds)) + rowGap : std::ceil(anchor.y);
  const CGFloat startX = hasExistingGraph ? std::floor(CGRectGetMinX(existingBounds)) : std::floor(anchor.x) - 12;
  NSMutableDictionary<NSNumber *, DEPatchInstance *> *const updates = [NSMutableDictionary dictionary];
  for (NSUInteger start = 0; start < unplaced.count; start += columns) {
    const NSUInteger count = MIN(columns, unplaced.count - start);
    CGRect frames[columns];
    CGFloat x = startX;
    CGFloat rowHeight = 0;
    for (NSUInteger column = 0; column < count; column++) {
      DEPatchViewLayout *const layout = layouts[unplaced[start + column].identifier];
      const CGSize size = layout ? layout.frame.size : CGSizeZero;
      frames[column] = CGRectMake(
        x, 0, MAX(1, std::ceil(size.width / DEGraphGrid.width)), MAX(1, std::ceil(size.height / DEGraphGrid.height)));
      x = CGRectGetMaxX(frames[column]) + columnGap;
      rowHeight = MAX(rowHeight, frames[column].size.height);
    }
    const CGFloat rowWidth = x - columnGap - startX;
    BOOL moved;
    do {
      moved = NO;
      for (NSValue *value in occupied) {
        const CGRect obstacle = value.rectValue;
        const CGFloat belowObstacle = std::ceil(CGRectGetMaxY(obstacle)) + rowGap;
        if (belowObstacle > y &&
            CGRectIntersectsRect(CGRectInset(CGRectMake(startX, y, rowWidth, rowHeight), -columnGap, -rowGap),
                                 obstacle)) {
          y = belowObstacle;
          moved = YES;
        }
      }
    } while (moved);
    for (NSUInteger column = 0; column < count; column++) {
      DEPatchInstance *const patch = unplaced[start + column];
      const CGPoint position = CGPointMake(frames[column].origin.x, y);
      DEPatchEditorData *const data =
        [[(patch.editorData ?: [DEPatchEditorData emptyRootEditorData]) withPosition:position] withNeedsAutoLayout:NO];
      updates[@(patch.identifier)] = [patch modelByApplyingEditorData:data];
    }
    y += rowHeight + rowGap;
  }
  return updates.count ? [self insert:[self insertionModelForContainer:[container modelWithUpdates:updates]]] : nil;
}

- (void)revealNewNodesInContainer:(DEPatchContainer *)container since:(DEPatchContainer *)before
{
  id<DEPatchLayoutCoordinator> const layout =
    [self isContainerOnScreen:container] ? _modelController.editor.patchLayoutCoordinator : nil;
  if (![layout respondsToSelector:@selector(revealPatches:)]) {
    return;
  }
  NSMutableArray<NSNumber *> *const patches = [NSMutableArray array];
  for (DEPatchInstance *patch in container.patchGraph.patches) {
    if (!patch.isLayer && !patch.editorData.hidden && ![before.patchGraph findPatchWithIdentifier:patch.identifier]) {
      [patches addObject:@(patch.identifier)];
    }
  }
  if (patches.count) {
    [layout revealPatches:patches];
  }
}

- (NSDictionary<NSNumber *, DEValue *> *)staticValuesOfContainer:(DEPatchContainer *)container
{
  return [_modelController staticPortValuesForContainer:container];
}

- (void)setPatch:(DEIdentifier)patch inContainer:(DEPatchContainer *)container forName:(NSString *)name
{
  _names[name] = @{kDEMCPNameContainerKey : DEMCPContainerKey(container), kDEMCPNameIdentifierKey : @(patch)};
}

- (void)noteChangedSourceOfPatch:(DEIdentifier)patch inContainer:(DEPatchContainer *)container
{
  _changedSourcePatches[@(patch)] = DEMCPContainerKey(container);
}

- (NSDictionary<NSNumber *, NSString *> *)changedSourcePatches
{
  return [_changedSourcePatches copy];
}

- (NSDictionary<NSString *, NSString *> *)createdNames
{
  NSMutableDictionary<NSString *, NSString *> *const created = [NSMutableDictionary dictionary];
  [_names enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSDictionary<NSString *, id> *named, BOOL *stop) {
    DEPatchContainer *const container = [self containerNamed:DESafeString(named[kDEMCPNameContainerKey]) ?: @""].value;
    NSString *const shortID = container
      ? [[self.modelController compactIdentifierRegistryForContainer:container]
          compactStringForIdentifier:DESafeNumber(named[kDEMCPNameIdentifierKey]).deIdentifierValue]
      : nil;
    if (shortID) {
      created[name] = shortID;
    }
  }];
  return created;
}

@end

NS_ASSUME_NONNULL_END
