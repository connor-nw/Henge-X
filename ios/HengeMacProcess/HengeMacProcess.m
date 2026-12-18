// SPDX-License-Identifier: GPL-2.0-or-later
/* Henge X's second process for Mac apps (experimental).

   A Mac app opened the usual way runs inside Henge X itself: one per launch, sharing Henge X's memory and address
   space. This app extension is a process of its own, started the way Henge X starts its JIT helper (MacProcess.swift),
   and iOS gives it as much as Henge X: 6140 MB before jetsam and 64 GB of address space (measured on an iPhone Duo,
   iOS 27.3, 2026-12-14). One per Mac app makes a desktop with several Mac apps at once.

   What makes it work (both verified on the iPhone Duo on 2026-12-14):
     - executable memory: Henge X's JIT helper attaches to this process as it does to Henge X, and grants it a region
       (henge-ios-jit.c, compiled in here too);
     - what it draws shows in Henge X: its layers go in a Core Animation context of its own, which Henge X hosts
       (CALayerHost) with the context's id.

   Henge X listens on a loopback port, passed in the request's item with the app to open. This process connects twice:
   a control connection ("hello <pid>" first), and one that becomes its stderr ("stderr" first), so everything the
   translation layer and the app log, a fatal signal's report included, lands in Henge X's log as it is written.
   On the control connection this process sends "context <id>", "status <text>", "jit ok" or "jit failed", and
   "log <text>"; Henge X sends the input: "mouse <type> <x> <y> <clicks> <flags>", "scroll <x> <y> <dx> <dy> <phase>",
   "key <down> <code> <flags> <chars as hex>", all in the Mac's screen (points, origin at the bottom left), and
   "quit". The process ends when Henge X closes the connection.

   Without an app in the request, it shows a panel instead (Settings > Mac Apps > Test a separate process). */
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <libkern/OSCacheControl.h>
#include <os/proc.h>
#include <stdatomic.h>
#include <unistd.h>

#import "../HengeProcessLink/HengeProcessLink.h"
#include "../Henge/Native/henge-ios-jit.h"
#include "../Henge/Native/henge-tl.h" /* henge-tl-app.m: the Mac app's side, as MacScreen.swift calls it in Henge X */

HengeDualMapping *henge_ios_jit_get_mapping(void); /* henge-ios-jit.c: the region henge_ios_jit_prewarm holds */

/* What henge-tl-app.m asks of Henge X's Mac engine (henge-vm.c), which this process does not have: no Mac runs here. */
_Atomic int henge_tl_ran;
int henge_vm_state(void) { return 0; }

#define say hpl_say
#define status hpl_status
#define send_line hpl_send_line

/* ---- what this process shows in Henge X ---- */

static CALayer *g_root;        /* the context's layer: the panel, or the Mac's screen */
static CATextLayer *g_text;    /* the panel's text */
static NSMutableArray<CALayer *> *g_holders;

static uint32_t show(CALayer *root) {
    g_root = root;
    return hpl_show(root);
}

static CALayer *panel(NSString *text) {
    CALayer *panel = [CALayer layer];
    panel.frame = CGRectMake(0, 0, 480, 270);
    panel.backgroundColor = [UIColor colorWithRed:0.47 green:0.56 blue:0.67 alpha:1].CGColor;
    panel.cornerRadius = 16;
    CATextLayer *t = [CATextLayer layer];
    t.frame = CGRectInset(panel.bounds, 24, 24);
    t.contentsScale = 3; /* the iPhone's and an external display's scale alike */
    t.fontSize = 22;
    t.wrapped = YES;
    t.foregroundColor = UIColor.whiteColor.CGColor;
    t.string = text;
    [panel addSublayer:t];
    g_text = t;
    return panel;
}

static void set_panel_text(NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!g_text) return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        g_text.string = text;
        [CATransaction commit];
        [CATransaction flush];
    });
}

/* The Mac's screen: every window the app shows at its place, back to front, as Henge X's MacScreenUIView places them
   for an app inside Henge X (the screen is flipped: the Mac's origin is at the bottom left). Main thread: Henge's
   AppKit calls this when a window changes. */
