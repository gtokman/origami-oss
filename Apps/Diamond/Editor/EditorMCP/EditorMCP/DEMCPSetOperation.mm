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

#import "DEMCPSetOperation.h"

#include <cmath>

#import <EditorLib/DEEditorConnectionManager.h>
#import <EditorLib/DEEditorCreateBindingIntent.h>
#import <EditorLib/DEInsertionModel+Deleting.h>
#import <EditorLib/DEInsertionModel+Mutations.h>
#import <EditorLib/DEInsertionModel+WirelessMutations.h>
#import <EditorLib/DEModelController.h>
#import <EditorMCP/DEMCPContainerReader.h>
#import <EditorMCP/DEMCPEditRun.h>
#import <EditorMCP/DEMCPPatchLocation.h>
#import <EditorMCP/DEMCPValueDecoder.h>
#import <EditorMCP/DEMCPValueEncoder.h>
#import <EditorModel/DEInsertionModel.h>
#import <Model/DECascadingGlobalVariableState.h>
#import <Model/DEComposition.h>
#import <Model/DEComposition+GlobalVariables.h>
#import <Model/DEConnectionModel.h>
#import <Model/DEConnectionModel+Utils.h>
#import <Model/DEContainerGlobalVariableState.h>
#import <Model/DEPatchGraph.h>
#import <Model/DEPatchEditorData.h>
#import <Model/DEPatchEditorData+Mutations.h>
#import <Model/DEPatchEditorData+Utils.h>
#import <Model/DEPatchModel.h>
#import <Model/DEPatchModel+Classifications.h>
#import <Model/DEPatchModel+Mutations.h>
#import <Model/DEPatchModel+Search.h>
#import <Model/DEPortBindingModel.h>
#import <Model/DEPortBindingsState.h>
#import <Model/DEPortEditorData.h>
#import <Model/DEPortModel.h>
#import <Model/DETypeInfo.h>
#import <Model/DEValue.h>
#import <Model/DEWirelessBroadcastState.h>
#import <Model/DEWirelessReceiverOrigin+GlobalVariables.h>
#import <Utils/DESafeAccess.h>
#import <Utils/NSArray+DAdditions.h>

NS_ASSUME_NONNULL_BEGIN

/// The source of a connection: an output port and the patch it is on.
D_FINAL_CLASS
@interface DEMCPConnectionSource : NSObject
D_INIT_AND_NEW_UNAVAILABLE
- (instancetype)initWithPatch:(DEIdentifier)patch port:(DEIdentifier)port NS_DESIGNATED_INITIALIZER;
@property (nonatomic, readonly, assign) DEIdentifier patch;
@property (nonatomic, readonly, assign) DEIdentifier port;
@end

@implementation DEMCPConnectionSource

- (instancetype)initWithPatch:(DEIdentifier)patch port:(DEIdentifier)port
{
  self = [super init];
  if (self) {
    _patch = patch;
    _port = port;
  }
  return self;
}

@end

static BOOL _isConnection(id json)
{
  NSDictionary<NSString *, id> *const object = DESafeDictionary(json);
  return object.count == 1 && DESafeString(object[@"from"]) != nil;
}

@implementation DEMCPSetOperation

- (NSString *)name
{
  return @"set";
}

