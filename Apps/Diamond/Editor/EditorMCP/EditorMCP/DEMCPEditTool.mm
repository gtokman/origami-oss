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

#import "DEMCPEditTool.h"

#import <DEReportObjC/DEReportObjC.h>
#import <EditorLib/DEDocument.h>
#import <EditorLib/DEDocumentController.h>
#import <EditorLib/DEDocumentRegistry.h>
#import <EditorLib/DELogHistory.h>
#import <EditorLib/DELogHistoryEntry.h>
#import <EditorLib/DEModelController.h>
#import <EditorLib/DEResourceManager.h>
#import <EditorMCP/DEMCPAddOperation.h>
#import <EditorMCP/DEMCPAddResourceOperation.h>
#import <EditorMCP/DEMCPChangesSinceTool.h>
#import <EditorMCP/DEMCPCommentOperation.h>
#import <EditorMCP/DEMCPCreateComponentOperation.h>
#import <EditorMCP/DEMCPDeleteComponentOperation.h>
#import <EditorMCP/DEMCPDeleteOperation.h>
#import <EditorMCP/DEMCPEditComponentOperation.h>
#import <EditorMCP/DEMCPEditOperation.h>
#import <EditorMCP/DEMCPEditRun.h>
#import <EditorMCP/DEMCPGroupLayersOperation.h>
#import <EditorMCP/DEMCPMaskOperation.h>
#import <EditorMCP/DEMCPMoveLayersOperation.h>
#import <EditorMCP/DEMCPRelinkOperation.h>
#import <EditorMCP/DEMCPRenameOperation.h>
#import <EditorMCP/DEMCPSetOperation.h>
#import <EditorMCP/DEMCPSetPortCountOperation.h>
#import <EditorMCP/DEMCPSetScopeOperation.h>
#import <EditorMCP/DEMCPSetSourceOperation.h>
#import <EditorMCP/DEMCPSetTypeOperation.h>
#import <EditorMCP/DEMCPTidyUpOperation.h>
#import <EditorMCP/DEMCPUngroupComponentOperation.h>
#import <EditorMCP/DEMCPUngroupLayersOperation.h>
#import <EditorMCP/DEMCPUnlinkOperation.h>
#import <EditorMCP/DEMCPUnmaskOperation.h>
#import <EditorUtils/DEProspectiveResource.h>
#import <EditorUtils/DEUndoManager.h>
#import <MCPServer/DEMCPToolResult.h>
#import <Model/DECompactIdentifierRegistry.h>
#import <Model/DELogMessage.h>
#import <Model/DEPatchIndexPathModel.h>
#import <Model/DEResourceInfo.h>
#import <Model/NSNumber+DEIdentifier.h>
#import <Utils/DESafeAccess.h>
#import <Utils/NSArray+DAdditions.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *const kDEMCPEditDefaultContainer = @"root";
/// How long a call that changed a source lets the prototype run the new code before answering with what it logged.
static const NSTimeInterval kDEMCPEditDiagnosticsDelay = 0.75;
/// How long a call waits for the files its addResource operations read.
static const NSTimeInterval kDEMCPEditResourceTimeout = 60;

/// Whether a call reading files has answered, so a late read does not apply it.
D_FINAL_CLASS
@interface DEMCPResourceWait : NSObject
@property (nonatomic, assign) BOOL finished;
@end

@implementation DEMCPResourceWait
@end
static const NSUInteger kDEMCPEditMaximumMessages = 20;

static NSDictionary<NSString *, id<DEMCPEditOperation>> *_operationsByName(void)
{
  NSArray<id<DEMCPEditOperation>> *const operations = @[
    [DEMCPAddOperation new],
    [DEMCPAddResourceOperation new],
    [DEMCPRenameOperation new],
    [DEMCPDeleteOperation new],
    [DEMCPSetOperation new],
    [DEMCPSetTypeOperation new],
    [DEMCPSetScopeOperation new],
    [DEMCPSetPortCountOperation new],
    [DEMCPMoveLayersOperation new],
    [DEMCPMaskOperation new],
    [DEMCPUnmaskOperation new],
    [DEMCPGroupLayersOperation new],
    [DEMCPUngroupLayersOperation new],
    [DEMCPCommentOperation new],
    [DEMCPTidyUpOperation new],
    [DEMCPCreateComponentOperation new],
    [DEMCPDeleteComponentOperation new],
    [DEMCPEditComponentOperation new],
    [DEMCPUnlinkOperation new],
    [DEMCPRelinkOperation new],
    [DEMCPUngroupComponentOperation new],
    [DEMCPSetSourceOperation new],
  ];
  return [operations indexBy:^id<NSCopying>(id<DEMCPEditOperation> operation) {
    return [operation name];
  }];
}

