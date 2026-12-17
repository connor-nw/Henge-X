// SPDX-License-Identifier: GPL-2.0-or-later
/* World of Warcraft in a process of Henge X's own (experimental), with Slashplayed's runtime
   (third_party/slashplayed, MIT): its loader, spguest, maps Blizzard's unchanged Mac client, and its shims stand in
   for the macOS frameworks the client imports.

   Henge X shows this app extension's view controller (HengeWoWProcessController), as a host shows a share
   extension's (MacProcess.swift, WoWScreen.swift): the game's window is made in this process's own scene, so the
   touches, the pointer, the keys and GCMouse reach Slashplayed's own input view here, as in Slashplayed (verified on
   an iPhone Duo on 2026-12-14: 6.4 ms from the finger to this process).

   What Slashplayed's own launcher (apps/client/launcher.m there) does before the load is done here, less the parts
   Henge X does its own way (the JIT helper, the files, the start screen):
   - the game's home: the app group's WoW folder, which Henge X fills (WoWFiles.swift): Library/spgames/wow-<flavor>,
     the arm64 slice of the Mac client, and Documents/ laid out like the Mac's install (.build.info, Data/config,
     the game's _<flavor>_ folder). HOME points there, as the shims expect of an app container;
   - Config.wtf's region and languages, and the intro marked as seen, when they're missing; the iPhone's render
     scale on the first run (launcher.m's default_render_scale);
   - Slashplayed's own addons in the game's folder (launcher.m's sp_addons_place): SPMovie and SPKeyboard;
   - libspSystem first, then SP_SYSTEM_FLAVOR (the install root), then the client's arguments (flavors.plist);
   - the Battle.net sign-in, unchanged (splogin.m): the saved one, else its screen once (HengeWoWLaunch.m), then
     login.txt just before the client loads;
   - Henge X's JIT helper attaches once this process asks ("jit-request"), and spguest's prepare of the client's
     __TEXT is one brk #0xf00d stop it services (the StikDebug protocol both speak), then the detach;
   - Slashplayed's loading screen until the client's first frame, then spguest's load, link and run of the client's
     main, on the main thread, from a run loop timer: the client's event pumping turns the main run loop in place.

   The first way, kept for a request without "scene": the window has no scene, its layer goes in a Core Animation
   context Henge X hosts, and input comes from Henge X on the control connection (HengeProcessLink.h): "mouse <type>
   <x> <y> <clicks> <flags>", "scroll <x> <y> <dx> <dy> <phase>", "key <down> <code> <flags> <chars as hex>". */
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <unistd.h>

#import "../HengeProcessLink/HengeProcessLink.h"
#include "../../third_party/slashplayed/apps/client/spguest.h"

#define PAGE 0x4000
extern char **environ;

static NSString *g_frameworks;   /* Henge X's Frameworks/, where the shims are */
static void *g_appkit;           /* libspAppKit */

static void *appkit_symbol(const char *name) { return g_appkit ? dlsym(g_appkit, name) : NULL; }

/* ---- the game's files ---- */

static NSString *home_path(NSString *relative) { return [NSHomeDirectory() stringByAppendingPathComponent:relative]; }

