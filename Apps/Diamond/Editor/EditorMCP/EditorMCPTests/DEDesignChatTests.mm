#import <XCTest/XCTest.h>

#import <OCMock/OCMock.h>

#import <EditorLib/DEEditor.h>
#import <EditorLib/DEModelController.h>
#import <EditorLib/DEPatchViewLayout.h>
#import <EditorLib/DEStyle.h>
#import <EditorMCP/DEDesignChat.h>
#import <EditorTestInfra/DERealBuiltinTestCase.h>
#import <EditorTestInfra/DETestEditor.h>
#import <EditorTestInfra/DTComposition.h>
#import <EditorUtils/DEPatchLayoutCoordinator.h>
#import <EditorUtils/DEUndoManager.h>
#import <Model/DEComposition.h>
#import <Model/DEPatchEditorData.h>
#import <Model/DEPatchGraph.h>
#import <Model/DEPatchModel+Classifications.h>
#import <Model/DEPatchModel+Search.h>
#import <Model/DEPortModel.h>
#import <Model/DEValue.h>
#import <diamond/foundation/render_state.h>

static NSDictionary *DEChatPoint(NSString *identifier, NSString *port)
{
  return @ {@"id" : identifier, @"port" : port};
}

static NSDictionary *DEChatEdit(NSNumber *revision)
{
  return @{
    @"revision" : revision,
    @"description" : @"Fading Card",
    @"operations" : @[
      @{
        @"op" : @"addLayer",
        @"prototype" : @"builtin.layer.rectangle",
        @"as" : @"card",
        @"parent" : NSNull.null,
        @"index" : @0
      },
      @ {@"op" : @"addPatch", @"prototype" : @"builtin.layer.interaction", @"as" : @"tap"},
      @ {@"op" : @"addPatch", @"prototype" : @"builtin.switch", @"as" : @"toggle"},
      @{@"op" : @"setProperty",
        @"id" : @"$card",
        @"port" : @"Size",
        @"value" : @ {@"W" : @220, @"H" : @130}},
      @ {@"op" : @"connect", @"from" : DEChatPoint(@"$tap", @"Tap"), @"to" : DEChatPoint(@"$toggle", @"Flip")},
      @{
        @"op" : @"addAnimation",
        @"as" : @"fade",
        @"driver" : DEChatPoint(@"$toggle", @"On / Off"),
        @"target" : DEChatPoint(@"$card", @"Opacity"),
        @"type" : @"Progress",
        @"start" : @1,
        @"end" : @0,
        @"duration" : @0.4,
        @"curve" : @"Linear"
      },
    ],
  };
}

static NSData *DEChatResponse(NSDictionary *message)
{
  return [NSJSONSerialization dataWithJSONObject:@{@"choices" : @[ @ {@"message" : message} ]} options:0 error:nil];
}

static NSData *DEChatCall(NSString *callID, NSString *name, NSString *arguments)
{
  return DEChatResponse(@{
    @"tool_calls" : @[
      @{@"id" : callID,
        @"type" : @"function",
        @"function" : @ {@"name" : name, @"arguments" : arguments}},
    ]
  });
}

@interface DEDesignChatTests : DERealBuiltinTestCase
@end

@implementation DEDesignChatTests