static NSString *g_windows_line; /* the last "windows" line sent */
static void windows_changed(void) {
    if (!g_root) return;
    NSMutableString *line = [NSMutableString stringWithString:@"windows"];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *h in g_holders) [h removeFromSuperlayer];
    [g_holders removeAllObjects];
    int count = henge_tl_app_window_count();
    for (int i = 0; i < count; i++) {
        CALayer *root = (__bridge CALayer *)henge_tl_app_window_layer(i);
        double x = 0, y = 0, w = 0, h = 0;
        if (!root || henge_tl_app_window_frame(i, &x, &y, &w, &h)) continue;
        CALayer *holder = [CALayer layer];
        holder.anchorPoint = CGPointZero;
        holder.frame = CGRectMake(round(x), round(y), w, h); /* whole points: a window's pixels stay on the screen's */
        [line appendFormat:@" %.0f %.0f %.0f %.0f %d", round(x), round(y), w, h, henge_tl_app_window_titled(i)];
        [root removeFromSuperlayer];
        [holder addSublayer:root];
        [g_root addSublayer:holder];
        [g_holders addObject:holder];
    }
    [CATransaction commit];
    /* Where the app's windows are, for Henge X's desktop (Bureau.swift): which app a click is for. */
    if (![line isEqualToString:g_windows_line]) {
        g_windows_line = line;
        send_line(line);
    }
}

/* A picture of the Mac's screen for Henge X's desktop (BureauRemote: what Claude sees): Henge X cannot take one of
   the context it hosts (a picture of its own views leaves it out), so this process renders its own layers, one point
   to a pixel, clear where no window is, to a PNG at the path Henge X gives (the app group's container). Main thread.
   A window whose contents are an IOSurface shown as it is (4K and up, HKSurface.m) comes out empty. */
static void snapshot_to(NSString *path) {
    BOOL ok = NO;
    if (g_root) {
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = 1;
        format.opaque = NO;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:g_root.bounds.size format:format];
        CGFloat h = g_root.bounds.size.height;
        UIImage *image = [r imageWithActions:^(UIGraphicsImageRendererContext *c) {
            /* The screen layer is flipped (the Mac's way up): rendered as it is, it came out upside down. */
            CGContextTranslateCTM(c.CGContext, 0, h);
            CGContextScaleCTM(c.CGContext, 1, -1);
            [g_root renderInContext:c.CGContext];
        }];
        ok = [UIImagePNGRepresentation(image) writeToFile:path atomically:YES];
    }
    send_line([NSString stringWithFormat:@"snapshot %d %@", ok, path]);
}

/* ---- executable memory ---- */

/* The region the JIT helper granted runs code written here: a second check after henge-ios-jit.c's own, at another
   place in the region, so a pass cannot come from code left by the first. */
static BOOL run_written_code(void) {
    HengeDualMapping *m = henge_ios_jit_get_mapping();
    if (!m || !m->rw_addr || m->size < 2 * 16384) return NO;
    static const uint32_t code[2] = {0x52800f60u /* movz w0, #123 */, 0xD65F03C0u /* ret */};
    size_t at = 16384;
    memcpy(m->rw_addr + at, code, sizeof code);
    sys_icache_invalidate(m->rx_addr + at, sizeof code);
    int (*fn)(void) = (int (*)(void))(void *)(m->rx_addr + at);
    return fn() == 123;
}

/* Waits for Henge X's JIT helper (Henge X asks it to attach once it has this process's pid), takes a region of
   `bytes` and lets the debugger go. */
static BOOL take_jit(size_t bytes) {
    CFAbsoluteTime waited = CFAbsoluteTimeGetCurrent();
    if (!hpl_wait_for_debugger(90)) {
        say(@"JIT: no debugger attached within 90 s");
        send_line(@"jit failed");
        return NO;
    }
    say(@"JIT: debugger attached after %.0f ms", (CFAbsoluteTimeGetCurrent() - waited) * 1000);
    BOOL held = henge_ios_jit_prewarm(bytes);
    BOOL ran = held && run_written_code();
    say(@"JIT: region of %zu MB %s; code written here %s", bytes >> 20, held ? "held" : "NOT held",
        ran ? "ran (returned 123)" : "did not run");
    henge_ios_jit_detach();
    say(@"JIT: debugger let go; %llu MB available before jetsam", (unsigned long long)(os_proc_available_memory() >> 20));
    send_line(ran ? @"jit ok" : @"jit failed");
    return ran;
}

/* ---- input from Henge X ---- */

/* "mouse <type> <x> <y> <clicks> <flags>", "scroll <x> <y> <dx> <dy> <phase>", "key <down> <code> <flags> <chars as
   hex>", in the Mac's screen (points, origin at the bottom left). */