/* Lines Config.wtf doesn't have yet (a value the game or a person set stays), as Slashplayed's config_seed. */
static void config_seed(NSString *flavor, NSArray<NSArray<NSString *> *> *cvars) {
    NSString *wtf = home_path([NSString stringWithFormat:@"Documents/_%@_/WTF", flavor]);
    NSString *config = [wtf stringByAppendingPathComponent:@"Config.wtf"];
    NSString *text = [NSString stringWithContentsOfFile:config encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSMutableArray<NSString *> *added = [NSMutableArray array];
    for (NSArray<NSString *> *cvar in cvars) {
        if ([text rangeOfString:[NSString stringWithFormat:@"SET %@ ", cvar[0]] options:NSCaseInsensitiveSearch].location != NSNotFound)
            continue;
        if (text.length && ![text hasSuffix:@"\n"]) text = [text stringByAppendingString:@"\n"];
        text = [text stringByAppendingFormat:@"SET %@ \"%@\"\n", cvar[0], cvar[1]];
        [added addObject:cvar[0]];
    }
    if (!added.count) return;
    [NSFileManager.defaultManager createDirectoryAtPath:wtf withIntermediateDirectories:YES attributes:nil error:nil];
    BOOL ok = [text writeToFile:config atomically:YES encoding:NSUTF8StringEncoding error:nil];
    hpl_say(@"Config.wtf: %@ %@", ok ? @"set" : @"COULD NOT set", [added componentsJoinedByString:@", "]);
}

static NSDictionary *flavor_entry(NSString *flavor) {
    NSString *path = [NSBundle.mainBundle pathForResource:@"flavors" ofType:@"plist"];
    for (NSDictionary *e in [NSArray arrayWithContentsOfFile:path])
        if ([e[@"id"] isEqual:flavor]) return e;
    return nil;
}

/* Slashplayed's own addons into the game's folder before the client loads: launcher.m's sp_addons_place (spcdn.m
   there), the iPhone's and iPad's set (SPMovie, SPKeyboard), from this extension's addons/; and DuoRP, Connor's own
   for the iPhone (the chat's input bar shown, which a tap focuses: the keyboard follows, via SPKeyboard). */
static void addons_place(NSString *flavor) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *addons = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"addons"];
    NSString *game = home_path([NSString stringWithFormat:@"Documents/_%@_", flavor]);
    NSMutableArray<NSString *> *written = [NSMutableArray array], *failed = [NSMutableArray array];
    NSUInteger same = 0;
    for (NSString *name in @[@"SPMovie", @"SPKeyboard", @"DuoRP"])
        for (NSString *ext in @[@"toc", @"lua"]) {
            NSString *file = [NSString stringWithFormat:@"%@/%@.%@", name, name, ext];
            NSData *bytes = [NSData dataWithContentsOfFile:[addons stringByAppendingPathComponent:file]];
            if (!bytes) {
                [failed addObject:[file stringByAppendingString:@" (not in Henge X)"]];
                continue;
            }
            NSString *dest = [game stringByAppendingPathComponent:[@"Interface/AddOns" stringByAppendingPathComponent:file]];
            if ([[NSData dataWithContentsOfFile:dest] isEqualToData:bytes]) {
                same++;
                continue;
            }
            [fm createDirectoryAtPath:dest.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
            if ([bytes writeToFile:dest atomically:YES]) [written addObject:file];
            else [failed addObject:[file stringByAppendingString:@" (couldn't be written)"]];
        }
    hpl_say(@"addons: %lu up to date%@%@", (unsigned long)same,
            written.count ? [@", wrote " stringByAppendingString:[written componentsJoinedByString:@" "]] : @"",
            failed.count ? [@"; FAILED " stringByAppendingString:[failed componentsJoinedByString:@", "]] : @"");
}

/* ---- the Mac's addons on an iPhone's file system ----

   macOS ignores the case of file names and iOS doesn't, so an addon that names a file "Libs\\LibStub\\LibStub.lua"
   where the folder is "libs" loads on a Mac and loses that file here (2026-12-14, the Mac's addons: TomTom,
   UnlimitedChatMessage, Total RP 3's LibRPMedia and Extended). Before each launch, the files the addons' .toc and
   .xml files name are looked up as the Mac would, and a name that only differs in case gets a copy under the name
   the addon uses (a folder whole, so the files it names relative to itself are there too). The addons' own files
   stay as they are. */

static NSString *case_lookup(NSString *dir, NSString *name, BOOL *exact) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:name]] &&
        [[fm contentsOfDirectoryAtPath:dir error:nil] containsObject:name]) {
        *exact = YES;
        return name;
    }
    *exact = NO;
    for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:nil])
        if ([n caseInsensitiveCompare:name] == NSOrderedSame) return n;
    return nil;
}

static NSUInteger g_case_copies, g_case_refs;
static NSMutableSet<NSString *> *g_case_seen;

static void case_reference(NSString *base, NSString *ref);

static void case_xml(NSString *path) {
    if ([g_case_seen containsObject:path]) return;
    [g_case_seen addObject:path];
    NSString *text = [NSString stringWithContentsOfFile:path usedEncoding:NULL error:nil]
                  ?: [[NSString alloc] initWithData:[NSData dataWithContentsOfFile:path] encoding:NSISOLatin1StringEncoding];
    if (!text) return;
    static NSRegularExpression *re;
    if (!re) re = [NSRegularExpression regularExpressionWithPattern:@"<(?:Script|Include)[^>]*\\bfile\\s*=\\s*\"([^\"]+)\""
                                                            options:NSRegularExpressionCaseInsensitive error:nil];
    for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)])
        case_reference(path.stringByDeletingLastPathComponent, [text substringWithRange:[m rangeAtIndex:1]]);
}

/* ref (a .toc line or an XML file="", with \ or /) from base: each name as the addon writes it, copied there from
   the one that differs only in case when it's missing; then the XML it names, in turn. */
static void case_reference(NSString *base, NSString *ref) {
    if ([ref containsString:@"["] || [ref containsString:@"$"]) return;  /* the game fills these in itself */
    g_case_refs++;
    NSString *cur = base;
    NSArray<NSString *> *parts = [ref componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\\/"]];
    for (NSString *raw in parts) {
        NSString *p = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!p.length || [p isEqual:@"."]) continue;
        if ([p isEqual:@".."]) { cur = cur.stringByDeletingLastPathComponent; continue; }
        BOOL exact;
        NSString *found = case_lookup(cur, p, &exact);
        if (!found) return;  /* missing on the Mac too */
        if (!exact) {
            NSError *e;
            if ([NSFileManager.defaultManager copyItemAtPath:[cur stringByAppendingPathComponent:found]
                                                      toPath:[cur stringByAppendingPathComponent:p] error:&e]) g_case_copies++;
            else { hpl_say(@"addons: couldn't copy %@ as %@: %@", found, p, e.localizedDescription); return; }
        }
        cur = [cur stringByAppendingPathComponent:p];
    }
    if ([cur.pathExtension caseInsensitiveCompare:@"xml"] == NSOrderedSame) case_xml(cur);
}