- (void)testEditTranslation
{
  NSDictionary *const translated = DEDesignChatEditArguments(DEChatEdit(@19));
  XCTAssertEqualObjects(translated[@"revision"], @19);
  XCTAssertEqualObjects(translated[@"description"], @"Fading Card");
  NSArray<NSDictionary *> *const ops = translated[@"operations"];
  XCTAssertEqual(ops.count, 10U);
  XCTAssertEqualObjects(ops[0], (@{
                          @"op" : @"add",
                          @"prototype" : @"builtin.layer.rectangle",
                          @"as" : @"card",
                          @"parent" : NSNull.null,
                          @"index" : @0
                        }));
  XCTAssertEqualObjects(ops[1], (@{@"op" : @"add", @"prototype" : @"builtin.layer.interaction", @"as" : @"tap"}));
  XCTAssertEqualObjects(ops[3][@"inputs"][@"Size"], (@{@"W" : @220, @"H" : @130}));
  XCTAssertEqualObjects(ops[4][@"inputs"][@"Flip"][@"from"], @"$tap.Tap");
  XCTAssertEqualObjects(
    ops[5], (@{@"op" : @"add", @"prototype" : @"builtin.classicAnimation", @"type" : @"Progress", @"as" : @"fade"}));
  XCTAssertEqualObjects(ops[6][@"inputs"],
                        (@{@"Number" : @ {@"from" : @"$toggle.On / Off"}, @"Duration" : @0.4, @"Curve" : @"Linear"}));
  XCTAssertEqualObjects(ops[7][@"prototype"], @"builtin.transition");
  XCTAssertEqualObjects(ops[7][@"type"], @"Progress");
  XCTAssertEqualObjects(ops[8][@"inputs"],
                        (@{@"Progress" : @ {@"from" : @"$fade.Out[0]"}, @"Start" : @1, @"End" : @0}));
  XCTAssertEqualObjects(ops[9][@"inputs"][@"Opacity"][@"from"], @"$$range-fade.Out[0]");
  NSDictionary *const invalid =
    DEDesignChatEditArguments(@{@"revision" : @19, @"operations" : @[ @{@"op" : @"addAnimation"} ]});
  XCTAssertNotNil(invalid[@"error"]);
  XCTAssertNil(invalid[@"operations"]);
}

- (void)testToolLoopRetriesErrorsAndAllowsOnlyOneSuccessfulEdit
{
  NSArray<NSData *> *const responses = @[
    DEChatCall(@"read", @"read_design", @"{}"),
    DEChatCall(@"malformed", @"edit_design", @"not JSON"),
    DEChatCall(@"stale", @"edit_design", @"{\"revision\":2}"),
    DEChatCall(@"updated", @"edit_design", @"{\"revision\":3}"),
    DEChatCall(@"repeat", @"edit_design", @"{\"revision\":4}"),
    DEChatResponse(@{@"content" : @"Added a fading card."}),
  ];
  NSArray *const expectedToolReplies =
    @[ @"revision", @"must be a JSON object", @"stale revision", @"revision", @"already applied" ];
  __block NSUInteger round = 0;
  __block NSUInteger edits = 0;
  DEDesignChat *const chat = [[DEDesignChat alloc]
    initWithTransport:^(NSDictionary *request, DEDesignChatTransportReply reply) {
      NSArray<NSDictionary *> *const messages = request[@"messages"];
      XCTAssertEqualObjects(request[@"model"], @"openai/gpt-6-luna-fast");
      if (round > 0 && round <= expectedToolReplies.count) {
        XCTAssertEqualObjects(messages.lastObject[@"role"], @"tool");
        XCTAssertNotNil(messages.lastObject[@"tool_call_id"]);
        XCTAssertTrue([messages.lastObject[@"content"] containsString:expectedToolReplies[round - 1]]);
      }
      reply(round < responses.count ? responses[round++] : nil, nil);
    }
    tool:^(NSString *name, NSDictionary *arguments, DEDesignChatToolResult reply) {
      if ([name isEqualToString:@"read_design"]) {
        reply(@{@"revision" : @2});
      } else {
        ++edits;
        XCTAssertEqualObjects(name, @"edit_design");
        reply([arguments[@"revision"] isEqual:@2] ? @ {@"error" : @"stale revision"} : @{@"revision" : @4});
      }
    }];
  XCTestExpectation *const finished = [self expectationWithDescription:@"reply"];
  [chat send:@"Make a card that fades on tap"
    completion:^(NSString *reply, NSError *error) {
      XCTAssertNil(error);
      XCTAssertEqualObjects(reply, @"Added a fading card.");
      [finished fulfill];
    }];
  [self waitForExpectations:@[ finished ] timeout:5];
  XCTAssertEqual(round, 6U);
  XCTAssertEqual(edits, 2U);
}

