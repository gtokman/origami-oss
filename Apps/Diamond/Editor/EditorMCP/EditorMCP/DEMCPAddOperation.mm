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

#import "DEMCPAddOperation.h"

#include <cmath>

#import <EditorLib/DEInsertionModel+Mutations.h>
#import <EditorLib/DEInsertionModel+Resources.h>
#import <EditorLib/DEModelController.h>
#import <EditorLib/DEModelController+JavaScriptSource.h>
#import <EditorLib/DEPatchLibrary.h>
#import <EditorLib/DEPatchLibraryMain.h>
#import <EditorMCP/DEMCPEditResult.h>
#import <EditorMCP/DEMCPEditRun.h>
#import <EditorMCP/DEMCPLayerPlacement.h>
#import <EditorMCP/DEMCPPatchLocation.h>
#import <EditorMCP/DEMCPSetSourceOperation.h>
#import <EditorMCP/DEMCPValueEncoder.h>
#import <EditorModel/DEInsertionModel.h>
#import <Model/DECommonPatches.h>
#import <Model/DELayer.h>
#import <Model/DELayerHierarchy.h>
#import <Model/DELibraryInstance.h>
#import <Model/DEPatchEditorData.h>
#import <Model/DEPatchEditorData+Mutations.h>
#import <Model/DEPatchEditorData+Utils.h>
#import <Model/DEPatchGraph.h>
#import <Model/DEPatchModel.h>
#import <Model/DEPatchModel+Mutations.h>
#import <Model/DEPatchModel+Search.h>
#import <Model/DEResourceInfo.h>
#import <Model/DETypeInfo.h>
#import <Model/DEValue.h>
#import <Utils/DESafeAccess.h>
#import <Utils/DEScriptTemplate.h>
#import <Utils/NSArray+DAdditions.h>

NS_ASSUME_NONNULL_BEGIN

/// The patch `after` has that `before` does not.
static DEPatchInstance *_Nullable _addedPatch(DEPatchContainer *before, DEPatchContainer *after)
{
  return [after.patchGraph.patches de_firstObjectPassingTest:^BOOL(DEPatchInstance *patch, NSUInteger idx, BOOL *stop) {
    return [before.patchGraph findPatchWithIdentifier:patch.identifier] == nil;
  }];
}

static DEPatchInstance *_positionedPatch(DEPatchInstance *patch, NSDictionary *_Nullable position, DEMCPEditRun *run)
{
  DEPatchEditorData *editorData = patch.editorData ?: [DEPatchEditorData emptyRootEditorData];
  if (position) {
    [run preservePositionOfPatch:patch.identifier];
    editorData = [editorData withPosition:CGPointMake([position[@"x"] doubleValue], [position[@"y"] doubleValue])];
  }
  return [patch modelByApplyingEditorData:[editorData withNeedsAutoLayout:position == nil && !run.autoPlaceNewNodes]];
}

@implementation DEMCPAddOperation

- (NSString *)name
{
  return @"add";
}