static void handle(NSArray<NSString *> *f) {
    NSString *cmd = f.firstObject;
    if ([cmd isEqualToString:@"mouse"] && f.count >= 6) {
        int type = f[1].intValue, clicks = f[4].intValue;
        double x = f[2].doubleValue, y = f[3].doubleValue;
        unsigned long flags = strtoul(f[5].UTF8String, NULL, 10);
        hpl_on_main(^{ henge_tl_app_mouse(type, x, y, clicks, flags); });
    } else if ([cmd isEqualToString:@"scroll"] && f.count >= 6) {
        double x = f[1].doubleValue, y = f[2].doubleValue, dx = f[3].doubleValue, dy = f[4].doubleValue;
        int phase = f[5].intValue;
        hpl_on_main(^{ henge_tl_app_scroll(x, y, dx, dy, phase); });
    } else if ([cmd isEqualToString:@"key"] && f.count >= 4) {
        int down = f[1].intValue;
        unsigned short code = (unsigned short)f[2].intValue;
        unsigned long flags = strtoul(f[3].UTF8String, NULL, 10);
        NSString *chars = f.count >= 5 ? hpl_from_hex(f[4]) : @"";
        hpl_on_main(^{ henge_tl_app_key(down, code, chars.UTF8String, flags); });
    } else if ([cmd isEqualToString:@"winorigin"] && f.count >= 4) {
        /* Henge X's desktop moves a window by the title bar it draws (the "windows" line's index). */
        int i = f[1].intValue;
        double x = f[2].doubleValue, y = f[3].doubleValue;
        hpl_on_main(^{ henge_tl_app_window_set_origin(i, x, y); });
    } else if ([cmd isEqualToString:@"snapshot"] && f.count >= 2) {
        NSString *path = [[f subarrayWithRange:NSMakeRange(1, f.count - 1)] componentsJoinedByString:@" "];
        hpl_on_main(^{ snapshot_to(path); });
    } else if ([cmd isEqualToString:@"winframe"] && f.count >= 7) {
        /* Resized by the desktop, or made full screen (the last field: past the visible frame). */
        int i = f[1].intValue, free_frame = f[6].intValue;
        double x = f[2].doubleValue, y = f[3].doubleValue, w = f[4].doubleValue, h = f[5].doubleValue;
        hpl_on_main(^{ henge_tl_app_window_set_frame(i, x, y, w, h, free_frame); });
    } else if ([cmd isEqualToString:@"winclose"] && f.count >= 2) {
        int i = f[1].intValue;
        hpl_on_main(^{ henge_tl_app_window_close(i); });
    }
}

static void read_input(void) { hpl_read_input(^(NSArray<NSString *> *f) { handle(f); }); }

static void app_finished(int rc) {
    say(@"the app's main returned %d", rc);
    status([NSString stringWithFormat:@"The app ended (code %d).", rc]);
}

/* ---- the process ---- */

