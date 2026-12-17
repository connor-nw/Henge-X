// SPDX-License-Identifier: GPL-2.0-or-later
/* A finger's touch made by the app itself, as UIKit's test tools make them (KIF's way: a UITouch and its UIEvent
   with the IOHIDEvent iOS reads, sent through UIApplication). The desk's pointer clicks this way in the browser's
   pages, which take touches only (WKWebView): a real touch for WebKit, so links, buttons, fields and videos answer as
   to a finger. Private UIKit and IOKit calls, each looked up first: `available` says whether this iOS has them. */
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface HengeTouch : NSObject
/// This iOS has every call a touch needs.
+ (BOOL)available;
/// What this iOS lacks of it, for the log ("" when nothing).
+ (NSString *)missing;
/// A finger put down at a point of a view (its points), on the view a hit test finds there; nil if it can't be made.
+ (nullable instancetype)touchAt:(CGPoint)point inView:(UIView *)view NS_SWIFT_NAME(touchAt(_:in:));
/// The finger moved to a point of the same view.
- (void)moveTo:(CGPoint)point;
/// The finger lifted where it is.
- (void)end;
/// The touch called off (iOS's own when a gesture takes over): nothing is tapped.
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
