// SPDX-License-Identifier: GPL-2.0-or-later
/* What Slashplayed's sign-in (third_party/slashplayed/apps/client/splogin.m, unchanged) asks of its launcher, here:
   its log, the main run loop's turns while it waits on the person, the window's root to present over, the device's
   name, and its sign-in screen.

   The screen is Henge X's, in UIKit (Slashplayed's is SwiftUI in its own launcher's style, with its own font): the
   same contract (spsignin.swift's sp_signin_screen) and the same rules. What's typed goes straight to splogin.m's
   `entered`, which checks it, keeps it in the keychain (this device only) and writes the client's login.txt; nothing
   here keeps, logs or sends it. */
#import <UIKit/UIKit.h>
#include <dlfcn.h>

#import "../HengeProcessLink/HengeProcessLink.h"

void sp_launch_say(NSString *s) { hpl_say(@"[sp:launch] %@", s); }

/* The run loop's turns while the sign-in waits: the process already runs inside the main run loop (a timer's
   callout), so it turns it in place, as the client's own event pumping does later. */
void (^sp_launch_uikit(void))(double) {
    return ^(double seconds) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, true); };
}

/* The game's window's root (the AppKit shim's, sphosted.m). */
UIViewController *sp_scene_root(void) {
    UIViewController *(*root)(void) = (UIViewController * (*)(void))dlsym(RTLD_DEFAULT, "sp_hosted_root");
    return root ? root() : nil;
}

NSString *sp_device_noun(void) {
    return UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"iPad" : @"iPhone";
}

@interface HengeSignInController : UIViewController <UITextFieldDelegate>
@property(nonatomic, copy) NSString *noun;
@property(nonatomic, copy) NSString *_Nullable (^entered)(NSString *email, NSString *password);
@property(nonatomic, copy, nullable) void (^cancel)(void);
@end

@implementation HengeSignInController {
    UITextField *_email, *_password;
    UILabel *_problem;
    UIButton *_signIn;
}

static UITextField *field(NSString *placeholder) {
    UITextField *f = [UITextField new];
    f.placeholder = placeholder;
    f.borderStyle = UITextBorderStyleRoundedRect;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone;
    f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.spellCheckingType = UITextSpellCheckingTypeNo;
    f.font = [UIFont systemFontOfSize:17];
    f.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [f.heightAnchor constraintEqualToConstant:44].active = YES;
    return f;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.backgroundColor = [UIColor colorWithRed:0x10 / 255.0 green:0x19 / 255.0 blue:0x16 / 255.0 alpha:1];

    UILabel *title = [UILabel new];
    title.text = @"Sign in to Battle.net";
    title.font = [UIFont systemFontOfSize:26 weight:UIFontWeightSemibold];
    title.textColor = [UIColor colorWithRed:0xAC / 255.0 green:0x9D / 255.0 blue:0x79 / 255.0 alpha:1];
    title.textAlignment = NSTextAlignmentCenter;

    UILabel *note = [UILabel new];
    note.text = [NSString stringWithFormat:
        @"Once, for World of Warcraft. Your sign-in stays on this %@, in its keychain, and goes only to the game. "
        @"If your account has an authenticator, the game asks for its code.", self.noun];
    note.font = [UIFont systemFontOfSize:15];
    note.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    note.numberOfLines = 0;
    note.textAlignment = NSTextAlignmentCenter;

    _email = field(@"Email");
    _email.keyboardType = UIKeyboardTypeEmailAddress;
    _email.textContentType = UITextContentTypeUsername;
    _email.returnKeyType = UIReturnKeyNext;
    _email.delegate = self;
    _password = field(@"Password");
    _password.secureTextEntry = YES;
    _password.textContentType = UITextContentTypePassword;
    _password.returnKeyType = UIReturnKeyGo;
    _password.delegate = self;

    _problem = [UILabel new];
    _problem.font = [UIFont systemFontOfSize:14];
    _problem.textColor = [UIColor colorWithRed:1 green:0.55 blue:0.45 alpha:1];
    _problem.numberOfLines = 0;
    _problem.textAlignment = NSTextAlignmentCenter;
    _problem.hidden = YES;

    UIButtonConfiguration *c = [UIButtonConfiguration filledButtonConfiguration];
    c.title = @"Sign In";
    c.baseBackgroundColor = [UIColor colorWithRed:0xAC / 255.0 green:0x9D / 255.0 blue:0x79 / 255.0 alpha:1];
    c.baseForegroundColor = UIColor.blackColor;
    _signIn = [UIButton buttonWithConfiguration:c primaryAction:[UIAction actionWithHandler:^(UIAction *a) { [self send]; }]];
    [_signIn.heightAnchor constraintEqualToConstant:46].active = YES;

    NSMutableArray<UIView *> *rows = [@[title, note, _email, _password, _problem, _signIn] mutableCopy];
    if (self.cancel) {
        UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
        [cancel setTitle:@"Cancel" forState:UIControlStateNormal];
        [cancel addAction:[UIAction actionWithHandler:^(UIAction *a) { if (self.cancel) self.cancel(); }]
         forControlEvents:UIControlEventTouchUpInside];
        [rows addObject:cancel];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    [stack setCustomSpacing:22 afterView:note];
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
        [stack.widthAnchor constraintEqualToConstant:360],
    ]];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [_email becomeFirstResponder];
}

- (BOOL)textFieldShouldReturn:(UITextField *)f {
    if (f == _email) [_password becomeFirstResponder];
    else [self send];
    return NO;
}

- (void)send {
    NSString *problem = self.entered(_email.text ?: @"", _password.text ?: @"");
    _problem.text = problem;
    _problem.hidden = problem == nil;
    if (!problem) {
        [self.view endEditing:YES];
        _password.text = @"";
    }
}
@end

/* spsignin.swift's contract: `entered` gets what's typed and returns what's wrong with it, or nil once it's taken
   (the caller then dismisses the screen); `cancel`, if any, gives a Cancel button. */
UIViewController *sp_signin_screen(NSString *noun, NSString *_Nullable (^entered)(NSString *email, NSString *password),
                                   void (^_Nullable cancel)(void)) {
    HengeSignInController *c = [HengeSignInController new];
    c.noun = noun;
    c.entered = entered;
    c.cancel = cancel;
    return c;
}