- (void)testInvalidResponse
{
  DEDesignChat *const chat = [[DEDesignChat alloc]
    initWithTransport:^(NSDictionary *request, DEDesignChatTransportReply reply) {
      reply([@"{}" dataUsingEncoding:NSUTF8StringEncoding], nil);
    }
    tool:^(NSString *name, NSDictionary *arguments, DEDesignChatToolResult reply) {
      XCTFail(@"No tool should be called for an invalid response.");
    }];
  XCTestExpectation *const finished = [self expectationWithDescription:@"invalid response"];
  [chat send:@"Make a card"
    completion:^(NSString *reply, NSError *error) {
      XCTAssertNil(reply);
      XCTAssertNotNil(error);
      [finished fulfill];
    }];
  [self waitForExpectations:@[ finished ] timeout:5];
}

- (void)testDocumentToolsApplyOneUndoableAnimation
{
  NSError *error = nil;
  DTComposition composition(1000);
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return model.composition.root.identifier;
  });
  XCTestExpectation *const finished = [self expectationWithDescription:@"document edited"];
  tool(@"read_design", @{}, ^(NSDictionary *before) {
    tool(@"edit_design", DEChatEdit(before[@"revision"]), ^(NSDictionary *result) {
      XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
      XCTAssertNotNil(result[@"created"][@"fade"]);
      DEPatchContainer *const root = model.composition.root;
      DEPatchInstance *transition = nil;
      for (DEPatchInstance *patch in root.patchGraph.patches) {
        if ([patch.prototype isEqualToString:@"builtin.transition"]) {
          transition = patch;
          break;
        }
      }
      XCTAssertNotNil(transition);
      NSDictionary<NSNumber *, DEValue *> *const values = [model staticPortValuesForContainer:root];
      for (DEPortModel *port in transition.inputs) {
        if ([port.name isEqualToString:@"Start"]) {
          XCTAssertEqual([values[@(port.identifier)] floatValue], 1.0);
        } else if ([port.name isEqualToString:@"End"]) {
          XCTAssertNotNil(values[@(port.identifier)]);
          XCTAssertEqual([values[@(port.identifier)] floatValue], 0.0);
        }
      }
      tool(@"read_design", @ {}, ^(NSDictionary *after) {
        XCTAssertEqual([after[@"layers"] count], 1U);
        XCTAssertGreaterThanOrEqual([after[@"patches"] count], 3U);
        XCTAssertEqualObjects(model.undoManager.undoActionName, @"Fading Card");
        [model.undoManager undo];
        tool(@"read_design", @ {}, ^(NSDictionary *undone) {
          XCTAssertEqual([undone[@"layers"] count], [before[@"layers"] count]);
          XCTAssertEqual([undone[@"patches"] count], [before[@"patches"] count]);
        });
      });
      [finished fulfill];
    });
  });
  [self waitForExpectations:@[ finished ] timeout:5];
}

