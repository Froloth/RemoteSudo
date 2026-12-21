#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// A temporary virtual monitor that every physical display mirrors, so macOS Screen Sharing
/// sends only this one screen. Uses the private `CGVirtualDisplay` API from CoreGraphics.
/// The monitor disappears on `-invalidate`, on dealloc, or when the process exits.
/// Use on the main thread only.
@interface RSPortraitDisplay : NSObject

/// Returns nil when this macOS does not provide `CGVirtualDisplay` or refuses the mode.
- (nullable instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly) CGDirectDisplayID displayID;
/// YES once the virtual monitor appears in the online display list.
@property (nonatomic, readonly, getter=isOnline) BOOL online;

/// Makes every other online display mirror the virtual monitor for this process only.
- (BOOL)mirrorOtherDisplays;
/// Stops mirroring and removes the virtual monitor. Safe to call more than once.
- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
