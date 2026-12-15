# Slashplayed's runtime, for World of Warcraft in Henge X

From [Slashplayed](https://github.com/paulstraw/slashplayed) (MIT, Copyright (c) 2026 Straw Dynamics,
`LICENSE` here), at commit f2c095a (2026-12-13):
- the shims that stand in for the macOS frameworks the WoW client imports (`shims/`), with all of
  Slashplayed's input on an iPhone or iPad (the pointer, mouselook, the touchpad, the keyboards);
- spguest, its loader of the unchanged client (`apps/client/spguest.*`), with the list of WoW games
  (`apps/client/flavors.plist`);
- its Battle.net sign-in (`apps/client/splogin.m`, unchanged): the sign-in kept in the keychain, and the
  login.txt the client signs in with;
- the addons it puts in the game's folder on an iPhone or iPad (`addon/SPMovie`, `addon/SPKeyboard`).

Henge X runs them in a process of its own (`ios/HengeWoWProcess`), whose view controller Henge X shows (as a
host shows a share extension's): the game's window is in that process's own scene, so its input reaches
Slashplayed's input view there, as in Slashplayed (verified on an iPhone Duo on 2026-12-14: touches arrive in
6.4 ms).

Changed here, and only here (each change is marked "Henge X"):
- `shims/appkit/sphosted.m` (new, #included last in `shims/generated/libspAppKit.m`): the hosted mode. No
  `UIApplicationMain` on a stack of its own: the process is an app extension, whose UIKit is already up, and
  the client's event pumping turns the main run loop in place.
  - `sp_hosted_begin_scene`: the window in the process's own scene, as spuikit.m makes it in an app's.
  - `sp_hosted_begin` (the first way, kept): a window with no scene, whose layer the process puts in a Core
    Animation context Henge X shows; input comes from Henge X as AppKit points, keys and buttons.
- `shims/appkit/spuikit.m`: `sp_uikit_start` and `sp_uikit_pump` take the hosted mode's way when it is on.
