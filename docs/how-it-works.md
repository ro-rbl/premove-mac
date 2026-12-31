# How Premove works

This page explains the parts that are hard to guess from the code: how windows are read and moved across desktops, which private macOS interfaces are involved, and what was measured along the way. The measurements were made on macOS 27.0 to 27.3 on one Apple silicon Mac. They may not hold on other versions.

Apple calls desktops "Spaces". Most of the private functions below start with `CGS` or `SLS`. The ones Premove uses are looked up at run time with `dlsym`, in `Sources/PremoveSystem/CGSSPI.swift` and `RemoteTokenAX.swift`. When one is missing, Premove does without that feature instead of crashing.

## Reading every desktop

Accessibility, the public interface for reading other apps' windows, lists only the windows on the desktop that is on screen. Premove has three ways around that:

1. **Remote tokens.** An Accessibility element can be built from a process number and an element number with the private `_AXUIElementCreateWithRemoteToken`. Such an element reaches a window on any desktop. Premove tries element numbers from 0 up to 3000 for each app until it has found the windows the window list promised.
2. **The window list.** The public `CGWindowListCopyWindowInfo` lists windows on every desktop with their frames, but titles need the Screen Recording permission, and a minimized window on another desktop looks like any other. Automatic saves take their windows from here, because it takes about a tenth of a second and cannot be blocked by an app that is busy quitting.
3. **A walk.** If the first two cannot give a complete answer, Premove switches to each desktop in turn, reads it, and comes back. This is the slow and visible way.

`CGSCopyManagedDisplaySpaces` and `CGSCopySpacesForWindows` say which desktops exist and which one a window is on.

## Moving a window to another desktop

The obvious private call, `CGSMoveWindowsToManagedSpace`, runs and changes nothing when System Integrity Protection is on. Premove does not ask you to turn that protection off. It does what a person would do:

1. Bring the window to the front and press the mouse on its title bar.
2. Pull it a few points and check that the window really follows.
3. While holding it, press control and a digit ("Switch to Desktop N"), or control and an arrow. The desktop changes and the held window comes along.
4. Let go, then read back which desktop the window is on. Only that answer counts as success.

Some details matter:

- An arrow key on a real keyboard carries the Fn and numeric-pad flags. A simulated control-arrow without them is ignored by Mission Control.
- A held window travels only with the Dock's own transition. Switching directly with `CGSManagedDisplaySetCurrentSpace` leaves it behind, so that call is used only when nothing is held.
- After direct switches, windows of other desktops can stay drawn on the screen. One real transition clears them, so every walk and every batch of moves ends with one.
- The mouse press has to land on something that is not a button, a tab or web content. `GrabPoints` and `TabStrip` choose the spot.

Your own input would disturb this, so an event tap swallows it during a restore and the mouse is detached from the pointer. Events that Premove sends carry a marker and pass. Esc, quitting Premove, a crash and a time limit all give the input back. A forced kill skips Premove's own cleanup.

## When macOS refuses the drag

On macOS 27.2 and later, the window server sometimes stops accepting drags that apps with their own title bar start, for the rest of the login. Premove notices that every press moved the window by nothing, remembers the app for this login, and stops trying.

It can then still move the app as a whole with the private `SLSProcessAssignToSpace`, which sends every window of a process to one desktop. That is done only if all of the app's windows belong on that desktop. It works in tests, but it has not been seen yet while macOS was really refusing drags.

## Adding a desktop

Mission Control shows nothing to Accessibility, so its "+" button cannot be pressed the normal way. Premove opens Mission Control, moves the pointer to the top of the screen, takes a screenshot of the right-hand corner and looks for exactly one thin white cross of the right size (`PlusFinder`). It clicks only if two looks agree, and then checks that the number of desktops went up by one. Without the Screen Recording permission it falls back to a measured position, on the main display only.

## Matching windows

A window has no identity that survives a restart. `Matcher` scores each saved window against each open window of the same app: the same file or the same title first, then a similar title, the same place on the screen, and the order within the app. It then picks the assignment with the best total. Windows of different Chrome profiles are never matched with each other.

## The automatic save

macOS asks normal apps to quit first and menu bar apps last. By the time Premove hears that the Mac is shutting down, the other windows are gone. It therefore listens for `com.apple.logoutContinued`, an undocumented notice that is sent just before the quitting begins, and also saves every 10 minutes in case that notice does not come. The save on that notice has not been confirmed at a real restart yet.

For 24 hours after a restart, the timer does not replace a save from before the restart. A save with far fewer windows than the last one is stored separately as `before-restart-partial`, until three in a row agree.