/// The changes_since answer for `containers` from `revision`, without its own status and revisions.
static NSDictionary<NSString *, id> *
_changes(uint64_t revision, NSArray<NSString *> *containers, DEModelController *modelController)
{
  NSMutableDictionary<NSString *, id> *const changes =
    [[DEMCPChangesSinceTool changesSinceRevision:revision components:containers
                                 modelController:modelController] mutableCopy];
  [changes removeObjectsForKeys:@[ @"status", @"fromRevision", @"revision" ]];
  return changes;
}

/// Each distinct message of `type` in `entries`, first seen first, with how many times it was logged.
static NSArray<NSDictionary<NSString *, id> *> *_messages(NSArray<DELogHistoryEntry *> *entries, DELogType type)
{
  NSMutableArray<NSString *> *const order = [NSMutableArray array];
  NSCountedSet<NSString *> *const counts = [NSCountedSet set];
  for (DELogHistoryEntry *entry in entries) {
    if (entry.message.logType != type) {
      continue;
    }
    NSString *const value = entry.message.value;
    NSString *const text =
      value.length > 0 ? [NSString stringWithFormat:@"%@ %@", entry.message.message, value] : entry.message.message;
    if ([counts countForObject:text] == 0 && order.count < kDEMCPEditMaximumMessages) {
      [order addObject:text];
    }
    [counts addObject:text];
  }
  return [order map:^id(NSString *text) {
    return @{@"message" : text, @"count" : @([counts countForObject:text])};
  }];
}

/// What each patch whose source the call changed logged since `afterSequence`: its errors and warnings.
static NSArray<NSDictionary<NSString *, id> *> *_diagnostics(DEMCPEditRun *run, uint64_t afterSequence)
{
  NSArray<DELogHistoryEntry *> *const entries = [run.modelController.logHistory entriesAfterSequence:afterSequence];
  NSDictionary<NSNumber *, NSString *> *const patches = run.changedSourcePatches;
  return [[patches.allKeys sortedArrayUsingSelector:@selector(compare:)] map:^id _Nullable(NSNumber *patch) {
    DEPatchContainer *const container = [run containerNamed:patches[patch] ?: @""].value;
    NSString *const shortID = container ? [[run.modelController compactIdentifierRegistryForContainer:container]
                                            compactStringForIdentifier:patch.deIdentifierValue]
                                        : nil;
    if (!shortID) {
      return nil;
    }
    NSArray<DELogHistoryEntry *> *const logged = [entries filter:^BOOL(DELogHistoryEntry *entry) {
      return entry.kind == DELogHistoryEntryKindPatch &&
        entry.message.patchPath.enginePatchIndexPath.lastPatchID() == patch.deIdentifierValue;
    }];
    return @ {
      @"container" : patches[patch] ?: @"",
      @"id" : shortID,
      @"errors" : _messages(logged, DELogType::ERROR),
      @"warnings" : _messages(logged, DELogType::WARNING),
    };
  }];
}

@implementation DEMCPEditTool {
  DEDocumentController *_documentController;
}

- (instancetype)initWithDocumentController:(DEDocumentController *)documentController
{
  self = [super init];
  if (self) {
    _documentController = documentController;
  }
  return self;
}

- (NSString *)name
{
  return @"edit";
}

- (NSString *)toolDescription
{
  return @"Changes a document: a list of operations, run in order, all or nothing, as one undo step. If one fails, nothing changes and the error names the operation.\n"
         @"\n"
         @"- Patches and connections: add, set, setType, setPortCount, setScope, rename, delete.\n"
         @"- Layers: add, addResource, moveLayers, groupLayers, ungroupLayers, mask, unmask.\n"
         @"- Components: createComponent, editComponent, deleteComponent, unlink, relink, ungroupComponent.\n"
         @"- Organizing: tidyUp, comment.\n"
         @"- Code: setSource.\n"
         @"\n"
         @"Reading the result: `created` maps each `as` to its id. `notes` lists things to check, even on success. `changes` is in changes_since format.";
}

