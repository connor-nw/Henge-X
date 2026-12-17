// Henge X: the hosted mode. #included last in the generated libspAppKit.m, after spkeyboard.m, so it
// reaches the other files' statics. Not part of Slashplayed: added for Henge X (third_party/slashplayed/README.md).
//
// Henge X runs the client in an app extension's process (ios/HengeWoWProcess), beside its own app. That
// process's UIKit is already up (NSExtensionMain started it), and it has no scene: what it shows goes in a Core
// Animation context of its own, which Henge X hosts in its window, and its input comes from Henge X. So, once
// the process calls sp_hosted_begin (on the main thread, before it loads the client):
// - sp_window is a UIKit window with no scene, the size Henge X gives, made at once, so the loading screen is
//   up before the client loads; its layer goes to the process (`show`), which puts it in that context;
// - the client's event pumping runs the main run loop for one turn in place (sp_hosted_pump), where
//   Slashplayed's own launch switches to UIKit's coroutine: the client already runs inside the main run loop
//   (the process calls its main from a run loop timer), so UIKit's work, Henge X's input and Core Animation's
//   commits happen in that turn;
// - Henge X's pointer, buttons, scrolling and keys come in as AppKit points and Mac key codes
//   (sp_hosted_mouse, sp_hosted_scroll, sp_hosted_key), on the main thread, and go to the client's event
//   queue the way spevent.m's UIKit input does.

static void (*sp_hosted_show)(void *layer);
static CGSize sp_hosted_size;

// The window and its root view (spevent.m's input view, which takes no UIKit input here), shown.
static void sp_hosted_window(void) {
    if (sp_window) return;
    CGRect frame = CGRectMake(0, 0, sp_hosted_size.width, sp_hosted_size.height);
    sp_window = [[UIWindow alloc] initWithFrame:frame];
    UIViewController *vc = sp_make_root_view_controller();
    vc.view.backgroundColor = UIColor.blackColor;
    sp_window.rootViewController = vc;
    vc.view.frame = frame;
    sp_window.hidden = NO;
    [sp_window layoutIfNeeded];
    sp_scene_active = YES;
    [NSClassFromString(@"CATransaction") flush];
    if (sp_hosted_show) sp_hosted_show((__bridge void *)sp_window.layer);
    sp_stub_log([NSString stringWithFormat:@"hosted: a %gx%g pt window with no scene, shown by the host",
                 frame.size.width, frame.size.height].UTF8String);
    sp_window_scene_connected();  // a layer the client set before (none: the window comes first here)
    sp_loading_attach();          // the loading screen, when the launcher asked for it first
}

// The process's own scene (Henge X shows the process's view controller, as a host shows a share extension's,
// 2026-12-14): the window is made in that scene, as spuikit.m makes it in the app's, so UIKit gives its root view
// (spevent.m's input view) the touches, the pointer, the keys and GCMouse itself, as in Slashplayed. On the main
// thread, before the client loads. The client's event pumping still turns the main run loop in place.
__attribute__((visibility("default"))) void sp_hosted_begin_scene(UIWindowScene *scene) {
    sp_hosted = YES;
    if (sp_window) return;
    sp_window = [[UIWindow alloc] initWithWindowScene:scene];
    UIViewController *vc = sp_make_root_view_controller();
    vc.view.backgroundColor = UIColor.blackColor;
    sp_window.rootViewController = vc;
    [sp_window makeKeyAndVisible];
    sp_scene_active = YES;
    sp_stub_log([NSString stringWithFormat:@"hosted: a window in the process's own scene (%@), %gx%g pt",
                 NSStringFromClass(scene.class), sp_window.bounds.size.width, sp_window.bounds.size.height].UTF8String);
    sp_window_scene_connected();
    sp_loading_attach();
}

// The host's keyboard (spkeyboard.m): told when one of the game's text boxes gains or loses focus.
__attribute__((visibility("default"))) void sp_hosted_set_keyboard(void (*cb)(int, double, double, double, double)) {
#if !TARGET_OS_VISION
    sp_hosted_keyboard = cb;
#endif
}

// The window's root view controller (spevent.m's), for a screen the process presents over the game's window
// before the client loads (the sign-in).
__attribute__((visibility("default"))) UIViewController *sp_hosted_root(void) {
    return sp_window.rootViewController;
}

// The process (on the main thread, before it loads the client): the hosted mode, with the window's size in
// points and what shows its layer.
__attribute__((visibility("default"))) void sp_hosted_begin(double width, double height, void (*show)(void *layer)) {
    sp_hosted = YES;
    sp_hosted_size = CGSizeMake(width, height);
    sp_hosted_show = show;
    sp_hosted_window();
}

// spuikit.m's sp_uikit_start, hosted: what it starts besides UIKit (the stall watch, the stats).
static void sp_hosted_start(void) {
    pthread_t watcher;
    pthread_create(&watcher, NULL, sp_stall_watch, (void *)(uintptr_t)mach_thread_self());
    sp_stats_start();
    sp_hosted_window();
    sp_stub_log("hosted: the client has NSApp; it pumps the main run loop in place");
}