static void addons_fix_case(NSString *flavor) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = home_path([NSString stringWithFormat:@"Documents/_%@_/Interface/AddOns", flavor]);
    g_case_copies = g_case_refs = 0;
    g_case_seen = [NSMutableSet set];
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    for (NSString *addon in [fm contentsOfDirectoryAtPath:root error:nil]) {
        NSString *dir = [root stringByAppendingPathComponent:addon];
        for (NSString *toc in [fm contentsOfDirectoryAtPath:dir error:nil]) {
            if ([toc.pathExtension caseInsensitiveCompare:@"toc"] != NSOrderedSame) continue;
            NSString *text = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:toc] usedEncoding:NULL error:nil];
            for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
                NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                if (line.length && ![line hasPrefix:@"#"]) case_reference(dir, line);
            }
        }
    }
    hpl_say(@"addons: %lu files named in %lu addons' .toc and .xml, %lu copied under the case the addon uses, in %.0f ms",
            (unsigned long)g_case_refs, (unsigned long)[fm contentsOfDirectoryAtPath:root error:nil].count,
            (unsigned long)g_case_copies, (CFAbsoluteTimeGetCurrent() - t0) * 1000);
    g_case_seen = nil;
}

/* ConsolePort, the gamepad addon, on for every character, once (Library/consoleport-<flavor> marks it done): the
   Mac's settings had its core off for the characters played last, its modules on, so nothing of it loaded on the
   iPhone, where the game is played with a gamepad (2026-12-14). A later choice in the game's AddOns list stays. */
