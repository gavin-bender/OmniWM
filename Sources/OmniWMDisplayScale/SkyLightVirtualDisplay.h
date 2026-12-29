// SPDX-License-Identifier: GPL-2.0-only
#pragma once

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

typedef struct { uint32_t width, height; } SLSize;
typedef struct { float x, y; } SLPoint;
typedef struct { SLPoint red, green, blue, white; } SLChromaticities;

@interface SLVirtualDisplayConfiguration : NSObject
- (instancetype)initWithName:(NSString *)name vendorID:(uint64_t)vendor productID:(uint64_t)product
                  serialNumber:(uint64_t)serial sizeInMillimeters:(SLPoint)millimeters
            maximumSizeInPixels:(SLSize)size chromaticities:(SLChromaticities)colors
                         error:(NSError **)error;
@end

@interface SLVirtualDisplayMode : NSObject
- (instancetype)initWithSizeInPixels:(SLSize)pixels sizeInPoints:(SLSize)points
                        refreshRate:(float)rate error:(NSError **)error;
- (NSDictionary *)dictionaryRepresentation;
@end

@interface SLVirtualDisplaySettings : NSObject
- (instancetype)initWithNativeMode:(SLVirtualDisplayMode *)nativeMode
                     preferredMode:(SLVirtualDisplayMode *)preferredMode
                     optionalModes:(NSArray<SLVirtualDisplayMode *> *)optionalModes
                         rotations:(uint64_t)rotations error:(NSError **)error;
@end

@interface SLVirtualDisplay : NSObject
- (instancetype)initWithConfiguration:(SLVirtualDisplayConfiguration *)configuration error:(NSError **)error;
- (BOOL)applySettings:(SLVirtualDisplaySettings *)settings error:(NSError **)error;
@property (readonly) CGDirectDisplayID displayID;
- (void)destroy;
@end