- (nullable NSString *)applyOperation:(NSDictionary<NSString *, id> *)operation
                          inContainer:(DEPatchContainer *)container
                                  run:(DEMCPEditRun *)run
{
  NSDictionary<NSString *, id> *const inputs = DESafeDictionary(operation[@"inputs"]);
  if (inputs.count == 0) {
    return @R"(set needs `inputs`: { "<input>": <value>, { "from": "<id>.<output>" } or null }.)";
  }
  DEMCPEditResult<DEPatchInstance *> *const patch = [run patchForReference:operation[@"id"] ?: @""
                                                               inContainer:container];
  if (!patch.value) {
    return patch.errorMessage;
  }
  NSString *const containerName = DEMCPContainerKey(container);
  for (NSString *key in [inputs.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    NSString *const failure = [self _write:inputs[key] ?: [NSNull null]
                                   toInput:key
                                   ofPatch:patch.value.identifier
                             containerName:containerName
                                       run:run];
    if (failure) {
      return [NSString stringWithFormat:@"input %@: %@", key, failure];
    }
  }
  NSArray *const positions = DESafeArray(operation[@"bindingPositions"]);
  if (positions.count) {
    DEPatchContainer *updated = [run containerNamed:containerName].value;
    NSMutableSet<NSValue *> *const occupied = [NSMutableSet set];
    for (DEPatchInstance *existing in container.patchGraph.patches) {
      if (existing.editorData && !existing.editorData.hidden && !existing.isLayer) {
        [occupied addObject:[NSValue valueWithPoint:existing.editorData.position]];
      }
    }
    NSUInteger index = 0;
    BOOL changed = NO;
    for (DEPatchInstance *candidate in updated.patchGraph.patches) {
      if (candidate.editorData.hidden || !(candidate.isLayerBindingOrCombiner || candidate.isLayerOutput) ||
          [container findPatchWithIdentifier:candidate.identifier]) {
        continue;
      }
      while (index < positions.count) {
        NSDictionary *const position = DESafeDictionary(positions[index++]);
        NSNumber *const x = DESafeNumber(position[@"x"]);
        NSNumber *const y = DESafeNumber(position[@"y"]);
        if (!x || !y || !std::isfinite(x.doubleValue) || !std::isfinite(y.doubleValue)) {
          continue;
        }
        CGPoint const point = CGPointMake(x.doubleValue, y.doubleValue);
        if ([occupied containsObject:[NSValue valueWithPoint:point]]) {
          continue;
        }
        DEPatchEditorData *const data =
          [[(candidate.editorData ?: [DEPatchEditorData emptyRootEditorData]) withPosition:point]
            withNeedsAutoLayout:NO];
        updated = [updated modelWithUpdate:[candidate modelByApplyingEditorData:data]];
        changed = YES;
        break;
      }
      if (index == positions.count) {
        break;
      }
    }
    if (changed) {
      return [run insert:[run insertionModelForContainer:updated]];
    }
  }
  return nil;
}

#pragma mark - One input

/// A receiver's link to a local broadcaster (its hidden input), as picking the broadcaster in the receiver's menu: the
/// receiver takes its type and becomes local. `null` unlinks a local receiver.
- (nullable NSString *)_link:(id)json
                    receiver:(DEPatchInstance *)receiver
                 inContainer:(DEPatchContainer *)container
                         run:(DEMCPEditRun *)run
{
  DEModelController *const modelController = run.modelController;
  if (json == [NSNull null]) {
    return receiver.isGlobalWirelessReceiver
      ? [run insert:[[run insertionModelForContainer:container]
                      modelByUnlinkingGlobalWirelessReceiver:receiver.identifier
                                                 composition:modelController.composition]]
      : [self _disconnect:[DEWirelessBroadcastState receiverPort:receiver]
                  ofPatch:receiver
              inContainer:container
                      run:run];
  }
  NSString *const usage =
    @"a Receiver's In[0] is what it receives: { \"from\": \"<local broadcaster>.Out[0]\" }, { \"global\": "
     "\"<name>\" } for a global broadcaster, or null to unlink it.";
  if (NSString *const globalName = DESafeString(DESafeDictionary(json)[@"global"])) {
    return [self _linkReceiver:receiver
                      toGlobal:globalName
                          type:DESafeString(DESafeDictionary(json)[@"type"])
                   inContainer:container
                           run:run];
  }
  if (!_isConnection(json)) {
    return usage;
  }
  DEMCPEditResult<DEMCPConnectionSource *> *const sourceResult =
    [self _sourceForReference:DESafeString(DESafeDictionary(json)[@"from"]) ?: @""
                containerName:DEMCPContainerKey(container)
                          run:run];
  DEMCPConnectionSource *const source = sourceResult.value;
  if (!source) {
    return sourceResult.errorMessage;
  }
  DEPatchInstance *const broadcaster = [container findPatchWithIdentifier:source.patch];
  if (!broadcaster.isWirelessBroadcaster || broadcaster.isGlobalWirelessBroadcaster) {
    return [NSString stringWithFormat:@"%@ is not a local Broadcaster: %@", broadcaster.name ?: @"that", usage];
  }
  DEInsertionModel *const linked =
    [[run insertionModelForContainer:container] modelWithWirelessReceiver:receiver.identifier
                                              connectedToLocalBroadcaster:broadcaster.identifier
                                                             patchLibrary:modelController.patchLibrary
                                                              composition:modelController.composition];
  return linked ? [run insert:linked] : @"Origami could not link the Receiver.";
}

/// The global broadcasters the Receiver's menu lists here (this container's and its enclosing ones', nearest first)
/// named `name`, narrowed to `type` when given; it picks the one that leaves no doubt.
- (nullable NSString *)_linkReceiver:(DEPatchInstance *)receiver
                            toGlobal:(NSString *)name
                                type:(nullable NSString *)type
                         inContainer:(DEPatchContainer *)container
                                 run:(DEMCPEditRun *)run
{
  DEModelController *const modelController = run.modelController;
  NSString *const containerKey = container.isRoot ? @"root" : container.prototype;
  NSArray<DEWirelessReceiverOrigin *> *const available =
    modelController.composition.cascadingGlobalVariableState.containerGlobalVariableStates[containerKey]
      .availableGlobalWirelessBroadcasters
    ?: @[];
  NSArray<DEWirelessReceiverOrigin *> *const named = [available filter:^BOOL(DEWirelessReceiverOrigin *broadcaster) {
    return [[broadcaster getNameOfWirelessReceiverOrigin] isEqualToString:name];
  }];
  NSArray<DEWirelessReceiverOrigin *> *const matches = type
    ? [named filter:^BOOL(DEWirelessReceiverOrigin *broadcaster) {
        return [type isEqualToString:DEMCPTypeName([broadcaster getTypeOfWirelessReceiverOrigin]) ?: @""];
      }]
    : named;
  NSArray<NSString *> *const types =
    [[NSOrderedSet orderedSetWithArray:[matches map:^id _Nullable(DEWirelessReceiverOrigin *broadcaster) {
                     return DEMCPTypeName([broadcaster getTypeOfWirelessReceiverOrigin]);
                   }]] array];
  if (matches.count == 0) {
    NSArray<NSString *> *const names =
      [[NSOrderedSet orderedSetWithArray:[available map:^id _Nullable(DEWirelessReceiverOrigin *broadcaster) {
                       return [broadcaster getNameOfWirelessReceiverOrigin];
                     }]] array];
    return [NSString stringWithFormat:@"no global broadcaster %@%@ reaches here; the global broadcasters here are: %@.",
                                      name,
                                      type ? [NSString stringWithFormat:@" of type %@", type] : @"",
                                      names.count > 0 ? [names componentsJoinedByString:@", "] : @"none"];
  }
  if (types.count > 1) {
    return [NSString stringWithFormat:@"global broadcasters named %@ have the types %@: add `type`.",
                                      name,
                                      [types componentsJoinedByString:@", "]];
  }
  DEInsertionModel *const linked = [[run insertionModelForContainer:container]
               modelWithWirelessReceiver:receiver.identifier
    connectedToGlobalBroadcasterWithType:[matches.firstObject getTypeOfWirelessReceiverOrigin]
                                 andName:name
                        withPatchLibrary:modelController.patchLibrary
                    andPortValuesManager:modelController.portValuesManager
                             composition:modelController.composition];
  return [run insert:linked];
}

- (nullable NSString *)_write:(id)json
                      toInput:(NSString *)key
                      ofPatch:(DEIdentifier)patchIdentifier
                containerName:(NSString *)containerName
                          run:(DEMCPEditRun *)run
{
  DEPatchContainer *const container = [run containerNamed:containerName].value;
  DEPatchInstance *const patch = [container findPatchWithIdentifier:patchIdentifier];
  if (!container || !patch) {
    return @"the patch is no longer there.";
  }
  NSArray<NSString *> *const keys = DEMCPPortKeys(patch.inputs, @"In");
  const NSUInteger index = [keys indexOfObject:key];
  DEPortModel *const port = index != NSNotFound ? patch.inputs[index] : nil;
  if (port && patch.isWirelessReceiver && port.identifier == [DEWirelessBroadcastState receiverPort:patch].identifier) {
    return [self _link:json receiver:patch inContainer:container run:run];
  }
  if (!port || (port.editorData.hidden && !patch.isMediaPatch)) {
    NSArray<NSString *> *const visible = [keys filter:^BOOL(NSString *candidate) {
      return !patch.inputs[[keys indexOfObject:candidate]].editorData.hidden;
    }];
    return [NSString stringWithFormat:@"no such input: its inputs are %@.", [visible componentsJoinedByString:@", "]];
  }
  if (port.virtualPortID != DEIdentifierInvalid) {
    return @"its parent component's Virtual Sublayer drives it, so it cannot be written here.";
  }

  if (json == [NSNull null]) {
    NSString *const failure = [self _disconnect:port ofPatch:patch inContainer:container run:run];
    return failure
      ?: [self _setValue:port.defaultValue
                  ofPort:port.identifier
                   patch:patchIdentifier
           containerName:containerName
                     run:run];
  }
  if (_isConnection(json)) {
    return [self _connect:port.identifier
                  ofPatch:patchIdentifier
                     from:DESafeString(DESafeDictionary(json)[@"from"]) ?: @""
            containerName:containerName
                      run:run];
  }
  NSDictionary<NSString *, id> *const object = DESafeDictionary(json);
  const BOOL connectsComponents =
    [object.allValues de_firstObjectPassingTest:^BOOL(id component, NSUInteger idx, BOOL *stop) {
      return _isConnection(component);
    }] != nil;
  if (patch.isLayer && object && DEValueTypeNumberOfComponents(port.typeInfo.type) > 1 &&
      (connectsComponents ||
       [self _bindingOfPort:port onPatch:patch inContainer:container run:run].isBoundToEntirePortOrComponent)) {
    return [self _writeComponents:object
                           toPort:port.identifier
                          ofPatch:patchIdentifier
                    containerName:containerName
                              run:run];
  }
  if (connectsComponents) {
    return @"only a layer's input can connect its components separately: connect the whole input instead.";
  }

  DEValue *const current = [run staticValuesOfContainer:container][@(port.identifier)] ?: port.defaultValue;
  DEMCPEditResult<DEValue *> *const value = [[[DEMCPValueDecoder alloc]
    initWithContainer:container
      modelController:run.modelController
        resourceNames:run.resourceValuesByName] valueForJSON:json port:port currentValue:current];
  DEValue *const newValue = value.value;
  if (!newValue) {
    return value.errorMessage;
  }
  NSString *const failure = [self _disconnect:port ofPatch:patch inContainer:container run:run];
  return failure
    ?: [self _setValue:newValue ofPort:port.identifier patch:patchIdentifier containerName:containerName run:run];
}

#pragma mark - Values

- (nullable NSString *)_setValue:(DEValue *)value
                          ofPort:(DEIdentifier)port
                           patch:(DEIdentifier)patch
                   containerName:(NSString *)containerName
                             run:(DEMCPEditRun *)run
{
  DEPatchContainer *const container = [run containerNamed:containerName].value;
  if (!container) {
    return @"the container is no longer there.";
  }
  return [run insert:[[run insertionModelForContainer:container] addValues:@{@(port) : value}]];
}

/// Each component a value or a connection; a binding of the whole input makes way for them.
- (nullable NSString *)_writeComponents:(NSDictionary<NSString *, id> *)components
                                 toPort:(DEIdentifier)portIdentifier
                                ofPatch:(DEIdentifier)patchIdentifier
                          containerName:(NSString *)containerName
                                    run:(DEMCPEditRun *)run
{
  DEPatchContainer *container = [run containerNamed:containerName].value;
  DEPatchInstance *patch = [container findPatchWithIdentifier:patchIdentifier];
  DEPortModel *port = [patch findInputPort:portIdentifier];
  if (!container || !patch || !port) {
    return @"the input is no longer there.";
  }
  DEMCPValueDecoder *const decoder = [[DEMCPValueDecoder alloc] initWithContainer:container
                                                                  modelController:run.modelController
                                                                    resourceNames:run.resourceValuesByName];
  NSArray<NSString *> *const labels = [decoder componentLabelsOfPort:port];
  for (NSString *label in components) {
    if (![labels containsObject:label]) {
      return [NSString
        stringWithFormat:@"it has no %@: its components are %@.", label, [labels componentsJoinedByString:@", "]];
    }
  }
  DEPortBindingModel *const binding = [self _bindingOfPort:port onPatch:patch inContainer:container run:run];
  if (binding.isBoundToEntirePort) {
    DEPatchInstance *const bindingPatch = [binding patchRepresentingBindingForEntirePort];
    if (NSString *const failure =
          bindingPatch ? [self _deletePatches:@[ @(bindingPatch.identifier) ] inContainer:container run:run] : nil) {
      return failure;
    }
  }
  for (NSString *label in labels) {
    id const write = components[label];
    if (!write) {
      continue;
    }
    const NSUInteger component = [labels indexOfObject:label];
    NSString *const failure = _isConnection(write)
      ? [self _connectComponent:component
                         ofPort:portIdentifier
                          patch:patchIdentifier
                           from:DESafeString(DESafeDictionary(write)[@"from"]) ?: @""
                  containerName:containerName
                            run:run]
      : [self _setComponent:component
                      label:label
                     ofPort:portIdentifier
                      patch:patchIdentifier
                         to:write
              containerName:containerName
                        run:run];
    if (failure) {
      return [NSString stringWithFormat:@"%@: %@", label, failure];
    }
  }
  return nil;
}

/// A component's value: on the hidden vector patch while other components are bound, else on the input itself. When the
/// component's binding was the last one, Origami deletes the vector patch with it, and the input takes over the values the
/// vector patch held.
- (nullable NSString *)_setComponent:(NSUInteger)component
                               label:(NSString *)label
                              ofPort:(DEIdentifier)portIdentifier
                               patch:(DEIdentifier)patchIdentifier
                                  to:(id)json
                       containerName:(NSString *)containerName
                                 run:(DEMCPEditRun *)run
{
  DEPatchContainer *container = [run containerNamed:containerName].value;
  DEPatchInstance *patch = [container findPatchWithIdentifier:patchIdentifier];
  DEPortModel *port = [patch findInputPort:portIdentifier];
  if (!container || !patch || !port) {
    return @"the input is no longer there.";
  }
  DEPortBindingModel *binding = [self _bindingOfPort:port onPatch:patch inContainer:container run:run];
  DEValue *const heldByVector = [self _valueOfPort:port heldByVectorOf:binding inContainer:container run:run];
  if ([binding componentBound:component]) {
    DEPatchInstance *const bindingPatch = [binding patchRepresentingBindingForPortComponent:component];
    if (NSString *const failure =
          bindingPatch ? [self _deletePatches:@[ @(bindingPatch.identifier) ] inContainer:container run:run] : nil) {
      return failure;
    }
    container = [run containerNamed:containerName].value;
    patch = [container findPatchWithIdentifier:patchIdentifier];
    port = [patch findInputPort:portIdentifier];
    binding = port && patch && container ? [self _bindingOfPort:port onPatch:patch inContainer:container run:run] : nil;
  }
  if (!container || !port) {
    return @"the input is no longer there.";
  }
  DEMCPValueDecoder *const decoder = [[DEMCPValueDecoder alloc] initWithContainer:container
                                                                  modelController:run.modelController
                                                                    resourceNames:run.resourceValuesByName];
  NSDictionary<NSNumber *, DEValue *> *const values = [run staticValuesOfContainer:container];
  DEPatchInstance *const vector =
    binding.hiddenVectorPatch ? [container findPatchWithIdentifier:binding.hiddenVectorPatch.identifier] : nil;
  if (vector && component < vector.inputs.count) {
    DEPortModel *const vectorInput = vector.inputs[component];
    DEMCPEditResult<DEValue *> *const value =
      [decoder valueForJSON:json
                       port:vectorInput
               currentValue:values[@(vectorInput.identifier)] ?: vectorInput.defaultValue];
    DEValue *const componentValue = value.value;
    return componentValue ? [self _setValue:componentValue
                                     ofPort:vectorInput.identifier
                                      patch:vector.identifier
                              containerName:containerName
                                        run:run]
                          : value.errorMessage;
  }
  DEValue *const current = heldByVector ?: values[@(port.identifier)] ?: port.defaultValue;
  DEMCPEditResult<DEValue *> *const value = [decoder valueForJSON:@{label : json} port:port currentValue:current];
  DEValue *const portValue = value.value;
  return portValue
    ? [self _setValue:portValue ofPort:port.identifier patch:patchIdentifier containerName:containerName run:run]
    : value.errorMessage;
}

/// The input's value with the components the hidden vector patch holds, nil without one.
- (nullable DEValue *)_valueOfPort:(DEPortModel *)port
                    heldByVectorOf:(nullable DEPortBindingModel *)binding
                       inContainer:(DEPatchContainer *)container
                               run:(DEMCPEditRun *)run
{
  DEPatchInstance *const vector =
    binding.hiddenVectorPatch ? [container findPatchWithIdentifier:binding.hiddenVectorPatch.identifier] : nil;
  if (!vector) {
    return nil;
  }
  NSDictionary<NSNumber *, DEValue *> *const values = [run staticValuesOfContainer:container];
  DEValue *value = values[@(port.identifier)] ?: port.defaultValue;
  for (NSUInteger component = 0; component < vector.inputs.count; component++) {
    DEPortModel *const vectorInput = vector.inputs[component];
    if (DEValue *const componentValue = values[@(vectorInput.identifier)] ?: vectorInput.defaultValue) {
      value = [value valueBySettingComponent:component toValue:componentValue] ?: value;
    }
  }
  return value;
}

#pragma mark - Connections

- (nullable NSString *)_connect:(DEIdentifier)portIdentifier
                        ofPatch:(DEIdentifier)patchIdentifier
                           from:(NSString *)reference
                  containerName:(NSString *)containerName
                            run:(DEMCPEditRun *)run
{
  DEMCPEditResult<DEMCPConnectionSource *> *const sourceResult = [self _sourceForReference:reference
                                                                             containerName:containerName
                                                                                       run:run];
  DEMCPConnectionSource *const source = sourceResult.value;
  if (!source) {
    return sourceResult.errorMessage;
  }
  DEPatchContainer *const container = [run containerNamed:containerName].value;
  DEPatchInstance *const patch = [container findPatchWithIdentifier:patchIdentifier];
  DEPortModel *const port = [patch findInputPort:portIdentifier];
  if (!container || !patch || !port) {
    return @"the input is no longer there.";
  }
  if (!patch.isLayer) {
    return [self _connectPort:portIdentifier ofPatch:patchIdentifier from:source inContainer:container run:run];
  }

  // A layer's input takes a binding: reuse the one there, or make way for a new one.
  DEPortBindingModel *const binding = [self _bindingOfPort:port onPatch:patch inContainer:container run:run];
  if (binding.isBoundToEntirePort) {
    DEPatchInstance *const bindingPatch = [binding patchRepresentingBindingForEntirePort];
    DEPortModel *const valuePort = [bindingPatch valuePortForBindingPatchOrCombiner];
    if (bindingPatch.identifier == source.patch) {
      return nil;
    }
    return valuePort ? [self _connectPort:valuePort.identifier
                                  ofPatch:bindingPatch.identifier
                                     from:source
                              inContainer:container
                                      run:run]
                     : @"its binding has no value input.";
  }
  DEConnectionModel *const existing = [container.patchGraph findConnectionToInputPort:portIdentifier];
  if (existing.fromPort == source.port && !binding.isBoundToEntirePortOrComponent) {
    return nil;
  }
  if (NSString *const failure = [self _disconnect:port ofPatch:patch inContainer:container run:run]) {
    return failure;
  }
  return [self _bindComponent:NSNotFound
                       ofPort:portIdentifier
                        patch:patchIdentifier
                         from:source
                containerName:containerName
                          run:run];
}

- (nullable NSString *)_connectComponent:(NSUInteger)component
                                  ofPort:(DEIdentifier)portIdentifier
                                   patch:(DEIdentifier)patchIdentifier
                                    from:(NSString *)reference
                           containerName:(NSString *)containerName
                                     run:(DEMCPEditRun *)run
{
  DEMCPEditResult<DEMCPConnectionSource *> *const sourceResult = [self _sourceForReference:reference
                                                                             containerName:containerName
                                                                                       run:run];
  DEMCPConnectionSource *const source = sourceResult.value;
  if (!source) {
    return sourceResult.errorMessage;
  }
  DEPatchContainer *const container = [run containerNamed:containerName].value;
  DEPatchInstance *const patch = [container findPatchWithIdentifier:patchIdentifier];
  DEPortModel *const port = [patch findInputPort:portIdentifier];
  if (!container || !patch || !port) {
    return @"the input is no longer there.";
  }
  DEPortBindingModel *const binding = [self _bindingOfPort:port onPatch:patch inContainer:container run:run];
  if ([binding componentBound:component]) {
    DEPatchInstance *const bindingPatch = [binding patchRepresentingBindingForPortComponent:component];
    DEPortModel *const valuePort = [bindingPatch valuePortForBindingPatchOrCombiner];
    if (bindingPatch.identifier == source.patch) {
      return nil;
    }
    return valuePort ? [self _connectPort:valuePort.identifier
                                  ofPatch:bindingPatch.identifier
                                     from:source
                              inContainer:container
                                      run:run]
                     : @"its binding has no value input.";
  }
  return [self _bindComponent:component
                       ofPort:portIdentifier
                        patch:patchIdentifier
                         from:source
                containerName:containerName
                          run:run];
}

/// A new binding for the whole layer input (`component` NSNotFound) or one component, connected from `source`, as the
/// patch editor makes when an output is dropped on a layer's input.
- (nullable NSString *)_bindComponent:(NSUInteger)component
                               ofPort:(DEIdentifier)portIdentifier
                                patch:(DEIdentifier)patchIdentifier
                                 from:(DEMCPConnectionSource *)source
                        containerName:(NSString *)containerName
                                  run:(DEMCPEditRun *)run
{
  DEPatchContainer *const container = [run containerNamed:containerName].value;
  DEPatchInstance *const patch = [container findPatchWithIdentifier:patchIdentifier];
  DEPortModel *const port = [patch findInputPort:portIdentifier];
  if (!container || !patch || !port) {
    return @"the input is no longer there.";
  }
  DEModelController *const modelController = run.modelController;
  DEEditorCreateBindingIntent *const intent =
    [DEEditorCreateBindingIntent intentWithLayerPort:port
                                               patch:patch
                                           component:component
                                   portBindingsState:[self _bindingsStateOfContainer:container run:run]
                               currentInsertionModel:[run insertionModelForContainer:container]
                                         canvasState:nil];
  intent.connectToPort = source.port;
  intent.connectToPatch = source.patch;
  DEEditorConnectionManager *const connectionManager =
    [[DEEditorConnectionManager alloc] initWithPortValuesManager:modelController.portValuesManager];
  DEInsertionModel *const insertionModel =
    [[connectionManager createBindingWithIntent:intent position:CGPointZero
                                   patchLibrary:modelController.patchLibrary] insertionModelWithFocus:nil];
  return [run insertLayingOutNewPatches:insertionModel since:container];
}

/// Replaces the connection into an input that is not a layer's.
- (nullable NSString *)_connectPort:(DEIdentifier)port
                            ofPatch:(DEIdentifier)patch
                               from:(DEMCPConnectionSource *)source
                        inContainer:(DEPatchContainer *)container
                                run:(DEMCPEditRun *)run
{
  DEConnectionModel *const existing = [container.patchGraph findConnectionToInputPort:port];
  if (existing.fromPort == source.port) {
    return nil;
  }
  DEPatchContainer *const disconnected = existing ? [container modelByDeletingConnection:existing] : container;
  DEPatchContainer *const connected =
    [disconnected modelByAddingConnection:[DEConnectionModel modelWithFromPortIdentifier:source.port
                                                                       ofPatchIdentifier:source.patch
                                                                        toPortIdentifier:port
                                                                       ofPatchIdentifier:patch]];
  return [run insert:[[run insertionModelForContainer:container] insertionModelWithPatch:connected]];
}

/// `"<id>.<output>"` in the container; a layer's output gets a new output binding, whose output is the source.
- (DEMCPEditResult<DEMCPConnectionSource *> *)_sourceForReference:(NSString *)reference
                                                    containerName:(NSString *)containerName
                                                              run:(DEMCPEditRun *)run
{
  const NSRange dot = [reference rangeOfString:@"."];
  if (dot.location == NSNotFound) {
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString stringWithFormat:@R"("from" is "<id>.<output>", not "%@".)", reference]];
  }
  DEPatchContainer *const container = [run containerNamed:containerName].value;
  if (!container) {
    return [DEMCPEditResult resultWithErrorMessage:@"the container is no longer there."];
  }
  DEMCPEditResult<DEPatchInstance *> *const result = [run patchForReference:[reference substringToIndex:dot.location]
                                                                inContainer:container];
  DEPatchInstance *const source = result.value;
  if (!source) {
    return [DEMCPEditResult resultWithErrorMessage:result.errorMessage ?: @"no such patch."];
  }
  NSString *const key = [reference substringFromIndex:NSMaxRange(dot)];
  NSArray<NSString *> *const keys = DEMCPPortKeys(source.outputs, @"Out");
  const NSUInteger index = [keys indexOfObject:key];
  if (index == NSNotFound) {
    return [DEMCPEditResult
      resultWithErrorMessage:[NSString
                               stringWithFormat:@"%@ has no output %@: its outputs are %@.",
                                                [reference substringToIndex:dot.location],
                                                key,
                                                keys.count > 0 ? [keys componentsJoinedByString:@", "] : @"none"]];
  }
  DEPortModel *const output = source.outputs[index];
  if (!source.isLayer) {
    return [DEMCPEditResult resultWithValue:[[DEMCPConnectionSource alloc] initWithPatch:source.identifier
                                                                                    port:output.identifier]];
  }
  DEInsertionModel *const insertionModel =
    [[run insertionModelForContainer:container] addOutputBindingForLayerPort:output
                                                                onLayerPatch:source
                                                            atInsertionPoint:CGPointZero
                                                               connectToPort:DEIdentifierInvalid
                                                                       patch:DEIdentifierInvalid];
  DEPatchInstance *const outputBinding = [insertionModel.patch.patchGraph.patches
    de_firstObjectPassingTest:^BOOL(DEPatchInstance *patch, NSUInteger idx, BOOL *stop) {
      return [container.patchGraph findPatchWithIdentifier:patch.identifier] == nil;
    }];
  DEPortModel *const bindingOutput = outputBinding.outputs.firstObject;
  if (!bindingOutput) {
    return [DEMCPEditResult resultWithErrorMessage:@"Origami could not add an output binding for that layer output."];
  }
  if (NSString *const failure = [run insertLayingOutNewPatches:insertionModel since:container]) {
    return [DEMCPEditResult resultWithErrorMessage:failure];
  }
  return [DEMCPEditResult resultWithValue:[[DEMCPConnectionSource alloc] initWithPatch:outputBinding.identifier
                                                                                  port:bindingOutput.identifier]];
}

