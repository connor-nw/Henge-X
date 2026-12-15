// SPDX-License-Identifier: GPL-2.0-or-later
// HengeProcessLink.h says what this is.
#import "HengeProcessLink.h"
#include <dlfcn.h>
#import <objc/message.h>
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <unistd.h>

int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
#define HPL_CS_OPS_STATUS 0
#define HPL_CS_DEBUGGED 0x10000000u

static int g_socket = -1;
static pthread_mutex_t g_send_lock = PTHREAD_MUTEX_INITIALIZER;
static CFAbsoluteTime g_start;

static int connect_to(int port) {
    int s = socket(AF_INET, SOCK_STREAM, 0);
    if (s < 0) return -1;
    struct sockaddr_in addr = {.sin_len = sizeof addr, .sin_family = AF_INET, .sin_port = htons((uint16_t)port)};
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(s, (struct sockaddr *)&addr, sizeof addr)) {
        close(s);
        return -1;
    }
    int yes = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof yes);
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
    return s;
}

BOOL hpl_connect(int port) {
    g_start = CFAbsoluteTimeGetCurrent();
    if ((g_socket = connect_to(port)) < 0) return NO;
    hpl_send_line([NSString stringWithFormat:@"hello %d", getpid()]);
    // stderr: written to directly, so a line written just before the process dies still gets there.
    int s = connect_to(port);
    if (s >= 0) {
        static const char role[] = "stderr\n";
        (void)!write(s, role, sizeof role - 1);
        fflush(stderr);
        dup2(s, STDERR_FILENO);
        close(s);
        setvbuf(stderr, NULL, _IOLBF, 0);
    }
    return YES;
}

void hpl_send_line(NSString *line) {
    NSData *data = [[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    pthread_mutex_lock(&g_send_lock);
    const uint8_t *p = data.bytes;
    size_t left = data.length;
    while (g_socket >= 0 && left) {
        ssize_t n = write(g_socket, p, left);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        p += n, left -= (size_t)n;
    }
    pthread_mutex_unlock(&g_send_lock);
}

void hpl_say(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    hpl_send_line([NSString stringWithFormat:@"log [%7.0f ms] %@", (CFAbsoluteTimeGetCurrent() - g_start) * 1000, text]);
}

void hpl_status(NSString *text) { hpl_send_line([@"status " stringByAppendingString:text]); }

BOOL hpl_debugged(void) {
    uint32_t flags = 0;
    return csops(getpid(), HPL_CS_OPS_STATUS, &flags, sizeof flags) == 0 && (flags & HPL_CS_DEBUGGED);
}

BOOL hpl_traced(void) {
    struct kinfo_proc info;
    size_t size = sizeof info;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()};
    return sysctl(mib, 4, &info, &size, NULL, 0) == 0 && (info.kp_proc.p_flag & P_TRACED);
}

BOOL hpl_wait_for_debugger(double seconds) {
    CFAbsoluteTime until = CFAbsoluteTimeGetCurrent() + seconds;
    while (!(hpl_debugged() && hpl_traced()) && CFAbsoluteTimeGetCurrent() < until) usleep(50 * 1000);
    return hpl_debugged() && hpl_traced();
}

uint32_t hpl_show(CALayer *root) {
    static id context;  // CAContext (private), kept for as long as the process runs
    Class contextClass = NSClassFromString(@"CAContext");
    SEL make = NSSelectorFromString(@"remoteContextWithOptions:");
    if (!contextClass || ![contextClass respondsToSelector:make]) {
        hpl_say(@"display: this iOS has no CAContext remoteContextWithOptions:");
        return 0;
    }
    // Touches go to whichever process's context is in front where the finger lands (the render server picks it), so
    // a context shown in Henge X would take them all and Henge X would get none (2026-12-14: no pointer in WoW).
    // This context lets them through to Henge X, which sends them back here as input.
    NSString *ignoresHitTest = nil;
    void **named = dlsym(RTLD_DEFAULT, "kCAContextIgnoresHitTest");
    if (named && *named) ignoresHitTest = (__bridge NSString *)*named;
    BOOL assumed = ignoresHitTest == nil;
    if (assumed) ignoresHitTest = @"ignoresHitTest";
    id c = ((id (*)(id, SEL, NSDictionary *))objc_msgSend)(contextClass, make, @{ignoresHitTest: @YES});
    hpl_say(@"display: context made with %@ = YES (%@)", ignoresHitTest, assumed ? @"name assumed" : @"QuartzCore's name");
    if (!c) {
        hpl_say(@"display: remoteContextWithOptions: gave no context");
        return 0;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    ((void (*)(id, SEL, CALayer *))objc_msgSend)(c, NSSelectorFromString(@"setLayer:"), root);
    [CATransaction commit];
    [CATransaction flush];
    context = c;
    return ((uint32_t (*)(id, SEL))objc_msgSend)(c, NSSelectorFromString(@"contextId"));
}

void hpl_on_main(void (^block)(void)) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, block);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

NSString *hpl_from_hex(NSString *hex) {
    NSMutableData *d = [NSMutableData dataWithCapacity:hex.length / 2];
    const char *s = hex.UTF8String;
    for (size_t i = 0; s[i] && s[i + 1]; i += 2) {
        char pair[3] = {s[i], s[i + 1], 0};
        uint8_t b = (uint8_t)strtoul(pair, NULL, 16);
        [d appendBytes:&b length:1];
    }
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
}

void hpl_read_input(void (^handle)(NSArray<NSString *> *fields)) {
    NSMutableData *pending = [NSMutableData data];
    char buf[4096];
    ssize_t n;
    while (g_socket >= 0 && (n = read(g_socket, buf, sizeof buf)) > 0) {
        [pending appendBytes:buf length:(NSUInteger)n];
        const char *b = pending.bytes;
        NSUInteger start = 0;
        for (NSUInteger i = 0; i < pending.length; i++) {
            if (b[i] != '\n') continue;
            NSString *line = [[NSString alloc] initWithBytes:b + start length:i - start encoding:NSUTF8StringEncoding];
            start = i + 1;
            if (!line.length) continue;
            NSArray<NSString *> *fields = [line componentsSeparatedByString:@" "];
            if ([fields.firstObject isEqualToString:@"quit"]) {
                hpl_say(@"Henge X asked this process to end");
                exit(0);
            }
            handle(fields);
        }
        [pending replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
    }
    fprintf(stderr, "henge-process: Henge X closed the connection; ending\n");
    exit(0);
}
