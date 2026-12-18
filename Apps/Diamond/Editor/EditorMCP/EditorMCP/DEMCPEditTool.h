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

#import <MCPServer/DEMCPTool.h>
#import <Utils/DDefines.h>

@class DEDocumentController;
@class DEModelController;
@class DERendererInspector;

NS_ASSUME_NONNULL_BEGIN

/**
 `edit`: changes a document with a list of operations (`Docs/plans/OrigamiMCPWriteFormat.md`). A call is all or nothing
 and one undo step: operations run in order through the editor, and if one fails, everything the call did is undone. It
 is rejected when a container it touches changed since the agent's `revision`. The answer has the new `revision`, the ids
 of what operations named with `as`, the call's changes in the `changes_since` format, and after a source change the errors
 and warnings the changed patches logged.
 */
D_FINAL_CLASS
@interface DEMCPEditTool : NSObject <DEMCPTool>

D_INIT_AND_NEW_UNAVAILABLE

- (instancetype)initWithDocumentController:(DEDocumentController *)documentController NS_DESIGNATED_INITIALIZER;

/// Runs the call and answers without `document`, or with `{ error }` (`changes` with it when the call is stale). When the
/// call changed a JavaScript or Shader source, the answer waits until the prototype ran the new code briefly and adds what the
/// changed patches logged (`diagnostics`). Main thread only; `completion` runs on the main thread.
+ (void)editWithArguments:(NSDictionary<NSString *, id> *)arguments
          modelController:(DEModelController *)modelController
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion;

/// Like editWithArguments:modelController:completion:, with measured placement for new nodes in the call's container.
+ (void)editWithArguments:(NSDictionary<NSString *, id> *)arguments
          modelController:(DEModelController *)modelController
        autoPlaceNewNodes:(BOOL)autoPlaceNewNodes
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion;

/// Like editWithArguments:modelController:completion:, measuring the canvas (groupLayers, ungroupLayers) with
/// `canvasInspector` instead of the document window's.
+ (void)editWithArguments:(NSDictionary<NSString *, id> *)arguments
          modelController:(DEModelController *)modelController
          canvasInspector:(nullable DERendererInspector *)canvasInspector
               completion:(void (^)(NSDictionary<NSString *, id> *result))completion;

@end

NS_ASSUME_NONNULL_END