static void run(NSDictionary *info) {
    if (!hpl_connect([info[@"port"] intValue])) return;
    pid_t pid = getpid();
    henge_ios_jit_install_trap_handler();
    say(@"started: pid %d, %llu MB available before jetsam, debugged: %s", pid,
        (unsigned long long)(os_proc_available_memory() >> 20), hpl_debugged() ? "yes" : "no");
    NSString *app = info[@"app"];

    if (!app.length) { /* the test: a panel, and JIT */
        __block uint32_t contextID = 0;
        dispatch_sync(dispatch_get_main_queue(), ^{
            contextID = show(panel([NSString stringWithFormat:@"Separate process\npid %d\n\nWaiting for JIT…", pid]));
        });
        send_line([NSString stringWithFormat:@"context %u", contextID]);
        BOOL ok = take_jit((size_t)64 << 20);
        set_panel_text([NSString stringWithFormat:@"Separate process\npid %d\n\nJIT: %@\n%llu MB available", pid,
                                                  ok ? @"works" : @"FAILED", (unsigned long long)(os_proc_available_memory() >> 20)]);
        read_input();
        return;
    }

    double width = [info[@"width"] doubleValue], height = [info[@"height"] doubleValue], scale = [info[@"scale"] doubleValue];
    size_t jitBytes = (size_t)[info[@"jitMB"] unsignedLongLongValue] << 20;
    BOOL readable = access(app.fileSystemRepresentation, R_OK) == 0;
    /* On Henge X's desktop: a home shared by every app and by Files (the app group's Home), and the screen's edges
       the desktop keeps (its menu bar, its Dock), which the app's windows stay out of (NSScreen's visibleFrame). */
    NSString *home = info[@"home"];
    if ([home isKindOfClass:NSString.class] && home.length) {
        for (NSString *sub in @[ @"Downloads", @"Documents", @"Desktop", @"Library" ])
            [NSFileManager.defaultManager createDirectoryAtPath:[home stringByAppendingPathComponent:sub]
                                    withIntermediateDirectories:YES attributes:nil error:NULL];
        setenv("HOME", home.fileSystemRepresentation, 1);
        setenv("CFFIXED_USER_HOME", home.fileSystemRepresentation, 1);
        NSArray *downloads = NSSearchPathForDirectoriesInDomains(NSDownloadsDirectory, NSUserDomainMask, YES);
        say(@"home: %@ (NSHomeDirectory %@, downloads %@)", home, NSHomeDirectory(), downloads.firstObject);
    }
    NSString *insets = info[@"insets"];
    if ([insets isKindOfClass:NSString.class] && insets.length) setenv("HENGE_VISIBLE_INSETS", insets.UTF8String, 1);
    say(@"app: %@ (%s), screen %.0fx%.0f pt at %.1fx, JIT region %zu MB", app, readable ? "readable" : "NOT readable here",
        width, height, scale, jitBytes >> 20);
    status(@"Turning on JIT…");
    if (!take_jit(jitBytes)) {
        status(@"JIT could not be turned on in the app's process.");
        read_input();
        return;
    }

    /* The Mac's screen, shown in Henge X before the app draws anything into it. */
    __block uint32_t contextID = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        CALayer *screen = [CALayer layer];
        screen.anchorPoint = CGPointZero;
        screen.bounds = CGRectMake(0, 0, width, height);
        screen.geometryFlipped = YES; /* the Mac's way up, as Henge X's stage */
        g_holders = [NSMutableArray array];
        contextID = show(screen);
    });
    send_line([NSString stringWithFormat:@"context %u", contextID]);

    status(@"Loading…");
    henge_tl_app_set_screen(width, height, scale);
    henge_tl_app_on_change(windows_changed);
    char err[512] = {0};
    if (henge_tl_app_load(app.fileSystemRepresentation, err, sizeof err)) {
        say(@"could not load %@: %s", app, err);
        // On the desk, the app's name instead of the loader's whole paths, so the line fits.
        NSString *why = [NSString stringWithUTF8String:err] ?: @"";
        NSString *name = app.lastPathComponent.stringByDeletingPathExtension;
        why = [why stringByReplacingOccurrencesOfString:[app stringByAppendingString:@"/Contents/MacOS/"] withString:@""];
        why = [why stringByReplacingOccurrencesOfString:[app stringByAppendingString:@"/"] withString:@""];
        why = [why stringByReplacingOccurrencesOfString:app withString:name];
        status([NSString stringWithFormat:@"Could not open it: %@", why]);
        read_input();
        return;
    }
    status(@"Starting…");
    dispatch_async(dispatch_get_main_queue(), ^{ henge_tl_app_run_soon(app_finished); });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{ status(@""); });
    read_input();
}

/* NSExtensionPrincipalClass (Info.plist). A view controller, which Henge X asks iOS for and keeps shown, as small as a
   point and clear: what the app draws still goes to Henge X through the Core Animation context above, but a process
   with a view on screen is in the foreground, and only a process in the foreground may play sound (2026-12-15: a
   request alone, with no view, got "Session activation failed" and AudioUnitInitialize '!pla', no sound on YouTube in
   Helium; World of Warcraft's process, a view controller shown in Henge X, plays). A request without a view no
   longer reaches a view controller, so Henge X always asks for the view. The request stays open while this runs. */
@interface HengeMacProcessHandler : UIViewController <NSExtensionRequestHandling>
@end

@implementation HengeMacProcessHandler
- (void)loadView {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 2, 2)];
    v.backgroundColor = UIColor.clearColor;
    v.userInteractionEnabled = NO;
    self.view = v;
}

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    [super beginRequestWithExtensionContext:context];
    static NSExtensionContext *keep;
    keep = context;
    NSDictionary *info = ((NSExtensionItem *)context.inputItems.firstObject).userInfo[@"henge-mac-process"];
    if (![info isKindOfClass:NSDictionary.class] || [info[@"port"] intValue] <= 0) {
        NSLog(@"[HengeMacProcess] started without a port");
        return;
    }
    [NSThread detachNewThreadWithBlock:^{ run(info); }];
}
@end
