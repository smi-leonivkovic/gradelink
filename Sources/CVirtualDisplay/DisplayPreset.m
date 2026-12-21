#import "DisplayPreset.h"
#import <dlfcn.h>

@interface MPDisplayPreset : NSObject
@property(readonly) NSString *presetName;
@property(readonly) BOOL isValid;
@end

@interface MPDisplay : NSObject
@property(readonly) int displayID;
@property(readonly) NSArray<MPDisplayPreset *> *presets;
- (MPDisplayPreset *)activePreset;
- (BOOL)setActivePreset:(MPDisplayPreset *)preset;
@end

@interface MPDisplayMgr : NSObject
@property(readonly) NSArray<MPDisplay *> *displays;
@end

static MPDisplay *FindDisplay(CGDirectDisplayID display) {
    dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_NOW);
    MPDisplayMgr *manager = [NSClassFromString(@"MPDisplayMgr") new];
    if (![manager respondsToSelector:@selector(displays)]) return nil;
    for (MPDisplay *candidate in manager.displays) {
        if ((CGDirectDisplayID)candidate.displayID == display && [candidate respondsToSelector:@selector(setActivePreset:)] &&
            [candidate respondsToSelector:@selector(presets)] && [candidate respondsToSelector:@selector(activePreset)]) {
            return candidate;
        }
    }
    return nil;
}

NSString *GLActiveDisplayPreset(CGDirectDisplayID display) {
    return FindDisplay(display).activePreset.presetName;
}

BOOL GLSetDisplayPreset(CGDirectDisplayID display, NSString *text) {
    MPDisplay *target = FindDisplay(display);
    for (MPDisplayPreset *preset in target.presets) {
        if (preset.isValid && [preset.presetName containsString:text]) return [target setActivePreset:preset];
    }
    return NO;
}