- (void)testDocumentToolsPlaceGeneratedNodesAndKeepExplicitPositions
{
  DTComposition composition(1000);
  NSError *error = nil;
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return model.composition.root.identifier;
  });
  NSMutableDictionary *const edit = [DEChatEdit(@(model.revision)) mutableCopy];
  NSMutableArray *const operations = [edit[@"operations"] mutableCopy];
  NSMutableDictionary *const layer = [operations[0] mutableCopy];
  layer[@"position"] = @{@"x" : @-30, @"y" : @0};
  operations[0] = layer;
  edit[@"operations"] = operations;
  XCTestExpectation *const finished = [self expectationWithDescription:@"generated graph placed"];
  tool(@"edit_design", edit, ^(NSDictionary *result) {
    XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
    NSSet *const prototypes = [NSSet setWithArray:@[
      @"builtin.layer.rectangle",
      @"builtin.layer.interaction",
      @"builtin.switch",
      @"builtin.classicAnimation",
      @"builtin.transition"
    ]];
    NSMutableSet *const positions = [NSMutableSet set];
    NSUInteger bindingCount = 0;
    for (DEPatchInstance *patch in model.composition.root.patchGraph.patches) {
      const BOOL isBinding = patch.isLayerBindingOrCombiner || patch.isLayerOutput;
      if (![prototypes containsObject:patch.prototype] && !isBinding) {
        continue;
      }
      bindingCount += isBinding;
      CGPoint const position = patch.editorData.position;
      XCTAssertFalse(patch.editorData.needsAutoLayout);
      if ([patch.prototype isEqualToString:@"builtin.layer.rectangle"]) {
        XCTAssertEqual(position.x, -30);
        XCTAssertEqual(position.y, 0);
      } else {
        XCTAssertLessThanOrEqual(fabs(position.x), 60);
        XCTAssertLessThanOrEqual(fabs(position.y), 24);
      }
      [positions addObject:[NSValue valueWithPoint:position]];
    }
    XCTAssertEqual(bindingCount, 1U);
    XCTAssertEqual(positions.count, prototypes.count + bindingCount);
    [finished fulfill];
  });
  [self waitForExpectations:@[ finished ] timeout:5];
}

- (void)testAutomaticPlacementLeavesRoomForWidePatches
{
  DTComposition composition(1000);
  NSError *error = nil;
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return model.composition.root.identifier;
  });
  NSString *const wideTitle = [@"" stringByPaddingToLength:90 withString:@"W" startingAtIndex:0];
  NSArray *const operations = @[
    @{@"op" : @"addPatch", @"prototype" : @"builtin.switch", @"as" : @"wide", @"name" : wideTitle},
    @{@"op" : @"addPatch", @"prototype" : @"builtin.classicAnimation", @"as" : @"neighbor"},
  ];
  XCTestExpectation *const finished = [self expectationWithDescription:@"wide patch placed"];
  tool(@"edit_design", @{@"revision" : @(model.revision), @"operations" : operations}, ^(NSDictionary *result) {
    XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
    DEPatchContainer *const root = model.composition.root;
    DIdentifierDictionary<DEPatchViewLayout *> *const layouts = [model patchLayoutsForContainer:root];
    DEPatchViewLayout *wide = nil;
    DEPatchViewLayout *neighbor = nil;
    for (DEPatchInstance *patch in root.patchGraph.patches) {
      if ([patch.prototype isEqualToString:@"builtin.switch"]) {
        wide = layouts[patch.identifier];
      } else if ([patch.prototype isEqualToString:@"builtin.classicAnimation"]) {
        neighbor = layouts[patch.identifier];
      }
    }
    XCTAssertNotNil(wide);
    XCTAssertNotNil(neighbor);
    XCTAssertGreaterThan(CGRectGetWidth(wide.frame), 30 * DEGraphGrid.width);
    XCTAssertEqual(CGRectGetMinY(neighbor.frame), CGRectGetMinY(wide.frame));
    XCTAssertGreaterThan(CGRectGetMinX(neighbor.frame), CGRectGetMaxX(wide.frame));
    [finished fulfill];
  });
  [self waitForExpectations:@[ finished ] timeout:5];
}

