#import "RSPortraitDisplay.h"
#include <TargetConditionals.h>

#if TARGET_OS_OSX

// Private CoreGraphics interfaces (macOS 11+). Looked up at runtime so a missing class
// fails softly instead of crashing at launch.
@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) dispatch_queue_t queue;
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (copy, nonatomic) void (^terminationHandler)(id, id);
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray *modes;
@property (nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly, nonatomic) unsigned int displayID;
@end

@implementation RSPortraitDisplay {
    id _display;
    BOOL _mirrored;
}

- (nullable instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height {
    self = [super init];
    if (!self) return nil;
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    if (!descriptorClass || !displayClass || !settingsClass || !modeClass) return nil;

    CGVirtualDisplayDescriptor *descriptor = [descriptorClass new];
    descriptor.queue = dispatch_get_main_queue();
    descriptor.name = @"RemoteSudo 세로 모니터";
    descriptor.maxPixelsWide = (unsigned int)width;
    descriptor.maxPixelsHigh = (unsigned int)height;
    // About 110 ppi, close to a desktop monitor, so macOS does not pick a HiDPI scale.
    descriptor.sizeInMillimeters = CGSizeMake(width * 25.4 / 110.0, height * 25.4 / 110.0);
    descriptor.vendorID = 0x5253; // "RS"
    descriptor.productID = 0x0001;
    descriptor.serialNum = 1;
    descriptor.terminationHandler = ^(id a, id b) {};

    CGVirtualDisplay *display = [[displayClass alloc] initWithDescriptor:descriptor];
    if (!display) return nil;
    CGVirtualDisplaySettings *settings = [settingsClass new];
    settings.hiDPI = 0;
    settings.modes = @[[[modeClass alloc] initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:60]];
    if (![display applySettings:settings]) return nil;
    _display = display;
    _displayID = display.displayID;
    return self;
}

- (BOOL)isOnline {
    if (!_display) return NO;
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) return NO;
    for (uint32_t i = 0; i < count; i++) if (ids[i] == _displayID) return YES;
    return NO;
}

- (BOOL)configureMirroring:(BOOL)mirror {
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) return NO;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return NO;
    for (uint32_t i = 0; i < count; i++) {
        if (ids[i] == _displayID) continue;
        CGConfigureDisplayMirrorOfDisplay(config, ids[i], mirror ? _displayID : kCGNullDirectDisplay);
    }
    // App-only: macOS undoes the mirroring by itself if this process exits.
    return CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly) == kCGErrorSuccess;
}

- (BOOL)mirrorOtherDisplays {
    if (!self.isOnline) return NO;
    _mirrored = [self configureMirroring:YES];
    return _mirrored;
}

- (void)invalidate {
    if (_mirrored) {
        [self configureMirroring:NO];
        _mirrored = NO;
    }
    _display = nil;
}

- (void)dealloc {
    [self invalidate];
}

@end

#endif