// spuikit.m's sp_uikit_pump, hosted, nested in the client's run loop turn (the client runs in a run loop timer's
// callout): as spuikit.m's coroutine does, one run loop iteration until the loop would sleep, so everything that is
// pending is handled, the touches and the pointer with the rest. With wait, it may first sleep until something
// arrives, for at most a frame's time. One source per pump (the first way, 2026-12-14) left touches waiting behind
// the main queue's work and the frame's own sources, a frame at a time: the camera turned unevenly under a finger.
static void sp_hosted_pump(BOOL wait) {
    if (wait && CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.0 / 60, true) != kCFRunLoopRunHandledSource) return;
    for (int i = 0; i < 64 && CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true) == kCFRunLoopRunHandledSource; i++) {}
}

// ---- input from the host, on the main thread. Points are AppKit's, in the client's window (origin at the
// bottom left), which is the whole screen here.

// type: NSEventType's mouse values (1/2 left down/up, 3/4 right down/up, 5 moved, 6 left dragged, 7 right
// dragged, 25/26 other down/up), as Henge X's MacScreenUIView sends them.
__attribute__((visibility("default"))) void sp_hosted_mouse(int type, double x, double y, int clicks) {
    (void)clicks;  // spevent.m counts clicks itself, as from UIKit
    CGPoint p = CGPointMake(x, y);
    sp_pointer_inside = YES;
    switch (type) {
    case 1: case 2: sp_mouse_button(0, type == 1, p); break;
    case 3: case 4: sp_mouse_button(1, type == 3, p); break;
    case 25: case 26: sp_mouse_button(2, type == 25, p); break;
    default: sp_mouse_moved_to(p, sp_motion_type(), YES); break;
    }
}

// A mouse's raw movement from the host (GameController's, y up, as spevent.m's GCMouse handler gets it): the
// pointer itself moves by the host's "mouse" events; this turns the camera while the client holds the pointer
// (mouselook), as GCMouse does in Slashplayed.
__attribute__((visibility("default"))) void sp_hosted_raw(double dx, double dy) {
    sp_pointer_inside = YES;
    sp_raw_moved((float)dx, (float)dy);
}

// dx, dy: points the content moves, y up (Henge X's scrolling, which follows the fingers); phase: AppKit's
// (1 began, 4 changed, 8 ended).
__attribute__((visibility("default"))) void sp_hosted_scroll(double x, double y, double dx, double dy, int phase) {
    if (x != sp_mouse.x || y != sp_mouse.y) sp_mouse_moved_to(CGPointMake(x, y), sp_motion_type(), YES);
    SPEvent *e = sp_event(SPScrollWheel);
    e->scrollingDeltaX = dx;
    e->scrollingDeltaY = dy;
    e->deltaX = dx / 10;
    e->deltaY = dy / 10;
    e->precise = YES;
    e->phase = phase == 1 ? 1 : phase == 8 ? 8 : 4;
    if (dx || dy || e->phase != 4) sp_post(e);
}

// A key by its Mac key code, as sp_key does with a UIKit key's: a modifier is a flagsChanged; a key that types
// has `chars` (empty for one that doesn't: its AppKit function character is put in, as on a Mac).
__attribute__((visibility("default"))) void sp_hosted_key(int down, unsigned short mac, const char *chars) {
    NSUInteger flag, dev;
    if (sp_modifier_bits(mac, &flag, &dev)) {
        if (flag == SPCapsLock) {
            if (!down) return;
            sp_mod_flags ^= SPCapsLock;
        } else {
            sp_set_modifier(flag, dev, down);
        }
        SPEvent *e = sp_event(SPFlagsChanged);
        e->keyCode = mac;
        sp_post(e);
        return;
    }
    SPEvent *e = sp_event(down ? SPKeyDown : SPKeyUp);
    e->keyCode = mac;
    unichar fc = sp_function_char(mac);
    if (fc) {
        e->characters = e->charactersIgnoringModifiers = [NSString stringWithCharacters:&fc length:1];
        if (fc >= 0xF700) e->modifierFlags |= SPFunction;
    } else {
        NSString *s = chars ? @(chars) : @"";
        e->characters = s;
        e->charactersIgnoringModifiers = (sp_mod_flags & SPShift) ? s.lowercaseString : s;
    }
    if (sp_is_keypad(mac) || (mac >= 0x7B && mac <= 0x7E)) e->modifierFlags |= SPNumericPad;
    sp_post(e);
    if (down) {
        sp_repeat_key = e;
        sp_repeat_at = e->timestamp + sp_repeat_delay;
    } else if (sp_repeat_key && sp_repeat_key->keyCode == mac) {
        sp_repeat_key = nil;
    }
}