- (void)testFollowUpBatchUsesNextRowInsteadOfMovingRightOfExistingGraph
{
  DTComposition composition(1000);
  NSError *error = nil;
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return model.composition.root.identifier;
  });
  XCTestExpectation *const firstBatch = [self expectationWithDescription:@"first row placed"];
  NSArray *const firstOperations = @[
    @{@"op" : @"addPatch", @"prototype" : @"builtin.switch", @"as" : @"toggle", @"position" : @ {@"x" : @0, @"y" : @0}}
  ];
  tool(@"edit_design", @{@"revision" : @(model.revision), @"operations" : firstOperations}, ^(NSDictionary *result) {
    XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
    [firstBatch fulfill];
  });
  [self waitForExpectations:@[ firstBatch ] timeout:5];

  DEPatchContainer *const before = model.composition.root;
  id const coordinator = OCMProtocolMock(@protocol(DEPatchLayoutCoordinator));
  OCMStub([coordinator centerInsertionPoint]).andReturn(CGPointMake(120, 90));
  editor.editor.patchLayoutCoordinator = coordinator;
  XCTestExpectation *const followUp = [self expectationWithDescription:@"follow-up row placed"];
  NSString *const title = [@"" stringByPaddingToLength:36 withString:@"W" startingAtIndex:0];
  NSArray *const operations =
    @[ @{@"op" : @"addPatch", @"prototype" : @"builtin.classicAnimation", @"as" : @"scale", @"name" : title} ];
  tool(@"edit_design", @{@"revision" : @(model.revision), @"operations" : operations}, ^(NSDictionary *result) {
    XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
    DEPatchContainer *const after = model.composition.root;
    DIdentifierDictionary<DEPatchViewLayout *> *const layouts = [model patchLayoutsForContainer:after];
    DEPatchViewLayout *newLayout = nil;
    CGRect existing = CGRectNull;
    for (DEPatchInstance *patch in after.patchGraph.patches) {
      DEPatchViewLayout *const layout = layouts[patch.identifier];
      if ([before.patchGraph findPatchWithIdentifier:patch.identifier]) {
        if (layout) {
          existing = CGRectUnion(existing, layout.frame);
        }
      } else {
        newLayout = layout;
      }
    }
    XCTAssertNotNil(newLayout);
    XCTAssertFalse(CGRectIsNull(existing));
    XCTAssertEqualWithAccuracy(CGRectGetMinX(newLayout.frame), CGRectGetMinX(existing), DEGraphGrid.width);
    XCTAssertGreaterThan(CGRectGetMinY(newLayout.frame), CGRectGetMaxY(existing));
    XCTAssertLessThanOrEqual(CGRectGetMinY(newLayout.frame) - CGRectGetMaxY(existing), 3 * DEGraphGrid.height);
    XCTAssertFalse(CGRectIntersectsRect(newLayout.frame, existing));
    [followUp fulfill];
  });
  [self waitForExpectations:@[ followUp ] timeout:5];
}

- (void)testRevealsEntireNewGraphBatchIncludingLayerBinding
{
  DTComposition composition(1000);
  NSError *error = nil;
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEPatchContainer *const before = model.composition.root;
  id const coordinator = OCMProtocolMock(@protocol(DEPatchLayoutCoordinator));
  editor.editor.patchLayoutCoordinator = coordinator;
  __block NSArray<NSNumber *> *revealed = nil;
  OCMStub([coordinator revealPatches:[OCMArg any]]).andDo(^(NSInvocation *invocation) {
    __unsafe_unretained NSArray<NSNumber *> *patches = nil;
    [invocation getArgument:&patches atIndex:2];
    revealed = [patches copy];
  });
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return before.identifier;
  });
  XCTestExpectation *const edited = [self expectationWithDescription:@"new graph patches revealed"];
  tool(@"edit_design", DEChatEdit(@(model.revision)), ^(NSDictionary *result) {
    XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
    NSMutableSet<NSNumber *> *const expected = [NSMutableSet set];
    NSUInteger bindings = 0;
    for (DEPatchInstance *patch in model.composition.root.patchGraph.patches) {
      if (!patch.isLayer && ![before.patchGraph findPatchWithIdentifier:patch.identifier]) {
        [expected addObject:@(patch.identifier)];
        bindings += patch.isLayerBindingOrCombiner || patch.isLayerOutput;
      }
    }
    XCTAssertEqual(bindings, 1U);
    XCTAssertEqualObjects([NSSet setWithArray:revealed ?: @[]], expected);
    [edited fulfill];
  });
  [self waitForExpectations:@[ edited ] timeout:5];
}