- (nullable NSString *)applyOperation:(NSDictionary<NSString *, id> *)operation
                          inContainer:(DEPatchContainer *)container
                                  run:(DEMCPEditRun *)run
{
  NSString *const requested = DESafeString(operation[@"prototype"]);
  if (requested.length == 0) {
    return @"add needs `prototype`, as describe lists it.";
  }
  if (operation[@"position"]) {
    NSDictionary *const point = DESafeDictionary(operation[@"position"]);
    NSNumber *const x = DESafeNumber(point[@"x"]);
    NSNumber *const y = DESafeNumber(point[@"y"]);
    if (!x || !y || !std::isfinite(x.doubleValue) || !std::isfinite(y.doubleValue)) {
      return @"`position` needs finite numeric x and y graph coordinates.";
    }
  }
  // `$<as>` is a component this call created.
  NSString *const prototype =
    [requested hasPrefix:@"$"] ? run.createdComponents[[requested substringFromIndex:1]] : requested;
  if (!prototype) {
    return [NSString stringWithFormat:@"%@ names no component this call created (createComponent's `as`).", requested];
  }
  DEModelController *const modelController = run.modelController;
  DEPatchLibrary *const patchLibrary = modelController.patchLibrary;
  DEMCPEditResult<DEPatchLibraryMain *> *const mainResult = [self _mainForOperation:operation
                                                                          prototype:prototype
                                                                                run:run];
  DEPatchLibraryMain *const main = mainResult.value;
  if (!main) {
    return mainResult.errorMessage;
  }
  DELibraryInstance libraryInstance = [main newUniqueInstance];
  DEPatchInstance *const instance = libraryInstance.instance;
  if (!instance) {
    return [NSString stringWithFormat:@"Origami could not make a %@.", prototype];
  }
  // As inserting from the picker: a component cannot go inside itself, or inside a component it holds.
  NSError *cycleError = nil;
  if (![modelController canInsertPatch:instance inContainer:container pasted:NO error:&cycleError]) {
    return [NSString stringWithFormat:@"%@ cannot go in %@: %@",
                                      instance.name ?: prototype,
                                      DEMCPContainerKey(container),
                                      cycleError.localizedDescription ?: @"it would contain itself."];
  }
  if (instance.type == DEPatchTypeLayer) {
    return [self _addLayer:libraryInstance operation:operation inContainer:container run:run];
  }
  if (operation[@"parent"] || operation[@"index"]) {
    return @"`parent` and `index` are for layers: patches have no place in the layer list.";
  }
  NSString *const source = DESafeString(operation[@"source"]);
  if (source && ![prototype isEqualToString:DEPatchPrototypeJavascript]) {
    return @"`source` is only for a JavaScript patch or a Shader layer.";
  }

  // The patch editor places patches marked for auto layout when it shows the container.
  DEInsertionModel *insertionModel = [run insertionModelForContainer:container];
  if ([prototype isEqualToString:DEPatchPrototypeJavascript]) {
    NSURL *const templateURL = [DEScriptTemplate scriptFileURL];
    NSString *const script = source
      ?: (templateURL ? [NSString stringWithContentsOfURL:templateURL encoding:NSUTF8StringEncoding error:nil] : nil);
    DEResourceInfo *const resource = script ? [run.modelController scriptResourceWithSource:script] : nil;
    if (!resource) {
      return @"Could not create the script file.";
    }
    NSString *scriptError = nil;
    insertionModel =
      [insertionModel addResourceAsJavascriptPatchWithResourceInfo:resource
                                                             value:[DEValue valueWithScriptForOpaque:resource.opaque]
                                                          position:CGPointZero
                                                      patchLibrary:patchLibrary
                                                        mainLookup:run.modelController.mainLookup
                                                    resourceSource:DEResourceSource::Template
                                                             error:&scriptError];
    if (!_addedPatch(container, insertionModel.patch)) {
      return
        [NSString stringWithFormat:@"The script cannot be used: %@", scriptError ?: @"it does not define a patch."];
    }
  } else {
    insertionModel = [insertionModel insertInstanceFromLibrary:libraryInstance
                                                    mainLookup:run.modelController.mainLookup];
  }
  DEPatchInstance *const added = _addedPatch(container, insertionModel.patch);
  if (!added) {
    return [NSString stringWithFormat:@"Origami did not add %@.", prototype];
  }
  DEPatchInstance *updated = _positionedPatch(added, operation[@"position"], run);
  if (NSString *const name = DESafeString(operation[@"name"])) {
    updated = [updated modelByChangingName:name];
  }
  insertionModel = [[insertionModel insertionModelWithPatch:[insertionModel.patch modelWithUpdate:updated]]
    insertionModelWithFocus:nil];

  if (NSString *const failure = [run insert:insertionModel]) {
    return failure;
  }
  if (NSString *const name = DESafeString(operation[@"as"])) {
    [run setPatch:added.identifier inContainer:container forName:name];
  }
  if ([prototype isEqualToString:DEPatchPrototypeJavascript]) {
    [run noteChangedSourceOfPatch:added.identifier inContainer:container];
  }
  return nil;
}

#pragma mark - Private

/// What `add` creates: one of the document's own components, as the picker lists them under Document Components, or a
/// patch library item, as the picker inserts it (describe's `defaultType`, so a new + is a Number +) or of `type`.
- (DEMCPEditResult<DEPatchLibraryMain *> *)_mainForOperation:(NSDictionary<NSString *, id> *)operation
                                                   prototype:(NSString *)prototype
                                                         run:(DEMCPEditRun *)run
{
  DEModelController *const modelController = run.modelController;
  if (DEComponentAndValues *const documentComponent =
        [modelController documentComponentAndValuesForPrototype:prototype]) {
    if (operation[@"type"]) {
      return [DEMCPEditResult resultWithErrorMessage:@"a component has the types its ports have: leave out `type`."];
    }
    if (operation[@"source"]) {
      return [DEMCPEditResult resultWithErrorMessage:@"`source` is only for a JavaScript patch or a Shader layer."];
    }
    return [DEMCPEditResult resultWithValue:[[DEPatchLibraryMain alloc] initWithDocumentComponent:documentComponent]];
  }
  DEPatchLibrary *const patchLibrary = modelController.patchLibrary;
  DEPatchLibraryMain *const pickerMain = [patchLibrary pickerMainForPrototype:prototype];
  if (!pickerMain.newUniqueInstance.instance) {
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString stringWithFormat:@"%@ is not in the patch library or the document's components. "
                                                        @"Call describe for the prototypes, or list_components.",
                                                        prototype]];
  }
  id const typeJSON = operation[@"type"];
  return typeJSON ? [self _mainForType:typeJSON prototype:prototype pickerMain:pickerMain library:patchLibrary]
                  : [DEMCPEditResult resultWithValue:pickerMain];
}

