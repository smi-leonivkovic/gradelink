// Private CoreGraphics API, read from the Objective-C runtime on macOS 27.2.
// Same classes DeskPad (MIT) uses, plus transferFunction, which DeskPad doesn't.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Owns a virtual display. The display disappears when this object is released.
@interface GLVirtualDisplay : NSObject
@property(nonatomic, readonly) CGDirectDisplayID displayID;
- (nullable instancetype)initWithName:(NSString *)name
                                width:(uint32_t)width
                               height:(uint32_t)height
                          refreshRate:(double)refreshRate
                               serial:(uint32_t)serial;
@end

NS_ASSUME_NONNULL_END