- (void)testFadingCardRendersAtFullOpacityBeforeAnyTap
{
  DTComposition composition(1000);
  NSError *error = nil;
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return model.composition.root.identifier;
  });
  XCTestExpectation *const edited = [self expectationWithDescription:@"fading card edited"];
  tool(@"edit_design", DEChatEdit(@(model.revision)), ^(NSDictionary *result) {
    XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
    [edited fulfill];
  });
  [self waitForExpectations:@[ edited ] timeout:5];
  [editor evaluateAndWaitEditorUpdate:self];
  for (DEPatchInstance *patch in model.composition.root.patchGraph.patches) {
    if ([patch.prototype isEqualToString:@"builtin.layer.rectangle"]) {
      const auto state = [editor getRenderState];
      const auto &layer = state.getLayerMustCheckIfValid(patch.identifier, 0);
      XCTAssertTrue(layer.isValid());
      XCTAssertEqual(diamond::toFloat(layer.opacity), 1.0);
      return;
    }
  }
  XCTFail(@"The animation did not create a rectangle.");
}

- (void)testDocumentToolsEditTheRequestedComponentInsteadOfRoot
{
  DTComposition composition = DTComposition(1000).mainComponent(DTMainComponent("Card", 5000));
  NSError *error = nil;
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEComponent *const component = model.composition.documentComponents.anyObject;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return component.identifier;
  });
  XCTestExpectation *const finished = [self expectationWithDescription:@"component edited"];
  tool(@"read_design", @{}, ^(NSDictionary *before) {
    XCTAssertEqualObjects(before[@"component"], component.prototype);
    NSUInteger const initialRootCount = model.composition.root.patchGraph.patches.count;
    NSDictionary *const operation = @ {@"op" : @"addPatch", @"prototype" : @"builtin.switch", @"as" : @"toggle"};
    tool(
      @"edit_design",
      @{@"revision" : before[@"revision"],
        @"operations" : @[ operation ]},
      ^(NSDictionary *result) {
        XCTAssertNil(result[@"error"], @"%@", result[@"error"]);
        XCTAssertNotNil(result[@"created"][@"toggle"]);
        tool(@"read_design", @ {}, ^(NSDictionary *after) {
          XCTAssertTrue([[after[@"patches"] valueForKey:@"prototype"] containsObject:@"builtin.switch"]);
          XCTAssertEqual(model.composition.root.patchGraph.patches.count, initialRootCount);
        });
        [finished fulfill];
      });
  });
  [self waitForExpectations:@[ finished ] timeout:5];
}

