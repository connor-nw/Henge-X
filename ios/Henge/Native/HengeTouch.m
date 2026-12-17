// SPDX-License-Identifier: GPL-2.0-or-later
/* See HengeTouch.h. The IOHIDEvent calls are IOKit's (private on iOS, found with dlsym); the UITouch and UIEvent
   setters are UIKit's own, the ones KIF uses. Their prototypes follow IOHIDFamily's open headers (IOHIDEvent.h,
   IOHIDEventTypes.h): boolean_t is an int, IOHIDFloat a double on 64-bit, AbsoluteTime 64 bits. */
#import "HengeTouch.h"
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <objc/message.h>

typedef struct __IOHIDEvent *HengeHIDEventRef;

static HengeHIDEventRef (*hid_digitizer)(CFAllocatorRef, uint64_t, uint32_t type, uint32_t index, uint32_t identity,
                                         uint32_t eventMask, uint32_t buttonMask, double x, double y, double z,
                                         double tipPressure, double barrelPressure, int range, int touch, uint32_t options);
static HengeHIDEventRef (*hid_finger)(CFAllocatorRef, uint64_t, uint32_t index, uint32_t identity, uint32_t eventMask,
                                      double x, double y, double z, double tipPressure, double twist, double minorRadius,
                                      double majorRadius, double quality, double density, double irregularity, int range,
                                      int touch, uint32_t options);
static void (*hid_append)(HengeHIDEventRef, HengeHIDEventRef, uint32_t);
static void (*hid_set_integer)(HengeHIDEventRef, uint32_t field, long value);

enum {
    kHandTransducer = 3,                       // kIOHIDDigitizerTransducerTypeHand
    kEventRange = 1 << 0,                      // kIOHIDDigitizerEventRange
    kEventTouch = 1 << 1,                      // kIOHIDDigitizerEventTouch
    kEventPosition = 1 << 2,                   // kIOHIDDigitizerEventPosition
    kFieldDisplayIntegrated = (11 << 16) | 25, // kIOHIDEventFieldDigitizerIsDisplayIntegrated
};

static BOOL resolved, usable;
static NSString *missing = @"";
/// UITouch's setter for its IOHIDEvent: its name has changed case over the years.
static SEL touchHIDSetter;

static void resolve(void) {
    if (resolved) return;
    resolved = YES;
    dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    hid_digitizer = dlsym(RTLD_DEFAULT, "IOHIDEventCreateDigitizerEvent");
    hid_finger = dlsym(RTLD_DEFAULT, "IOHIDEventCreateDigitizerFingerEventWithQuality");
    hid_append = dlsym(RTLD_DEFAULT, "IOHIDEventAppendEvent");
    hid_set_integer = dlsym(RTLD_DEFAULT, "IOHIDEventSetIntegerValue");
    NSMutableArray *gone = [NSMutableArray array];
    if (!hid_digitizer) [gone addObject:@"IOHIDEventCreateDigitizerEvent"];
    if (!hid_finger) [gone addObject:@"IOHIDEventCreateDigitizerFingerEventWithQuality"];
    if (!hid_append) [gone addObject:@"IOHIDEventAppendEvent"];
    if (!hid_set_integer) [gone addObject:@"IOHIDEventSetIntegerValue"];
    UITouch *t = [UITouch new];
    for (NSString *name in @[@"setWindow:", @"setView:", @"setPhase:", @"setTimestamp:", @"_setLocationInWindow:resetPrevious:"]) {
        if (![t respondsToSelector:NSSelectorFromString(name)]) [gone addObject:[@"UITouch " stringByAppendingString:name]];
    }
    for (NSString *name in @[@"_setHidEvent:", @"_setHIDEvent:", @"setHidEvent:"]) {
        if ([t respondsToSelector:NSSelectorFromString(name)]) { touchHIDSetter = NSSelectorFromString(name); break; }
    }
    if (!touchHIDSetter) [gone addObject:@"UITouch _setHidEvent:"];
    if (![UIApplication.sharedApplication respondsToSelector:NSSelectorFromString(@"_touchesEvent")]) [gone addObject:@"UIApplication _touchesEvent"];
    for (NSString *name in @[@"_clearTouches", @"_setHIDEvent:", @"_addTouch:forDelayedDelivery:"]) {
        if (![UIEvent instancesRespondToSelector:NSSelectorFromString(name)]) {
            Class touches = NSClassFromString(@"UITouchesEvent");
            if (!touches || ![touches instancesRespondToSelector:NSSelectorFromString(name)]) [gone addObject:[@"UIEvent " stringByAppendingString:name]];
        }
    }
    missing = [gone componentsJoinedByString:@", "];
    usable = gone.count == 0;
}


static void call_object(id target, NSString *name, id value) {
    SEL s = NSSelectorFromString(name);
    if ([target respondsToSelector:s]) ((void (*)(id, SEL, id))objc_msgSend)(target, s, value);
}

static void call_bool(id target, NSString *name, BOOL value) {
    SEL s = NSSelectorFromString(name);
    if ([target respondsToSelector:s]) ((void (*)(id, SEL, BOOL))objc_msgSend)(target, s, value);
}

