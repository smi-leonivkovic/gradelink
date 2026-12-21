// Reference modes of the XDR panel, through the private MonitorPanel framework
// that System Settings uses.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Name of the active preset, or nil when the display has none.
NSString *_Nullable GLActiveDisplayPreset(CGDirectDisplayID display);
/// Activates the first valid preset whose name contains `text`.
BOOL GLSetDisplayPreset(CGDirectDisplayID display, NSString *text);

NS_ASSUME_NONNULL_END