- (void)testDocumentToolsReadTheOpenNestedExternalComponentWithoutEditingIt
{
  const DEIdentifier outerInstanceID = DEIdentifierCreate();
  const DEIdentifier innerInstanceID = DEIdentifierCreate();
  auto inner = DTBasicLayerComponent("Inner").sublayer(DTRectangle());
  auto outer = DTBasicLayerComponent("Outer").sublayer(
    DTLayerComponentInstance("Inner", innerInstanceID).fromSystem("com.diamond.tests"));
  outer.addChildComponent(inner);
  DTSystem system = DTSystem("com.diamond.tests").publicComponent(outer);
  DTComposition composition =
    DTComposition().child(DTLayerComponentInstance("Outer", outerInstanceID).fromSystem("com.diamond.tests"));
  NSError *error = nil;
  DETestEditor *const testEditor = [DETestEditor editorFromTestComposition:composition
                                                                   systems:{system}
                                                                  settings:DETestEditorSettings { }
                                                                      test:self
                                                                     error:&error];
  XCTAssertNotNil(testEditor, @"%@", error);
  DEEditor *const editor = testEditor.editor;
  DEModelController *const model = editor.modelController;
  DEPatchInstance *const outerInstance = [editor.currentContainer findPatchWithIdentifier:outerInstanceID];
  DEExternalComponent *const outerMain =
    [editor findExternalComponentInCurrentPatchStackWithPrototype:outerInstance.prototype];
  [editor editMainComponentAndPushOnStack:outerMain.component observingInstance:outerInstance.identifier];
  [testEditor evaluateAndWaitEditorUpdate:self];
  DEPatchInstance *const innerInstance = [editor.currentContainer findPatchWithIdentifier:innerInstanceID];
  DEExternalComponent *const innerMain =
    [editor findExternalComponentInCurrentPatchStackWithPrototype:innerInstance.prototype];
  XCTAssertNotNil(innerMain);
  [editor editMainComponentAndPushOnStack:innerMain.component observingInstance:innerInstance.identifier];
  [testEditor evaluateAndWaitEditorUpdate:self];
  DEIdentifier const containerID = editor.currentContainerID;
  XCTAssertEqual(containerID, innerMain.component.identifier);
  XCTAssertNil([model.composition findContainer:containerID]);
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return containerID;
  });
  tool(@"read_design", @{}, ^(NSDictionary *design) {
    XCTAssertEqualObjects(design[@"component"], innerMain.component.prototype);
    XCTAssertEqualObjects(design[@"external"], @YES);
    XCTAssertEqualObjects(design[@"editable"], @NO);
  });
  const uint64_t before = model.revision;
  tool(@"edit_design", DEChatEdit(@(before)), ^(NSDictionary *result) {
    XCTAssertNotNil(result[@"error"]);
  });
  XCTAssertEqual(model.revision, before);
}

- (void)testGatewayResolvesCredentialsForEachRequest
{
  __block NSUInteger lookups = 0;
  DEDesignChatTransport const transport = [DEDesignChat gatewayTransportWithAPIKeyProvider:^NSString * {
    lookups++;
    return nil;
  }];
  XCTAssertEqual(lookups, 0U);
  DEDesignChatTransportReply const reply = ^(NSData *data, NSError *error) {
    XCTAssertNil(data);
    XCTAssertNotNil(error);
  };
  transport(@{}, reply);
  XCTAssertEqual(lookups, 1U);
  transport(@{}, reply);
  XCTAssertEqual(lookups, 2U);
}

- (void)testLiveGatewayCreatesFadingCard
{
  NSString *const key = NSProcessInfo.processInfo.environment[@"ORIGAMI_DESIGN_CHAT_SMOKE_KEY"];
  XCTSkipIf(!key.length, @"Set ORIGAMI_DESIGN_CHAT_SMOKE_KEY to run the live Gateway smoke test.");
  NSError *error = nil;
  DTComposition composition(1000);
  DETestEditor *const editor = [DETestEditor editorFromTestComposition:composition test:self error:&error];
  XCTAssertNotNil(editor, @"%@", error);
  DEModelController *const model = editor.editor.modelController;
  DEDesignChatTool const tool = DEDesignChatDocumentTools(model, ^{
    return model.composition.root.identifier;
  });
  DEDesignChatTransport const transport = [DEDesignChat gatewayTransportWithAPIKeyProvider:^{
    return key;
  }];
  DEDesignChat *const chat = [[DEDesignChat alloc] initWithTransport:transport tool:tool];
  XCTestExpectation *const finished = [self expectationWithDescription:@"Gateway reply"];
  [chat send:@"Make a card that fades on tap"
    completion:^(NSString *reply, NSError *failure) {
      XCTAssertNil(failure, @"%@", failure.localizedDescription);
      XCTAssertTrue(reply.length > 0);
      tool(@"read_design", @ {}, ^(NSDictionary *design) {
        XCTAssertGreaterThan([design[@"layers"] count], 0U);
        NSArray *const prototypes = [design[@"patches"] valueForKey:@"prototype"];
        XCTAssertTrue([prototypes containsObject:@"builtin.classicAnimation"] ||
                      [prototypes containsObject:@"builtin.springAnimation"]);
      });
      [finished fulfill];
    }];
  [self waitForExpectations:@[ finished ] timeout:120];
}

@end