/// `type` picks the variant of that type, as the picker does when inserting from a port of that type
/// (`variantPatchForPrototype:withPortType:preferPortSubtype:`). Its names are describe's `variableTypes`.
- (DEMCPEditResult<DEPatchLibraryMain *> *)_mainForType:(id)json
                                              prototype:(NSString *)prototype
                                             pickerMain:(DEPatchLibraryMain *)pickerMain
                                                library:(DEPatchLibrary *)library
{
  NSString *const name = DESafeString(json);
  DEPatchInstance *const instance = pickerMain.newUniqueInstance.instance;
  if ([prototype isEqualToString:DEPatchPrototypeJavascript]) {
    return [DEMCPEditResult
      resultWithErrorMessage:@"a JavaScript patch takes its types from its script: add it without `type`, then "
                             @"setType."];
  }
  if (!instance || ![library canChangeTypeOfPatch:instance]) {
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString stringWithFormat:@"%@ has one type: leave out `type`.", prototype]];
  }
  NSArray<DETypeInfo *> *const types = [library supportedTypesForPatch:instance];
  DETypeInfo *const typeInfo = name
    ? [types de_firstObjectPassingTest:^BOOL(DETypeInfo *candidate, NSUInteger idx, BOOL *stop) {
        return [DEMCPTypeName(candidate) isEqualToString:name];
      }]
    : nil;
  if (!typeInfo) {
    NSArray<NSString *> *const names =
      [[NSOrderedSet orderedSetWithArray:[types map:^id _Nullable(DETypeInfo *candidate) {
                       return DEMCPTypeName(candidate);
                     }]] array];
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString stringWithFormat:@"`type` for %@ is one of %@ (describe's `variableTypes`), "
                                                        @"not %@.",
                                                        prototype,
                                                        [names componentsJoinedByString:@", "],
                                                        json]];
  }
  DEPatchLibraryMain *const main = [library variantPatchForPrototype:prototype
                                                        withPortType:typeInfo.type
                                                   preferPortSubtype:typeInfo.subtype];
  return main
    ? [DEMCPEditResult resultWithValue:main]
    : [DEMCPEditResult
        resultWithErrorMessage:[NSString stringWithFormat:@"Origami has no %@ %@ to add: add it without `type`, then "
                                                          @"setType.",
                                                          name,
                                                          prototype]];
}

/// At the placement the operation gives, as the picker inserts a layer as a child at an index.
- (nullable NSString *)_addLayer:(DELibraryInstance)libraryInstance
                       operation:(NSDictionary<NSString *, id> *)operation
                     inContainer:(DEPatchContainer *)container
                             run:(DEMCPEditRun *)run
{
  NSString *const source = DESafeString(operation[@"source"]);
  const BOOL isShader = [libraryInstance.instance.prototype isEqualToString:DEPatchPrototypeShaderLayer];
  if (operation[@"source"] && !isShader) {
    return @"`source` is only for a JavaScript patch or a Shader layer.";
  }
  DEMCPEditResult<DEMCPLayerPlacement *> *const placementResult = [DEMCPLayerPlacement placementForOperation:operation
                                                                                                 inContainer:container
                                                                                                         run:run];
  DEMCPLayerPlacement *const placement = placementResult.value;
  if (!placement) {
    return placementResult.errorMessage;
  }
  DELayer *const parent =
    placement.isTopLevel ? container.layerHierarchy.root : [container.layerHierarchy find:placement.parent];
  if (!parent) {
    return @"the parent is not in the layer list.";
  }
  if (NSString *const problem = [placement problemWithChildCount:parent.sublayers.count]) {
    return problem;
  }
  DEInsertionModel *insertionModel =
    [[run insertionModelForContainer:container] insertLayerInstanceFromLibrary:libraryInstance
                                                                     asChildOf:parent
                                                                       atIndex:placement.index
                                                                    mainLookup:run.modelController.mainLookup];
  DEPatchInstance *const added = _addedPatch(container, insertionModel.patch);
  if (!added) {
    return [NSString stringWithFormat:@"Origami did not add %@.", libraryInstance.instance.prototype];
  }
  DEPatchInstance *updated = operation[@"position"] ? _positionedPatch(added, operation[@"position"], run) : added;
  if (NSString *const name = DESafeString(operation[@"name"])) {
    updated = [updated modelByChangingName:name];
  }
  if (updated != added) {
    insertionModel = [insertionModel insertionModelWithPatch:[insertionModel.patch modelWithUpdate:updated]];
  }
  if (NSString *const failure = [run insert:[insertionModel insertionModelWithFocus:nil]]) {
    return failure;
  }
  if (NSString *const name = DESafeString(operation[@"as"])) {
    [run setPatch:added.identifier inContainer:container forName:name];
  }
  if (source) {
    // As setSource does on the new layer: a shader that does not compile fails the call.
    DEPatchContainer *const updated = [run containerNamed:DEMCPContainerKey(container)].value;
    DEPatchInstance *const layer = [updated findPatchWithIdentifier:added.identifier];
    if (!updated || !layer) {
      return @"the new Shader layer is no longer there.";
    }
    return [DEMCPSetSourceOperation setSource:source ofPatch:layer inContainer:updated run:run];
  }
  return nil;
}

@end

NS_ASSUME_NONNULL_END