static void consoleport_on(NSString *flavor) {
    NSString *mark = home_path([@"Library/consoleport-" stringByAppendingString:flavor]);
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:mark]) return;
    if (![fm fileExistsAtPath:home_path([NSString stringWithFormat:@"Documents/_%@_/Interface/AddOns/ConsolePort", flavor])]) return;
    NSString *accounts = home_path([NSString stringWithFormat:@"Documents/_%@_/WTF/Account", flavor]);
    NSUInteger changed = 0, files = 0;
    for (NSString *rel in [fm enumeratorAtPath:accounts]) {
        if (![rel.lastPathComponent isEqual:@"AddOns.txt"]) continue;
        files++;
        NSString *path = [accounts stringByAppendingPathComponent:rel];
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (!text) continue;
        NSMutableArray<NSString *> *lines = [[text componentsSeparatedByString:@"\n"] mutableCopy];
        BOOL found = NO, edit = NO;
        for (NSUInteger i = 0; i < lines.count; i++)
            if ([lines[i] hasPrefix:@"ConsolePort:"]) {
                found = YES;
                if (![lines[i] containsString:@"enabled"]) { lines[i] = @"ConsolePort: enabled"; edit = YES; }
            }
        if (!found) {
            if (lines.count && !lines.lastObject.length) [lines removeLastObject];
            [lines addObject:@"ConsolePort: enabled"];
            [lines addObject:@""];
            edit = YES;
        }
        if (edit && [[lines componentsJoinedByString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]) changed++;
    }
    hpl_say(@"addons: ConsolePort turned on in %lu of %lu characters' addon lists", (unsigned long)changed, (unsigned long)files);
    if (files) [@"" writeToFile:mark atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/* launcher.m's default_render_scale: on an iPhone drawing at 2x or more, the game starts at a render scale of 50%,
   once (Library/sprenderscale-<flavor> marks it done; the person's later choice stays). */
static void default_render_scale(NSString *flavor) {
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPhone) return;
    double (*backing)(void) = appkit_symbol("sp_backing_scale");
    if (!backing || backing() < 2) return;
    NSString *mark = home_path([@"Library/sprenderscale-" stringByAppendingString:flavor]);
    if ([NSFileManager.defaultManager fileExistsAtPath:mark]) return;
    config_seed(flavor, @[@[@"renderScale", @"0.5"]]);
    [@"" writeToFile:mark atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/* ---- the load: Slashplayed's sp_guest_main (apps/client/spguestlaunch.m), with Henge X's JIT helper ---- */

__attribute__((noinline)) static uintptr_t jit_cmd(uintptr_t cmd, uintptr_t a, uintptr_t b, uintptr_t c) {
    register uintptr_t x0 __asm__("x0") = a;
    register uintptr_t x1 __asm__("x1") = b;
    register uintptr_t x2 __asm__("x2") = c;
    register uintptr_t x16 __asm__("x16") = cmd;
    __asm__ volatile("brk #0xf00d" : "+r"(x0) : "r"(x1), "r"(x2), "r"(x16) : "memory");
    return x0;
}

/* spguest's prepare_text: `text` is a fresh anonymous r-x mapping. One stop for all of __TEXT (Henge X's JIT
   script writes every page, as for its own JIT region), the detach, then the read-write alias the client's code is
   copied in through. A brk with no debugger kills the process, so the attach was waited for, and is checked. */
static void *prepare_text(void *text, size_t size, void *context) {
    if (!hpl_traced()) {
        hpl_say(@"guest: no debugger attached to prepare the client's code");
        return NULL;
    }
    unsigned char *firsts = calloc(size / PAGE, 1);
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    uintptr_t r = jit_cmd(1, (uintptr_t)text, size, (uintptr_t)firsts);
    double prepared = CFAbsoluteTimeGetCurrent() - t;
    free(firsts);
    hpl_say(@"guest: prepared %p+0x%zx (%zu pages) in %.3f s%@", text, size, size / PAGE, prepared,
            r == (uintptr_t)text ? @"" : @" (the helper returned another address)");
    t = CFAbsoluteTimeGetCurrent();
    jit_cmd(0, 0, 0, 0);
    for (int ms = 0; hpl_traced() && ms < 5000; ms += 10) usleep(10000);
    hpl_say(@"guest: detached (traced=%d) in %.3f s", hpl_traced(), CFAbsoluteTimeGetCurrent() - t);
    hpl_send_line(r == (uintptr_t)text ? @"jit ok" : @"jit failed");
    if (r != (uintptr_t)text) {
        hpl_say(@"guest: FAIL prepare: the debugger answered %#lx, not %p", r, text);
        return NULL;
    }
    vm_address_t w = 0;
    vm_prot_t cur, max;
    kern_return_t kr = vm_remap(mach_task_self(), &w, size, 0, VM_FLAGS_ANYWHERE, mach_task_self(), (vm_address_t)text,
                                FALSE, &cur, &max, VM_INHERIT_NONE);
    if (!kr) kr = vm_protect(mach_task_self(), w, size, FALSE, VM_PROT_READ | VM_PROT_WRITE);
    if (kr) hpl_say(@"guest: alias failed: kr=%d (%s)", kr, mach_error_string(kr));
    return kr ? NULL : (void *)w;
}

/* The app's rewrite-map.txt (in this extension's bundle): each library the client names, to the shim that stands
   in for it. @rpath/ is Henge X's Frameworks/. */
static NSDictionary<NSString *, NSString *> *g_map;

static NSMutableDictionary<NSString *, NSValue *> *g_rewritten; // each answer, kept for the life of the process

static const char *rewrite(const char *install, void *context) {
    NSString *key = @(install), *to = g_map[key];
    if (!to) return install;
    @synchronized (g_map) {
        NSValue *done = g_rewritten[key];
        if (done) return done.pointerValue;
        if ([to hasPrefix:@"@rpath/"]) to = [g_frameworks stringByAppendingPathComponent:[to substringFromIndex:7]];
        char *kept = strdup(to.fileSystemRepresentation);
        if (!g_rewritten) g_rewritten = [NSMutableDictionary dictionary];
        g_rewritten[key] = [NSValue valueWithPointer:kept];
        return kept;
    }
}

static void guest_log(const char *line) { hpl_say(@"guest: %s", line); }

static int guest_main(NSString *path, int argc, const char **argv) {
    NSString *text = [NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"rewrite-map" ofType:@"txt"]
                                               encoding:NSUTF8StringEncoding error:nil];
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        NSRange arrow = [line rangeOfString:@" -> "];
        if (arrow.location != NSNotFound) m[[line substringToIndex:arrow.location]] = [line substringFromIndex:NSMaxRange(arrow)];
    }
    g_map = m;
    if (!g_map.count) {
        hpl_say(@"guest: FAIL: no rewrite-map.txt in this extension");
        hpl_status(@"This installation of Henge X has no WoW shims.");
        return 1;
    }
    char err[512];
    if (!spguest_check_hooks(err, sizeof err)) {
        hpl_say(@"guest: FAIL preflight: %s", err);
        hpl_status([NSString stringWithFormat:@"This iOS lacks what the loader needs (%s).", err]);
        return 1;
    }
    if (!spguest_check_file(path.fileSystemRepresentation, err, sizeof err)) {
        hpl_say(@"guest: FAIL preflight: the client can't be loaded: %s", err);
        hpl_status([NSString stringWithFormat:@"The game's client can't be loaded: %s.", err]);
        return 1;
    }
    hpl_say(@"guest: loading %@ (%.1f MB), %lu libraries in the rewrite map", path.lastPathComponent,
            [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileSize / 1e6, (unsigned long)g_map.count);
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    SPGuestOptions o = {.prepare_text = prepare_text, .rewrite = rewrite, .log = guest_log};
    SPGuest *g = spguest_load(path.fileSystemRepresentation, &o, err, sizeof err);
    if (!g) {
        hpl_say(@"guest: FAIL load: %s", err);
        hpl_status([NSString stringWithFormat:@"The game couldn't be loaded: %s.", err]);
        return 1;
    }
    void (*set_client)(const struct mach_header *, intptr_t, const char *, uintptr_t) = dlsym(RTLD_DEFAULT, "sp_set_client");
    if (!set_client) {
        hpl_say(@"guest: FAIL: libspSystem has no sp_set_client");
        return 1;
    }
    set_client(spguest_header(g), spguest_slide(g), path.fileSystemRepresentation, (uintptr_t)spguest_text_alias(g, NULL, NULL));
    if (!spguest_link(g, err, sizeof err)) {
        hpl_say(@"guest: FAIL link: %s", err);
        hpl_status([NSString stringWithFormat:@"The game couldn't be linked: %s.", err]);
        return 1;
    }
    /* No microphone: an app extension asking would be stopped (the AudioToolbox shim answers "denied"). */
    void (*no_mic)(void) = dlsym(RTLD_DEFAULT, "sp_audio_no_microphone");
    if (no_mic) no_mic();
    double load, link, init;
    spguest_times(g, &load, &link, &init);
    hpl_say(@"guest: loaded and linked in %.3f s (load %.3f s, link %.3f s); initializers, then main",
            CFAbsoluteTimeGetCurrent() - t0, load, link);
    hpl_status(@"");
    const char *apple[] = {path.fileSystemRepresentation, NULL};
    return spguest_run(g, argc, argv, (const char **)environ, apple);
}

/* ---- the display ---- */

static void show_window(void *layer) {
    uint32_t context = hpl_show((__bridge CALayer *)layer);
    hpl_send_line([NSString stringWithFormat:@"context %u", context]);
    hpl_say(@"display: the game's window in context %u", context);
}

/* ---- input from Henge X ---- */

/* The desk's touch stick (Henge X draws it over the game's window): a gamepad's left stick, which the game reads as
   any gamepad's (it moves the character), through a virtual controller of this process with no interface of its own
   (a hidden configuration, driven by setPosition:forDirectionPadElement:). Made at the stick's first use, so the game
   and ConsolePort see no gamepad until then. x and y from -1 to 1, y up. */
static GCVirtualController *g_stick;
static void stick(double x, double y) {
    if (!g_stick) {
        GCVirtualControllerConfiguration *c = [GCVirtualControllerConfiguration new];
        c.elements = [NSSet setWithObject:GCInputLeftThumbstick];
        c.hidden = YES;
        g_stick = [[GCVirtualController alloc] initWithConfiguration:c];
        [g_stick connectWithReplyHandler:^(NSError *error) {
            if (error) hpl_say(@"touch stick: no virtual gamepad (%@)", error.localizedDescription);
            else hpl_say(@"touch stick: a virtual gamepad, %lu gamepads now", (unsigned long)GCController.controllers.count);
        }];
    }
    [g_stick setPosition:CGPointMake(fmax(-1, fmin(1, x)), fmax(-1, fmin(1, y))) forDirectionPadElement:GCInputLeftThumbstick];
}

/* One of the game's text boxes gained or lost focus (the SPKeyboard addon, through libspAppKit): Henge X's keyboard
   types for the game, so Henge X brings it up or puts it away. The box in fractions of the game, origin bottom left. */
static void keyboard_focus(int has, double x, double y, double w, double h) {
    hpl_send_line(has ? [NSString stringWithFormat:@"keyboard 1 %.4f %.4f %.4f %.4f", x, y, w, h] : @"keyboard 0");
}

static void want_keyboard(void) {
    void (*set)(void (*)(int, double, double, double, double)) = appkit_symbol("sp_hosted_set_keyboard");
    if (set) set(keyboard_focus);
    else hpl_say(@"keyboard: this libspAppKit can't tell Henge X when a box has focus");
}

static void handle(NSArray<NSString *> *f) {
    NSString *cmd = f.firstObject;
    static void (*mouse)(int, double, double, int);
    static void (*scroll)(double, double, double, double, int);
    static void (*key)(int, unsigned short, const char *);
    static void (*raw)(double, double);
    if (!mouse) {
        mouse = appkit_symbol("sp_hosted_mouse");
        scroll = appkit_symbol("sp_hosted_scroll");
        key = appkit_symbol("sp_hosted_key");
        raw = appkit_symbol("sp_hosted_raw");
    }
    if ([cmd isEqualToString:@"raw"] && f.count >= 3 && raw) {
        double dx = f[1].doubleValue, dy = f[2].doubleValue;
        hpl_on_main(^{ raw(dx, dy); });
        return;
    }
    if ([cmd isEqualToString:@"mouse"] && f.count >= 6 && mouse) {
        int type = f[1].intValue, clicks = f[4].intValue;
        double x = f[2].doubleValue, y = f[3].doubleValue;
        hpl_on_main(^{ mouse(type, x, y, clicks); });
    } else if ([cmd isEqualToString:@"scroll"] && f.count >= 6 && scroll) {
        double x = f[1].doubleValue, y = f[2].doubleValue, dx = f[3].doubleValue, dy = f[4].doubleValue;
        int phase = f[5].intValue;
        hpl_on_main(^{ scroll(x, y, dx, dy, phase); });
    } else if ([cmd isEqualToString:@"stick"] && f.count >= 3) {
        double x = f[1].doubleValue, y = f[2].doubleValue;
        hpl_on_main(^{ stick(x, y); });
    } else if ([cmd isEqualToString:@"key"] && f.count >= 4 && key) {
        int down = f[1].intValue;
        unsigned short code = (unsigned short)f[2].intValue;
        NSString *chars = f.count >= 5 ? hpl_from_hex(f[4]) : @"";
        hpl_on_main(^{ key(down, code, chars.UTF8String); });
    }
}

/* ---- the process ---- */

/* splogin.m (Slashplayed's, unchanged): the sign-in, before the helper attaches, and login.txt just before the load. */
void sp_login_clear(NSArray<NSString *> *flavors);
NSMutableData *sp_login_prepare(BOOL token, void (^*pump)(double), NSString **problem);
BOOL sp_login_write(NSString *flavor, NSMutableData *bytes);

static UIViewController *g_controller;  /* the principal class, once UIKit shows it in Henge X */

static void pump(double seconds) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, true); }

