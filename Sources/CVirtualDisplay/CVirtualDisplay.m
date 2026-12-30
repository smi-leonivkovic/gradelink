#import "CVirtualDisplay.h"

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)width
                       height:(uint32_t)height
                  refreshRate:(double)refreshRate
             transferFunction:(uint32_t)transferFunction;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(retain) NSArray *modes;
@property uint32_t hiDPI;
@end

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue;
@property(retain) NSString *name;
@property uint32_t maxPixelsWide, maxPixelsHigh, serialNum, productID, vendorID;
@property CGSize sizeInMillimeters;
@property CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

// Measured: 0 gives an 8-bit framebuffer without EDR headroom, 1 an HDR one
// that holds 10-bit codes exactly. Used for SDR as well, for that reason.
static const uint32_t kTransferFunctionHDR = 1;

@implementation GLVirtualDisplay {
    CGVirtualDisplay *_display;
}

- (instancetype)initWithName:(NSString *)name
                       width:(uint32_t)width
                      height:(uint32_t)height
                 refreshRate:(double)refreshRate
                      serial:(uint32_t)serial {
    self = [super init];
    if (!self) return nil;

    // Looked up at runtime, so a macOS that drops the API gives an error, not a launch crash.
    Class Descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class Settings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class Mode = NSClassFromString(@"CGVirtualDisplayMode");
    Class Display = NSClassFromString(@"CGVirtualDisplay");
    SEL modeInit = @selector(initWithWidth:height:refreshRate:transferFunction:);
    if (!Descriptor || !Settings || !Display || ![Mode instancesRespondToSelector:modeInit]) return nil;

    CGVirtualDisplayDescriptor *descriptor = [Descriptor new];
    descriptor.queue = dispatch_get_main_queue();
    descriptor.name = name;
    descriptor.maxPixelsWide = width;
    descriptor.maxPixelsHigh = height;
    descriptor.sizeInMillimeters = CGSizeMake(302, 196); // 14-inch MacBook Pro panel
    descriptor.vendorID = 0x474C;
    descriptor.productID = 0x0001;
    // macOS refuses a second display with the same serial, so the Studio's and a local one differ.
    descriptor.serialNum = serial;
    // P3-D65
    descriptor.redPrimary = CGPointMake(0.680, 0.320);
    descriptor.greenPrimary = CGPointMake(0.265, 0.690);
    descriptor.bluePrimary = CGPointMake(0.150, 0.060);
    descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

    _display = [[Display alloc] initWithDescriptor:descriptor];
    if (!_display) return nil;

    CGVirtualDisplaySettings *settings = [Settings new];
    settings.hiDPI = 0;
    settings.modes = @[ [[Mode alloc] initWithWidth:width
                                             height:height
                                        refreshRate:refreshRate
                                   transferFunction:kTransferFunctionHDR] ];
    if (![_display applySettings:settings]) return nil;
    return self;
}

- (CGDirectDisplayID)displayID {
    return _display.displayID;
}
@end