/// Whatever drives the input: a layer input's bindings (and its hidden vector patch) are deleted as Delete does, any other
/// connection is removed.
- (nullable NSString *)_disconnect:(DEPortModel *)port
                           ofPatch:(DEPatchInstance *)patch
                       inContainer:(DEPatchContainer *)container
                               run:(DEMCPEditRun *)run
{
  if (patch.isLayer) {
    DEPortBindingModel *const binding = [self _bindingOfPort:port onPatch:patch inContainer:container run:run];
    DEPatchInstance *const bindingPatch =
      binding.isBoundToEntirePort ? [binding patchRepresentingBindingForEntirePort] : nil;
    DEPatchInstance *const vector = binding.hiddenVectorPatch;
    NSArray<NSNumber *> *const componentBindings =
      [vector.inputs ?: @[] mapObjects:^id _Nullable(DEPortModel *input, NSUInteger component, BOOL *stop) {
        DEPatchInstance *const componentBinding =
          [binding componentBound:component] ? [binding patchRepresentingBindingForPortComponent:component] : nil;
        return componentBinding ? @(componentBinding.identifier) : nil;
      }];
    NSArray<NSNumber *> *const drivers =
      [[@[ bindingPatch ? @(bindingPatch.identifier) : [NSNull null], vector ? @(vector.identifier) : [NSNull null] ]
        filter:^BOOL(id driver) {
          return driver != [NSNull null];
        }] arrayByAddingObjectsFromArray:componentBindings];
    if (drivers.count > 0) {
      return [self _deletePatches:drivers inContainer:container run:run];
    }
  }
  DEConnectionModel *const connection = [container.patchGraph findConnectionToInputPort:port.identifier];
  return connection ? [run insert:[[run insertionModelForContainer:container]
                                    insertionModelWithPatch:[container modelByDeletingConnection:connection]]]
                    : nil;
}

- (nullable NSString *)_deletePatches:(NSArray<NSNumber *> *)patches
                          inContainer:(DEPatchContainer *)container
                                  run:(DEMCPEditRun *)run
{
  DEInsertionModel *const insertionModel = [[run insertionModelForContainer:container] modelByDeletingPatches:patches];
  return insertionModel ? [run insert:insertionModel] : @"Origami could not remove what drives it.";
}

#pragma mark - Bindings

- (DEPortBindingsState *)_bindingsStateOfContainer:(DEPatchContainer *)container run:(DEMCPEditRun *)run
{
  return [DEPortBindingsState bindingsStateForCurrentContainer:container
                                                  canvasStates:run.modelController.composition.canvasStates
                                              oldBindingsState:nil];
}

- (nullable DEPortBindingModel *)_bindingOfPort:(DEPortModel *)port
                                        onPatch:(DEPatchInstance *)patch
                                    inContainer:(DEPatchContainer *)container
                                            run:(DEMCPEditRun *)run
{
  return [[self _bindingsStateOfContainer:container run:run] bindingForLayerPort:port.identifier
                                                                         onPatch:patch.identifier];
}

@end

NS_ASSUME_NONNULL_END