/* The game in the process's own scene: on the main thread, from a run loop timer, so the client's main (which never
   returns while the game runs) runs inside the main run loop, whose turns it takes in place. */
static void start_in_scene(NSString *flavor, NSString *client, NSString *name, int argc, const char **argv) {
    /* The view controller's window, once Henge X shows it (a moment after the request). */
    UIWindowScene *scene = nil;
    for (CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 15; CFAbsoluteTimeGetCurrent() < end; pump(0.05))
        if ((scene = g_controller.viewIfLoaded.window.windowScene)) break;
    if (!scene) {
        hpl_say(@"FAIL: Henge X never showed this process's view controller");
        hpl_status(@"The game's window didn't appear.");
        return;
    }
    void (*begin)(UIWindowScene *) = appkit_symbol("sp_hosted_begin_scene");
    void (*loading)(const char *) = appkit_symbol("sp_uikit_loading");
    if (!begin) {
        hpl_say(@"FAIL: libspAppKit has no hosted scene mode");
        hpl_status(@"This installation of Henge X has old WoW shims.");
        return;
    }
    begin(scene);
    want_keyboard();
    hpl_status(@"");

    /* How the game signs in (splogin.m): the saved Battle.net sign-in, else its screen, once. */
    sp_login_clear(@[flavor]);
    void (^pumper)(double) = ^(double s) { pump(s); };
    NSString *problem = nil;
    NSMutableData *login = sp_login_prepare(NO, &pumper, &problem);
    if (problem) {
        hpl_say(@"sign-in: %@", problem);
        hpl_status(problem);
        return;
    }
    if (loading) loading(name.UTF8String);

    /* The JIT helper, now that nothing waits on the person: Henge X asks it once this line arrives. */
    hpl_send_line(@"jit-request");
    CFAbsoluteTime waited = CFAbsoluteTimeGetCurrent();
    while (!(hpl_debugged() && hpl_traced()) && CFAbsoluteTimeGetCurrent() - waited < 90) pump(0.05);
    if (!hpl_traced()) {
        hpl_say(@"JIT: no debugger attached within 90 s");
        hpl_send_line(@"jit failed");
        hpl_status(@"JIT could not be turned on for the game.");
        return;
    }
    hpl_say(@"JIT: debugger attached after %.0f ms", (CFAbsoluteTimeGetCurrent() - waited) * 1000);
    if (login && !sp_login_write(flavor, login)) hpl_say(@"sign-in: no login.txt: the game's own login screen");
    int rc = guest_main(client, argc, argv);
    hpl_say(@"the game's main returned %d", rc);
    if (rc) hpl_status([NSString stringWithFormat:@"The game ended (code %d).", rc]);
}

