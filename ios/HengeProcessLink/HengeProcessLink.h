// SPDX-License-Identifier: GPL-2.0-or-later
/* What Henge X's own processes for Mac apps and games (HengeMacProcess, HengeWoWProcess) share: the loopback link
   back to Henge X (MacProcess.swift), the Core Animation context Henge X shows, and the debugger check.

   Henge X listens on a loopback port, passed in the request's item. A process connects twice: a control
   connection ("hello <pid>" first), and one that becomes its stderr ("stderr" first), so everything it logs, a
   fatal signal's report included, lands in Henge X's log as it is written. On the control connection the process
   sends "context <id>", "status <text>", "jit ok" or "jit failed", and "log <text>"; Henge X sends input lines
   (see each process) and "quit". The process ends when Henge X closes the connection. */
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

/* Connects both connections (control, then stderr). NO if Henge X can't be reached. */
BOOL hpl_connect(int port);
/* One line to Henge X (a newline is added). Any thread. */
void hpl_send_line(NSString *line);
/* A "log" line, with the time since the process started. */
void hpl_say(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
/* A "status" line: what Henge X shows over the app's screen while it starts, "" for nothing. */
void hpl_status(NSString *text);

/* Whether a debugger has marked this process (CS_DEBUGGED), and whether one traces it now (P_TRACED). */
BOOL hpl_debugged(void);
BOOL hpl_traced(void);
/* Waits up to `seconds` for Henge X's JIT helper to attach (Henge X asks it once it has this process's pid). */
BOOL hpl_wait_for_debugger(double seconds);

/* A Core Animation context Henge X can host (CALayerHost there), showing `root`: its id, 0 if iOS gave none. Main
   thread. The context lives as long as the process. */
uint32_t hpl_show(CALayer *root);

/* On the main thread, from its run loop (as an app's run loop takes events), not from a dispatch block. */
void hpl_on_main(void (^block)(void));

/* Lines from Henge X, each to `handle`, until it closes the connection; then the process ends. "quit" ends it at
   once. Blocks the calling thread. */
void hpl_read_input(void (^handle)(NSArray<NSString *> *fields)) __attribute__((noreturn));

/* "41a0" to its bytes, as UTF-8 text (key characters travel as hex, which keeps spaces and newlines in them). */
NSString *hpl_from_hex(NSString *hex);

NS_ASSUME_NONNULL_END