static void call_integer(id target, NSString *name, NSInteger value) {
    SEL s = NSSelectorFromString(name);
    if ([target respondsToSelector:s]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(target, s, value);
}

static void place(UITouch *touch, CGPoint inWindow, BOOL resetPrevious) {
    ((void (*)(id, SEL, double))objc_msgSend)(touch, @selector(setTimestamp:), NSProcessInfo.processInfo.systemUptime);
    ((void (*)(id, SEL, CGPoint, BOOL))objc_msgSend)(touch, NSSelectorFromString(@"_setLocationInWindow:resetPrevious:"),
                                                     inWindow, resetPrevious);
}

/// The hand and its one finger, where the touch is and in its phase.
static HengeHIDEventRef hand_event(UITouch *touch) {
    uint64_t now = mach_absolute_time();
    HengeHIDEventRef hand = hid_digitizer(kCFAllocatorDefault, now, kHandTransducer, 0, 0, kEventTouch, 0, 0, 0, 0, 0, 0,
                                          0, 1, 0);
    hid_set_integer(hand, kFieldDisplayIntegrated, 1);
    UITouchPhase phase = touch.phase;
    uint32_t mask = phase == UITouchPhaseMoved ? kEventPosition : (kEventRange | kEventTouch);
    int down = phase == UITouchPhaseEnded || phase == UITouchPhaseCancelled ? 0 : 1;
    CGPoint p = [touch locationInView:touch.window];
    HengeHIDEventRef finger = hid_finger(kCFAllocatorDefault, now, 1, 2, mask, p.x, p.y, 0, 0, 0, 5, 5, 1, 1, 1, down,
                                         down, 0);
    hid_set_integer(finger, kFieldDisplayIntegrated, 1);
    hid_append(hand, finger, 0);
    CFRelease(finger);
    return hand;
}

@implementation HengeTouch {
    UITouch *_touch;
    UIView *_view;
}

+ (BOOL)available {
    resolve();
    return usable;
}

+ (NSString *)missing {
    resolve();
    return missing;
}

+ (instancetype)touchAt:(CGPoint)point inView:(UIView *)view {
    if (![self available] || !view.window) return nil;
    UIWindow *window = view.window;
    UIView *target = [view hitTest:point withEvent:nil] ?: view;
    UITouch *t = [UITouch new];
    @try {
        call_object(t, @"setWindow:", window); // first: it clears the rest
        call_integer(t, @"setTapCount:", 1);
        place(t, [view convertPoint:point toView:window], YES);
        call_object(t, @"setView:", target);
        call_integer(t, @"setPhase:", UITouchPhaseBegan);
        call_bool(t, @"_setIsTapToClick:", NO);
        call_bool(t, @"setIsTap:", YES);
        call_object(t, @"setGestureView:", target);
    } @catch (NSException *e) {
        NSLog(@"[desk] HengeTouch: the touch couldn't be made (%@)", e.reason);
        return nil;
    }
    HengeTouch *h = [HengeTouch new];
    h->_touch = t;
    h->_view = view;
    [h send];
    return h;
}

- (void)send {
    UIApplication *app = UIApplication.sharedApplication;
    @try {
        UIEvent *event = ((id (*)(id, SEL))objc_msgSend)(app, NSSelectorFromString(@"_touchesEvent"));
        ((void (*)(id, SEL))objc_msgSend)(event, NSSelectorFromString(@"_clearTouches"));
        HengeHIDEventRef hid = hand_event(_touch);
        ((void (*)(id, SEL, HengeHIDEventRef))objc_msgSend)(_touch, touchHIDSetter, hid);
        ((void (*)(id, SEL, HengeHIDEventRef))objc_msgSend)(event, NSSelectorFromString(@"_setHIDEvent:"), hid);
        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(event, NSSelectorFromString(@"_addTouch:forDelayedDelivery:"), _touch, NO);
        [app sendEvent:event];
        CFRelease(hid);
    } @catch (NSException *e) {
        NSLog(@"[desk] HengeTouch: the event couldn't be sent (%@)", e.reason);
    }
}

- (void)moveTo:(CGPoint)point {
    if (!_touch || !_view.window) return;
    place(_touch, [_view convertPoint:point toView:_view.window], NO);
    call_integer(_touch, @"setPhase:", UITouchPhaseMoved);
    call_bool(_touch, @"setIsTap:", NO);
    [self send];
}

- (void)end {
    if (!_touch) return;
    ((void (*)(id, SEL, double))objc_msgSend)(_touch, @selector(setTimestamp:), NSProcessInfo.processInfo.systemUptime);
    call_integer(_touch, @"setPhase:", UITouchPhaseEnded);
    [self send];
    _touch = nil;
}

- (void)cancel {
    if (!_touch) return;
    ((void (*)(id, SEL, double))objc_msgSend)(_touch, @selector(setTimestamp:), NSProcessInfo.processInfo.systemUptime);
    call_integer(_touch, @"setPhase:", UITouchPhaseCancelled);
    [self send];
    _touch = nil;
}

@end