static void run(NSDictionary *info) {
    if (!hpl_connect([info[@"port"] intValue])) return;
    BOOL inScene = [info[@"scene"] boolValue];
    NSString *flavor = info[@"flavor"] ?: @"retail", *home = info[@"home"];
    double width = [info[@"width"] doubleValue], height = [info[@"height"] doubleValue], scale = [info[@"scale"] doubleValue];
    hpl_say(@"started: pid %d, %llu MB available before jetsam; %@ %@; home %@", getpid(),
            (unsigned long long)(os_proc_available_memory() >> 20), flavor,
            inScene ? @"in this process's own scene" : [NSString stringWithFormat:@"at %.0fx%.0f pt, %gx", width, height, scale], home);
    if (home.length) {  /* the app group's WoW folder, which Henge X fills: what the shims take for the app container */
        setenv("HOME", home.fileSystemRepresentation, 1);
        setenv("CFFIXED_USER_HOME", home.fileSystemRepresentation, 1);
        NSString *tmp = [home stringByAppendingPathComponent:@"tmp"];
        [NSFileManager.defaultManager createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:nil];
        setenv("TMPDIR", [tmp stringByAppendingString:@"/"].fileSystemRepresentation, 1);
    }
    hpl_say(@"home: %@", NSHomeDirectory());
    /* The game's pixels per point: Slashplayed's own default (the AppKit shim's: 2x on an iPhone), unless Henge X
       says (on an external display: 2x, on half the display's pixels in points, which Henge X shows at 2x). */
    if (scale > 0) setenv("SP_SCALE", [NSString stringWithFormat:@"%g", scale].UTF8String, 1);
    g_frameworks = [[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"../.."]
                    stringByAppendingPathComponent:@"Frameworks"].stringByStandardizingPath;

    /* libspSystem first (Slashplayed's launcher does so too: its initializer starts its console log). */
    NSString *sys = [g_frameworks stringByAppendingPathComponent:@"libspSystem.dylib"];
    if (!dlopen(sys.fileSystemRepresentation, RTLD_NOW)) {
        hpl_say(@"FAIL: libspSystem: %s", dlerror());
        hpl_status(@"This installation of Henge X has no WoW shims.");
        hpl_read_input(^(NSArray<NSString *> *f) { handle(f); });
    }
    g_appkit = dlopen([g_frameworks stringByAppendingPathComponent:@"libspAppKit.dylib"].fileSystemRepresentation, RTLD_NOW);
    if (!g_appkit) hpl_say(@"FAIL: libspAppKit: %s", dlerror());

    NSString *client = home_path([@"Library/spgames/wow-" stringByAppendingString:flavor]);
    if (![NSFileManager.defaultManager fileExistsAtPath:client]) {
        hpl_say(@"no client at %@", client);
        hpl_status(@"World of Warcraft isn't in Henge X yet: copy it from the Mac first.");
        hpl_read_input(^(NSArray<NSString *> *f) { handle(f); });
    }
    NSDictionary *entry = flavor_entry(flavor);
    NSString *region = info[@"portal"] ?: @"EU", *locale = info[@"locale"] ?: @"frFR";
    config_seed(flavor, @[@[@"portal", region], @[@"textLocale", locale], @[@"audioLocale", locale], @[@"playIntroMovie", @"99"]]);
    default_render_scale(flavor);
    addons_place(flavor);
    addons_fix_case(flavor);
    consoleport_on(flavor);
    setenv("SP_SYSTEM_FLAVOR", [NSString stringWithFormat:@"_%@_", flavor].UTF8String, 1);

    /* The client's arguments: its path, then Battle.net's for this game (flavors.plist). */
    NSMutableArray<NSString *> *args = [NSMutableArray arrayWithObject:client];
    [args addObjectsFromArray:entry[@"arguments"] ?: @[@"-launcherlogin"]];
    int argc = (int)args.count;
    const char **argv = calloc((size_t)argc + 1, sizeof *argv);
    for (int i = 0; i < argc; i++) argv[i] = strdup(args[i].UTF8String);
    NSString *name = [NSString stringWithFormat:@"World of Warcraft%@", [flavor isEqual:@"retail"] ? @"" : [@" " stringByAppendingString:entry[@"name"] ?: flavor]];

    if (inScene) {
        CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.01, 0, 0, 0, ^(CFRunLoopTimerRef t) {
            start_in_scene(flavor, client, name, argc, argv);
        });
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
        CFRelease(timer);
        hpl_read_input(^(NSArray<NSString *> *f) { handle(f); });
    }

    /* The first way (Henge X's external display: the game's window there, the phone its trackpad): the saved
       Battle.net sign-in, as in the process's own scene; with none, the game's own login screen (the sign-in's
       screen needs this process's own scene: the game on the phone, once). */
    sp_login_clear(@[flavor]);
    void (^pumper)(double) = nil;
    NSString *problem = nil;
    NSMutableData *login = sp_login_prepare(NO, &pumper, &problem);
    if (problem) {
        hpl_say(@"sign-in: %@", problem);
        hpl_status(problem);
        hpl_read_input(^(NSArray<NSString *> *f) { handle(f); });
    }

    hpl_status(@"Turning on JIT…");
    CFAbsoluteTime waited = CFAbsoluteTimeGetCurrent();
    if (!hpl_wait_for_debugger(90)) {
        hpl_say(@"JIT: no debugger attached within 90 s");
        hpl_send_line(@"jit failed");
        hpl_status(@"JIT could not be turned on for the game.");
        hpl_read_input(^(NSArray<NSString *> *f) { handle(f); });
    }
    hpl_say(@"JIT: debugger attached after %.0f ms", (CFAbsoluteTimeGetCurrent() - waited) * 1000);

    /* On the main thread, from a run loop timer: the window and the loading screen, then the client, whose main
       never returns while the game runs (its event pumping turns the main run loop in place). */
    CFRunLoopTimerRef timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.01, 0, 0, 0, ^(CFRunLoopTimerRef t) {
        void (*begin)(double, double, void (*)(void *)) = appkit_symbol("sp_hosted_begin");
        void (*loading)(const char *) = appkit_symbol("sp_uikit_loading");
        if (begin) begin(width, height, show_window);
        else hpl_say(@"FAIL: libspAppKit has no hosted mode");
        want_keyboard();
        if (loading) loading(name.UTF8String);
        hpl_status(@"");
        if (login && !sp_login_write(flavor, login)) hpl_say(@"sign-in: no login.txt: the game's own login screen");
        int rc = guest_main(client, argc, argv);
        hpl_say(@"the game's main returned %d", rc);
        if (rc) hpl_status([NSString stringWithFormat:@"The game ended (code %d).", rc]);
    });
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
    CFRelease(timer);
    hpl_read_input(^(NSArray<NSString *> *f) { handle(f); });
}