- (NSDictionary<NSString *, id> *)inputSchema
{
  return @{
    @"type" : @"object",
    @"properties" : @ {
      @"document" : @ {@"type" : @"string", @"description" : @"The `document` id from list_documents."},
      @"revision" : @ {@"type" : @"integer", @"description" : @"From your last read, changes_since or edit."},
      @"container" : @ {
        @"type" : @"string",
        @"description" :
          @"Where operations run unless one names its own: root (default) or a component prototype. Address a component instance from the component that holds it; from any other container, its id isn't found."
      },
      @"description" : @ {@"type" : @"string", @"description" : @"Names the undo step."},
      @"operations" : @ {
        @"type" : @"array",
        @"items" : @ {
          @"anyOf" : @[
            @{
              @"type" : @"object",
              @"description" :
                @"Adds a patch, a layer, or an instance of a document component. prototype: from describe, list_components, or `$<as>` for a component this call created. type: one of `variableTypes`; without it, `defaultType`. source: a JavaScript patch's script (otherwise Origami's starting script) or a Shader layer's SKSL. A layer, including a layer component's instance, needs parent (a layer that holds layers, or null for the top level) and index (0 = frontmost).",
              @"properties" : @ {
                @"op" : @ {@"const" : @"add"},
                @"prototype" : @ {},
                @"type" : @ {},
                @"name" : @ {},
                @"as" : @ {},
                @"source" : @ {},
                @"parent" : @ {},
                @"index" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @R"(inputs are written as read shows them: a value (disconnects), `{ "from": "<id>.<port>" }` (connects), or null (back to the default). Vectors may be partial, and each component can be a value or a connection. A layer input connects through a binding Origami makes. Receiver `In[0]`: `{ "from": "<broadcaster>.Out[0]" }` links a Local broadcaster in the same container; `{ "global": "<name>", "type" }` links a Global one (`type` only when two share the name); null unlinks. The receiver takes the broadcaster's type and scope.)",
              @"properties" : @ {@"op" : @ {@"const" : @"set"}, @"id" : @ {}, @"inputs" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"Changes a patch's type.",
              @"properties" : @ {@"op" : @ {@"const" : @"setType"}, @"id" : @ {}, @"type" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"Sets how many repeating ports.",
              @"properties" : @ {
                @"op" : @ {@"const" : @"setPortCount"},
                @"id" : @ {},
                @"inputs" : @ {},
                @"outputs" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"Local reaches the receivers linked to the broadcaster. Global reaches global receivers with its name and type in its container and every component inside. New broadcasters are Local.",
              @"properties" :
                @ {@"op" : @ {@"const" : @"setScope"}, @"id" : @ {}, @"scope" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"Patch, layer, or comment title.",
              @"properties" : @ {@"op" : @ {@"const" : @"rename"}, @"id" : @ {}, @"name" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"Removes them with their connections and bindings.",
              @"properties" : @ {@"op" : @ {@"const" : @"delete"}, @"ids" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @R"(Imports a file on this Mac. Use it as `{ "resource": "$<as>" }` on an input that takes it. With parent and index, it also adds the Image, Video, Lottie or Keyframes layer that shows it, and `as` names that layer too.)",
              @"properties" : @ {
                @"op" : @ {@"const" : @"addResource"},
                @"path" : @ {},
                @"as" : @ {},
                @"name" : @ {},
                @"parent" : @ {},
                @"index" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"The first id ends up frontmost. Input values are kept.",
              @"properties" : @ {
                @"op" : @ {@"const" : @"moveLayers"},
                @"ids" : @ {},
                @"parent" : @ {},
                @"index" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"Group and Ungroup, keeping how the layers look. They measure the layers' real sizes, even where nothing draws them. fit: selection or parent.",
              @"properties" : @ {
                @"op" : @ {@"enum" : @[ @"groupLayers", @"ungroupLayers" ]},
                @"ids" : @ {},
                @"as" : @ {},
                @"name" : @ {},
                @"fit" : @ {},
                @"layout" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"The mask masks these layers, which must be its siblings.",
              @"properties" : @ {@"op" : @ {@"const" : @"mask"}, @"id" : @ {}, @"layers" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"On a mask, releases all its layers. On a masked layer, removes just that layer from its mask.",
              @"properties" : @ {@"op" : @ {@"const" : @"unmask"}, @"id" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @R"(A new component with no instance. `"container": "$<as>"` builds inside it. A layer component gets a top Group of `size`, and `$<as>` names that Group too: `"parent": "$<as>"` puts layers in it. Needs no canvas.)",
              @"properties" : @ {
                @"op" : @ {@"const" : @"createComponent"},
                @"kind" : @ {},
                @"name" : @ {},
                @"size" : @ {},
                @"as" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @R"(The ids move into a new component and an instance takes their place. Connections crossing the edge become ports. `as` names the instance; `"container": "$<as>"` runs later operations inside the component; the result's `components` gives its prototype. Several layers are grouped first.)",
              @"properties" : @ {
                @"op" : @ {@"const" : @"createComponent"},
                @"ids" : @ {},
                @"name" : @ {},
                @"as" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @R"(about: one line. addInputs / addOutputs: `[{ name, type, default, documentation, as }]`; `as` names the patch that publishes the new port, for connecting it later in the call. inputs / outputs: `{ "<port>": { name, type, default, documentation, options, category, loopBehavior } }`. Types are the names read shows; options are an Enum's menu labels; category groups a layer component's ports; loopBehavior is `Pass into Component` or `Loop the Component`.)",
              @"properties" : @ {
                @"op" : @ {@"const" : @"editComponent"},
                @"component" : @ {},
                @"name" : @ {},
                @"about" : @ {},
                @"documentation" : @ {},
                @"addInputs" : @ {},
                @"addOutputs" : @ {},
                @"inputs" : @ {},
                @"outputs" : @ {},
                @"deleteInputs" : @ {},
                @"deleteOutputs" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"Deletes a document component. `ungroupInstances: true` replaces its instances with their contents.",
              @"properties" : @ {
                @"op" : @ {@"const" : @"deleteComponent"},
                @"component" : @ {},
                @"ungroupInstances" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"Gives the instance its own copy as a new document component. `as` names both the instance and the component.",
              @"properties" :
                @ {@"op" : @ {@"const" : @"unlink"}, @"id" : @ {}, @"name" : @ {}, @"as" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"An unlinked instance follows its original component again.",
              @"properties" : @ {@"op" : @ {@"const" : @"relink"}, @"id" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" : @"Replaces each instance with its contents. The component stays.",
              @"properties" : @ {@"op" : @ {@"const" : @"ungroupComponent"}, @"ids" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"Tidy Up on the ids, or on the whole container without them. It lays out what the patch editor has drawn; comments keep their patches. It works only in the container on screen, with its patch graph drawn; patch sizes and positions come from rendering it.",
              @"properties" : @ {@"op" : @ {@"const" : @"tidyUp"}, @"ids" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @R"(Frames patches and comments. color: a name such as "Red". A comment claims every patch its frame intersects; the result's `contains` lists what it framed. It works only in the container on screen, with its patch graph drawn; patch sizes and positions come from rendering it.)",
              @"properties" : @ {
                @"op" : @ {@"const" : @"comment"},
                @"contains" : @ {},
                @"title" : @ {},
                @"color" : @ {},
                @"as" : @ {},
                @"container" : @ {}
              },
              @"required" : @[ @"op" ]
            },
            @{
              @"type" : @"object",
              @"description" :
                @"Replaces a JavaScript patch's script or a Shader layer's SKSL. Every patch sharing the script changes too. Read the current source with read_source first. A script that doesn't define a patch, or a shader that doesn't compile, fails the call. `diagnostics` lists what the changed patches logged while the new code ran briefly. A patch logs only while it runs, and a main component runs only while its artboard is on the canvas or an instance of it runs, so an empty `diagnostics` can mean the code never ran.",
              @"properties" :
                @ {@"op" : @ {@"const" : @"setSource"}, @"id" : @ {}, @"source" : @ {}, @"container" : @ {}},
              @"required" : @[ @"op" ]
            }
          ]
        },
        @"description" :
          @"Run in order. Ids are the short ids read shows. Name what you create with `as`; later operations in the call refer to it as `$<as>`."
      },
    },
    @"required" : @[ @"document", @"revision", @"operations" ],
  };
}

- (void)resultForArguments:(NSDictionary<NSString *, id> *)arguments completion:(DEMCPToolCompletion)completion
{
  NSString *const sessionIdentifier = DESafeString(arguments[@"document"]);
  DEDocument *const document = sessionIdentifier
    ? DESafeCastToClass([_documentController.documentRegistry documentForSessionIdentifier:sessionIdentifier],
                        DEDocument)
    : nil;
  if (!document) {
    DESafeCallBlock(
      completion,
      [DEMCPToolResult errorWithMessage:[NSString stringWithFormat:@"Unknown document: %@. Call list_documents "
                                                                   @"for the open documents.",
                                                                   sessionIdentifier ?: @"(missing)"]]);
    return;
  }
  [[self class] editWithArguments:arguments
                  modelController:document.modelController
                       completion:^(NSDictionary<NSString *, id> *edited) {
                         if (edited[@"error"]) {
                           NSData *const data = [NSJSONSerialization dataWithJSONObject:edited
                                                                                options:NSJSONWritingSortedKeys
                                                                                  error:nil];
                           NSString *const message =
                             data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
                           DESafeCallBlock(completion, [DEMCPToolResult errorWithMessage:message ?: DESafeString(edited[@"error"]) ?: @"edit failed."]);
                           return;
                         }
                         NSMutableDictionary<NSString *, id> *const result =
                           [NSMutableDictionary dictionaryWithObject:sessionIdentifier forKey:@"document"];
                         [result addEntriesFromDictionary:edited];
                         DESafeCallBlock(completion, [DEMCPToolResult successWithJSONObject:result]);
                       }];
}

+ (void)editWithArguments:(NSDictionary<NSString *, id> *)arguments
          modelController:(DEModelController *)modelController
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion
{
  [self editWithArguments:arguments modelController:modelController canvasInspector:nil completion:completion];
}

+ (void)editWithArguments:(NSDictionary<NSString *, id> *)arguments
          modelController:(DEModelController *)modelController
          canvasInspector:(nullable DERendererInspector *)canvasInspector
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion
{
  [self _editWithArguments:arguments
           modelController:modelController
           canvasInspector:canvasInspector
         autoPlaceNewNodes:NO
                completion:completion];
}

+ (void)editWithArguments:(NSDictionary<NSString *, id> *)arguments
          modelController:(DEModelController *)modelController
        autoPlaceNewNodes:(BOOL)autoPlaceNewNodes
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion
{
  [self _editWithArguments:arguments
           modelController:modelController
           canvasInspector:nil
         autoPlaceNewNodes:autoPlaceNewNodes
                completion:completion];
}

+ (void)_editWithArguments:(NSDictionary<NSString *, id> *)arguments
           modelController:(DEModelController *)modelController
           canvasInspector:(nullable DERendererInspector *)canvasInspector
         autoPlaceNewNodes:(BOOL)autoPlaceNewNodes
                completion:(void (^)(NSDictionary<NSString *, id> *result))completion
{
  DEReportMustFixIfNotMainThread();
  DEMCPEditRun *const run = [[DEMCPEditRun alloc] initWithModelController:modelController
                                                          canvasInspector:canvasInspector];
  run.autoPlaceNewNodes = autoPlaceNewNodes;
  // Files are read before the call runs, so the call itself stays one synchronous step.
  NSDictionary<NSNumber *, NSString *> *const paths =
    [DEMCPAddResourceOperation pathsInOperations:DESafeArray(arguments[@"operations"]) ?: @[]];
  if (paths.count == 0) {
    [self _runWithArguments:arguments run:run completion:completion];
    return;
  }
  NSMutableDictionary<NSString *, DEProspectiveResource *> *const prospective = [NSMutableDictionary dictionary];
  for (NSNumber *index in [paths.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    NSString *const path = paths[index];
    if (prospective[path]) {
      continue;
    }
    NSString *const expanded = path.stringByExpandingTildeInPath;
    BOOL isDirectory = NO;
    if (!expanded.isAbsolutePath ||
        ![NSFileManager.defaultManager fileExistsAtPath:expanded isDirectory:&isDirectory] || isDirectory) {
      DESafeCallBlock(completion, @{
        @"error" : [NSString stringWithFormat:@"operations[%@] (addResource): no file at %@ (paths are absolute, "
                                              @"on the Mac running Origami). Nothing was changed.",
                                              index,
                                              path]
      });
      return;
    }
    DEProspectiveResource *const resource = [DEProspectiveResource resourceWithURL:[NSURL fileURLWithPath:expanded]
                                                                      liveResource:NO];
    if (!resource) {
      DESafeCallBlock(completion, @{
        @"error" : [NSString stringWithFormat:@"operations[%@] (addResource): Origami does not know this kind of "
                                              @"file: %@. Nothing was changed.",
                                              index,
                                              path.lastPathComponent]
      });
      return;
    }
    prospective[path] = resource;
  }
  // The bridge stops waiting after two minutes: past this, answer that nothing changed, and never apply the call later.
  DEMCPResourceWait *const wait = [DEMCPResourceWait new];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(kDEMCPEditResourceTimeout * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   if (wait.finished) {
                     return;
                   }
                   wait.finished = YES;
                   DESafeCallBlock(completion, @ {
                     @"error" : [NSString
                       stringWithFormat:@"Origami is still reading %@ after %.0f seconds (macOS may be asking "
                                        @"the user to let Origami read that folder). Nothing was changed: try again.",
                                        [prospective.allKeys componentsJoinedByString:@", "],
                                        kDEMCPEditResourceTimeout]
                   });
                 });
  [modelController.resourceManager
    resolveProspectiveResources:prospective.allValues
                     completion:^(NSArray<DEResourceInfo *> *processed,
                                  NSDictionary<NSNumber *, DEValue *> *valuesByOpaque,
                                  NSArray<DEProspectiveResource *> *failures) {
                       if (wait.finished) {
                         return;
                       }
                       wait.finished = YES;
                       NSDictionary<NSNumber *, DEResourceInfo *> *const byOpaque =
                         [processed indexBy:^id<NSCopying>(DEResourceInfo *info) {
                           return @(info.opaque);
                         }];
                       NSMutableDictionary<NSString *, DEResourceInfo *> *const resolved =
                         [NSMutableDictionary dictionary];
                       [prospective enumerateKeysAndObjectsUsingBlock:^(
                                      NSString *path, DEProspectiveResource *resource, BOOL *stop) {
                         resolved[path] = byOpaque[@(resource.opaque)];
                       }];
                       run.resolvedResources = resolved;
                       run.resolvedResourceValues = valuesByOpaque ?: @ {};
                       [self _runWithArguments:arguments run:run completion:completion];
                     }];
}

+ (void)_runWithArguments:(NSDictionary<NSString *, id> *)arguments
                      run:(DEMCPEditRun *)run
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion
{
  DEModelController *const modelController = run.modelController;
  const uint64_t logSequence = modelController.logHistory.lastSequence;
  NSDictionary<NSString *, id> *const result = [self _editWithArguments:arguments run:run];
  if (result[@"error"] || run.changedSourcePatches.count == 0) {
    DESafeCallBlock(completion, result);
    return;
  }
  // New code runs on the prototype's next frames: answer with what the changed patches logged then.
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(kDEMCPEditDiagnosticsDelay * NSEC_PER_SEC)),
                 dispatch_get_main_queue(),
                 ^{
                   NSMutableDictionary<NSString *, id> *const withDiagnostics = [result mutableCopy];
                   withDiagnostics[@"diagnostics"] = _diagnostics(run, logSequence);
                   DESafeCallBlock(completion, withDiagnostics);
                 });
}

+ (NSDictionary<NSString *, id> *)_editWithArguments:(NSDictionary<NSString *, id> *)arguments run:(DEMCPEditRun *)run
{
  DEModelController *const modelController = run.modelController;
  NSNumber *const revisionNumber = DESafeNumber(arguments[@"revision"]);
  if (!revisionNumber || revisionNumber.doubleValue < 0) {
    return @{@"error" : @"Missing `revision`: pass the `revision` of your last read, changes_since or edit."};
  }
  NSArray *const operations = DESafeArray(arguments[@"operations"]);
  if (operations.count == 0) {
    return @{@"error" : @"Missing `operations`: a list of { \"op\": …, … }."};
  }
  NSDictionary<NSString *, id<DEMCPEditOperation>> *const operationsByName = _operationsByName();
  NSString *const callContainer = DESafeString(arguments[@"container"]) ?: kDEMCPEditDefaultContainer;

  // Check the whole call before changing anything.
  NSMutableOrderedSet<NSString *> *const touched = [NSMutableOrderedSet orderedSet];
  NSMutableSet<NSString *> *const names = [NSMutableSet set];
  for (NSUInteger index = 0; index < operations.count; index++) {
    NSDictionary<NSString *, id> *const operation = DESafeDictionary(operations[index]);
    NSString *const opName = DESafeString(operation[@"op"]);
    if (!opName || !operationsByName[opName]) {
      return @{
        @"error" : [NSString stringWithFormat:@"operations[%lu]: unknown op %@. Known: %@.",
                                              static_cast<unsigned long>(index),
                                              opName ?: @"(missing)",
                                              [[operationsByName.allKeys sortedArrayUsingSelector:@selector(compare:)]
                                                componentsJoinedByString:@", "]]
      };
    }
    // editComponent's new ports can carry `as` too.
    NSArray *const portAdditions = [opName isEqualToString:@"editComponent"]
      ? [(DESafeArray(operation[@"addInputs"])
            ?: @[]) arrayByAddingObjectsFromArray:DESafeArray(operation[@"addOutputs"]) ?: @[]]
      : @[];
    NSArray<NSString *> *const asNames =
      [[@[ operation ] arrayByAddingObjectsFromArray:portAdditions] map:^id _Nullable(id entry) {
        return DESafeString(DESafeDictionary(entry)[@"as"]);
      }];
    for (NSString *name in asNames) {
      if ([names containsObject:name]) {
        return @{
          @"error" : [NSString stringWithFormat:@R"(operations[%lu]: "as": "%@" is used twice in this call.)",
                                                static_cast<unsigned long>(index),
                                                name]
        };
      }
      [names addObject:name];
    }
    // A component this call creates (`$name`) has no earlier state to be stale against, and an empty createComponent only
    // adds a component, so it touches no container that exists.
    NSString *const container = DESafeString(operation[@"container"]) ?: callContainer;
    const BOOL createsEmptyComponent = [opName isEqualToString:@"createComponent"] && !operation[@"ids"];
    // editComponent changes only the component it names, below, not the call's container.
    const BOOL editsComponent = [opName isEqualToString:@"editComponent"];
    if (![container hasPrefix:@"$"] && !createsEmptyComponent && !editsComponent) {
      [touched addObject:container];
    }
    // editComponent changes the component it names, wherever the call runs.
    NSString *const component = [opName isEqualToString:@"editComponent"] ? DESafeString(operation[@"component"]) : nil;
    if (component && ![component hasPrefix:@"$"]) {
      [touched addObject:component];
    }
  }

  const uint64_t revision = revisionNumber.unsignedLongLongValue;
  const uint64_t startRevision = modelController.revision;
  if (revision > startRevision) {
    return @{
      @"error" :
        [NSString stringWithFormat:@"`revision` %llu is newer than the document's (%llu).", revision, startRevision]
    };
  }
  if (revision < startRevision) {
    NSDictionary<NSString *, id> *const since = [DEMCPChangesSinceTool changesSinceRevision:revision
                                                                                 components:touched.array
                                                                            modelController:modelController];
    if ([since[@"status"] isEqualToString:@"resyncRequired"]) {
      return @{
        @"error" :
          [NSString stringWithFormat:@"The document changed too much since revision %llu: read it again, then edit "
                                     @"with the new revision.",
                                     revision],
        @"revision" : @(startRevision)
      };
    }
    if (DESafeDictionary(since[@"containers"]).count > 0) {
      return @{
        @"error" :
          @"A container this call touches changed since your revision. Nothing was changed: apply `changes`, then "
          @"edit again with `revision`.",
        @"revision" : @(startRevision),
        @"changes" : _changes(revision, touched.array, modelController),
      };
    }
  }

  DEUndoManager *const undoManager = modelController.undoManager;
  // Rolling back undoes the call's group, which only works when it is the top-level group.
  if (undoManager.groupingLevel > 0) {
    return @{
      @"error" : @"Origami is in the middle of another change. Nothing was changed: try again.",
      @"revision" : @(startRevision)
    };
  }
  // Like DEUndoManager's coalesced undos: no automatic event group, so the call's group is top-level and can be undone
  // before answering.
  const BOOL groupsByEvent = undoManager.groupsByEvent;
  undoManager.groupsByEvent = NO;
  DEPatchContainer *const beforePlacement = run.autoPlaceNewNodes ? [run containerNamed:callContainer].value : nil;
  const CGPoint anchor = beforePlacement ? [run placementAnchorForContainer:beforePlacement] : CGPointZero;
  NSString *failure = nil;
  for (NSUInteger index = 0; index < operations.count && !failure; index++) {
    NSDictionary<NSString *, id> *const operation = DESafeDictionary(operations[index]) ?: @{};
    NSString *const opName = DESafeString(operation[@"op"]) ?: @"";
    DEMCPEditResult<DEPatchContainer *> *const containerResult =
      [run containerNamed:DESafeString(operation[@"container"]) ?: callContainer];
    DEPatchContainer *const container = containerResult.value;
    NSString *const message = container
      ? [operationsByName[opName] applyOperation:operation inContainer:container run:run]
      : containerResult.errorMessage;
    if (message) {
      failure =
        [NSString stringWithFormat:@"operations[%lu] (%@): %@", static_cast<unsigned long>(index), opName, message];
    }
  }
  if (!failure && run.unusedResourceNames.count > 0) {
    failure = [NSString
      stringWithFormat:@"nothing uses the resource%@ %@: put { \"resource\": \"$<as>\" } on an input that takes "
                       @"it, or give addResource `parent` and `index` to add a layer that shows it",
                       run.unusedResourceNames.count == 1 ? @"" : @"s",
                       [[run.unusedResourceNames map:^id(NSString *name) {
                         return [@"$" stringByAppendingString:name];
                       }] componentsJoinedByString:@", "]];
  }
  if (!failure && beforePlacement) {
    DEPatchContainer *const after = [run containerNamed:callContainer].value;
    if (after) {
      failure = [run placeNewNodesInContainer:after since:beforePlacement anchor:anchor];
    }
  }
  if (run.openedUndoGroup) {
    if (!failure) {
      [undoManager setActionName:DESafeString(arguments[@"description"]) ?: @"Agent Edit"];
    }
    [undoManager endUndoGroupingWithIdentifier:DEMCPEditUndoGroup];
    if (failure && run.insertionCount > 0) {
      [undoManager undoWithoutAllowingRedoRegistration];
    }
  }
  undoManager.groupsByEvent = groupsByEvent;
  if (failure) {
    NSString *const trimmed = [failure stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *const sentence = [trimmed hasSuffix:@"."] ? trimmed : [trimmed stringByAppendingString:@"."];
    return @{
      @"error" : [sentence stringByAppendingString:@" Nothing was changed."],
      @"revision" : @(modelController.revision)
    };
  }

  NSMutableDictionary<NSString *, id> *const result = [NSMutableDictionary dictionary];
  if (beforePlacement) {
    DEPatchContainer *const after = [run containerNamed:callContainer].value;
    if (after) {
      [run revealNewNodesInContainer:after since:beforePlacement];
    }
  }
  result[@"revision"] = @(modelController.revision);
  result[@"created"] = [run createdNames];
  if (run.createdComponents.count > 0) {
    result[@"components"] = run.createdComponents;
  }
  if (run.notes.count > 0) {
    result[@"notes"] = run.notes;
  }
  result[@"changes"] =
    modelController.revision != startRevision ? _changes(startRevision, touched.array, modelController) : @{};
  return result;
}

@end

NS_ASSUME_NONNULL_END
