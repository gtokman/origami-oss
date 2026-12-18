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

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#import <Model/DEIdentifier.h>

@class DEInsertionModel;

// This can be passed to places that need to layout patches
@protocol DEPatchLayoutCoordinator <NSObject>

// insertion model for layout
- (nullable DEInsertionModel *)insertionModelForAutoLayout:(DEInsertionModel *)insertionModel
                                                 selection:(NSArray<NSNumber *> *)selection;

// Conversion from content<=>real coordinate space for patches
- (CGPoint)convertToContentPoint:(CGPoint)p;
- (CGPoint)convertFromContentPoint:(CGPoint)p;
- (CGPoint)insertionPointForOutputPort:(DEIdentifier)portId;
- (CGPoint)insertionPointForInputPort:(DEIdentifier)portId;
- (CGPoint)centerInsertionPoint;
- (CGPoint)suggestPatchPosition:(CGPoint)point;

@optional
- (void)revealPatches:(NSArray<NSNumber *> *)patches;

@end