/* NSExtensionPrincipalClass (Info.plist). Henge X asks iOS for it as a view controller (its own scene, where the
   game's window goes) or, the first way, starts a request; either way the request stays open while the process runs. */
@interface HengeWoWProcessController : UIViewController <NSExtensionRequestHandling>
@end

/* Gamepads: GameController gives them to the app in front, which here is Henge X, not this process: without this,
   the client (which reads GCController itself, as on a Mac) saw none (2026-12-14). */
static void watch_controllers(void) {
    GCController.shouldMonitorBackgroundEvents = YES;
    for (NSNotificationName name in @[GCControllerDidConnectNotification, GCControllerDidDisconnectNotification])
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) {
            GCController *c = n.object;
            hpl_say(@"gamepad %@: %@ (%@), %lu connected", [n.name isEqual:GCControllerDidConnectNotification] ? @"connected" : @"gone",
                    c.vendorName ?: @"(no name)", c.extendedGamepad ? @"extended" : @"not extended",
                    (unsigned long)GCController.controllers.count);
        }];
    hpl_say(@"gamepads: %lu connected, background events %@", (unsigned long)GCController.controllers.count,
            GCController.shouldMonitorBackgroundEvents ? @"on" : @"off");
    /* Whether a gamepad's input reaches this process at all: its values read every 0.1 s (no handlers: an element
       has one, and the client's own would be replaced), a count of changes in the log every 5 s while it moves. */
    static float last[8];
    static NSUInteger changes, ticks;
    CFRunLoopTimerRef t = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + 0.1, 0.1, 0, 0, ^(CFRunLoopTimerRef r) {
        GCExtendedGamepad *g = GCController.controllers.firstObject.extendedGamepad;
        if (g) {
            float now[8] = {g.leftThumbstick.xAxis.value, g.leftThumbstick.yAxis.value, g.rightThumbstick.xAxis.value,
                            g.rightThumbstick.yAxis.value, g.buttonA.value, g.buttonB.value, g.leftTrigger.value, g.rightTrigger.value};
            for (int i = 0; i < 8; i++) if (fabsf(now[i] - last[i]) > 0.05f) { changes++; last[i] = now[i]; }
        }
        if (++ticks % 50 == 0) {
            if (changes) hpl_say(@"gamepad input: %lu changes in 5 s", (unsigned long)changes);
            changes = 0;
        }
    });
    CFRunLoopAddTimer(CFRunLoopGetMain(), t, kCFRunLoopCommonModes);
    CFRelease(t);
}

@implementation HengeWoWProcessController
- (void)loadView {
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    v.backgroundColor = UIColor.blackColor;
    self.view = v;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    hpl_say(@"shown in Henge X: %.0fx%.0f pt, scene %@", self.view.bounds.size.width, self.view.bounds.size.height,
            NSStringFromClass(self.view.window.windowScene.class));
}

- (BOOL)prefersHomeIndicatorAutoHidden { return YES; }
- (BOOL)prefersStatusBarHidden { return YES; }

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    [super beginRequestWithExtensionContext:context];
    static NSExtensionContext *keep;
    keep = context;
    g_controller = self;
    NSDictionary *info = ((NSExtensionItem *)context.inputItems.firstObject).userInfo[@"henge-mac-process"];
    if (![info isKindOfClass:NSDictionary.class] || [info[@"port"] intValue] <= 0) {
        NSLog(@"[HengeWoWProcess] started without a port");
        return;
    }
    [NSThread detachNewThreadWithBlock:^{ run(info); }];
    if ([info[@"scene"] boolValue]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ watch_controllers(); });
    }
}
@end
