# Premove

Premove is a macOS menu bar app, with a command line tool, that saves where your windows are and puts them back. It covers every desktop (Space) and every connected display, so a restart, a macOS update or an unplugged monitor does not leave you sorting windows by hand.

It moves windows between desktops without turning off System Integrity Protection. To do that it uses private macOS interfaces and simulated mouse and keyboard input, which a macOS update can break. Please read [Known limits](#known-limits) before you rely on it.

## What you need

- macOS 14 or later is what the code allows. It has only been used on macOS 27.0 to 27.3, on one Apple silicon MacBook, partly with an iMac connected over AirPlay as a second display. Other macOS versions and Intel Macs have not been tried.
- Swift 6 or later, from Xcode or from Apple's Command Line Tools (`xcode-select --install`). It was built with Swift 6.4 (Xcode 27) and Swift 6.2.3 (Command Line Tools).
- Building Premove and installing it into `~/Applications` needs no administrator password. Turning on Accessibility for it may ask for one.

Premove is built from source on your Mac. There is no ready-made download, and the app is not notarized by Apple.

## Install

```
git clone https://github.com/ro-rbl/premove-mac.git
cd premove-mac
./install.sh
```

This builds a release version, puts `Premove.app` in `~/Applications`, checks the result and prints the next steps. It does not start the app. Two options:

```
./install.sh --to /Applications      # another folder for the app
./install.sh --cli ~/bin             # also install the premove command, here into ~/bin
```

If Premove is already installed in that folder and running, the script stops and asks you to quit it first. Otherwise it replaces the old copy. Your saved layouts are stored elsewhere and stay.

### First start

1. Open Premove from `~/Applications`. Its icon appears in the menu bar. There is no Dock icon and no window.
2. In System Settings > Privacy & Security > Accessibility, turn Premove on. If it is not in the list, add it with the + button. Until then its menu says "Accessibility permission needed".
3. In System Settings > Desktop & Dock > Mission Control, turn off "Automatically rearrange Spaces based on most recent use". macOS has it on by default. Layouts store desktops by number, so while macOS reorders them, Premove restores sizes and positions but does not move windows between desktops.
4. In System Settings > Keyboard > Keyboard Shortcuts > Mission Control, leave "Move left a space" and "Move right a space" on control-arrow, and "Mission Control" on control-up. Premove presses these shortcuts itself. They are the macOS defaults.
5. If you want Premove to offer your layout after a restart, turn on Settings > Launch at Login in its menu. It is off at first, and Premove can only save and offer layouts while it is running.

### Permissions, and why

| Permission | Needed? | What it is for |
|---|---|---|
| Accessibility | Yes | Reading the windows of other apps, moving and resizing them, and sending the mouse and keyboard input that carries a window to another desktop. |
| Automation, for Finder | Optional | Accessibility does not say which folder a Finder window shows, so Premove asks Finder. macOS asks you once. Without it, Finder windows that have to be reopened do not come back on the right folder. |
| Screen Recording | Optional | Reading window titles during an automatic save, and finding Mission Control's "+" button in a small screenshot of one screen corner when a desktop has to be added. The screenshot is deleted right away. The menu has an item that opens the setting. macOS may also ask the first time a restore has to add a desktop, because Premove takes the screenshot then. |

### Rebuilding and the Accessibility permission

macOS ties the permission to the app's signature. Without a signing certificate the app is signed "ad hoc", and that signature changes with every build. After each rebuild macOS therefore ignores the old permission, even though the switch in System Settings still looks on. You can fix that in one of two ways:

- After a rebuild, select Premove in the Accessibility list, remove it with the − button and add it again with +.
- Create a certificate once, so that the permission survives rebuilds. In Xcode's settings, add your Apple ID under Accounts and create an "Apple Development" certificate under Manage Certificates. `install.sh` uses it from then on. The variable `PREMOVE_SIGN_IDENTITY` selects a particular certificate, and `PREMOVE_SIGN_IDENTITY=-` forces an ad hoc signature.

## Using the menu

- **Your layouts** are at the top. Click one to restore it.
- **Save New Layout…** saves every window on every desktop under a name. If a window is in full screen, Premove takes it out, switches through your desktops and puts it back.
- **Undo Last Restore** puts windows back where they were before the last restore. It goes back one step.
- **Tidy Windows** sends every window of one layout, its "home", back to its desktop and display, and keeps the size and position you gave it since. Choose the home with Edit Layouts > (a layout) > Use as Tidy Home.
- **Edit Layouts** has, for each layout: Update…, Restore Only (one app, one desktop or one screen), Set Shortcut…, Use as Tidy Home, Check for Differences and Delete…, which moves the layout to the Trash.
- **Settings** has Launch at Login, Save Layout Before Restart, Offer Layout After Restart or Screen Change, the shortcuts for Tidy and for the popup, the automatic saves, and Show Saved Layouts in Finder.

Shortcuts are global and need control, option or command. Apart from the two for the popup below, none is set at first.

While Premove is running, two things happen without a click. Each can be turned off in Settings:

- Every 10 minutes, and again when a restart, shutdown or logout begins, Premove saves the current layout as `before-restart`. The save at the start of a restart is new and has not been confirmed at a real one yet. The 10-minute save is the fallback.
- After a restart, or when a display is connected or disconnected, a small popup offers to restore a layout that fits the displays you have now. Control-option-Y accepts and control-option-N declines. The popup never restores anything by itself.

### What a restore does

1. It takes windows of the layout's apps out of full screen.
2. It saves the current state for Undo.
3. It starts apps that are not running and tries to reopen missing windows: from their file, from the app's own New Window or Open Recent menu, or from Chrome's Profiles menu.
4. It moves each window to its desktop and display, and sets its size and position. A window that the layout has in full screen goes back into full screen at the end.
5. Windows that are not part of the layout go to the last desktop, if the layout does not use it, or to a new desktop. An app that is not in the layout and whose windows cannot be moved aside is hidden.

**Your mouse and keyboard are blocked while this runs.** A panel in the corner shows the progress. Press Esc to stop and get them back. Premove never quits an app or closes a window.

## Using the command

Install it with `./install.sh --cli <folder>`. A typical session:

```
premove record work              # save the layout of every desktop as "work"
premove restore work --dry-run   # show what a restore would do, and change nothing
premove restore work
premove undo
```

| Command | What it does |
|---|---|
| `premove record <name>` | Saves the layout of every desktop. An existing layout with that name is replaced. |
| `premove list` | Lists the saved layouts. |
| `premove sheet <name> [--csv]` | Prints every window of a layout with its desktop, position and size. |
| `premove restore <name> [--dry-run]` | Restores a layout. |
| `premove restore <name> --app Finder` | Restores one app. `--desktop 2` and `--display <part of its name>` work the same way. |
| `premove tidy [--dry-run]` | Sends windows back to their desktops in the home layout. |
| `premove tidy --home <name>` | Chooses the home layout and moves nothing. |
| `premove verify <name>` | Compares the current windows with a layout. |
| `premove undo` | Reverts the last restore. |
| `premove autosave` | Saves `before-restart` now. |

`record` and `verify` accept `--current-only` for just the desktop on screen. The exit code is 0 for success, 2 when something could not be done or `verify` found a difference, 3 when the permission is missing, and 1 for other errors.

The command uses the permissions of the terminal app you run it from, not those of Premove.app. Your terminal therefore needs Accessibility too.

## What is saved, and where

Everything stays in `~/Library/Application Support/Premove`: the layouts (`profiles/`), the Undo state, the name of the home layout, a list of apps that macOS refused to let it drag, and short logs. Settings are in the preferences domain `com.premove.Premove`.

**Treat these files as private.** A layout holds the title of every window, which can include document names, mail subjects and chat names. It also holds the file or folder a window shows and, for browsers that report it, the web address of the front tab. The files are plain JSON and are not encrypted. The automatic save writes them without asking, unless you turn it off.

Premove contains no networking code. It sends nothing anywhere, has no analytics and does not check for updates.

## Known limits

- **macOS updates can break it.** Reading and switching desktops relies on private macOS interfaces, and adding a desktop relies on how Mission Control looks. [How it works](docs/how-it-works.md) has the details.
- **Unexplained screen freezes.** On the Mac it was developed on, the screen froze and macOS ended the login five times within a month. Two of those came right after an automatic save had started a helper program (`osascript`). That is a likely trigger, not a proven one, and the other freezes came at other times. The automatic save no longer starts that program, but the change is too recent to say whether it helped. Reopening a Finder window during a restore still starts it. If your screen freezes, turn off Save Layout Before Restart, and please open an issue.
- **An app that does not answer slows everything down.** Premove waits about six seconds for it, and if it has to visit every desktop, it waits again on each one. With seven desktops, one undo was still running after 45 seconds this way. Esc stops it.
- **Windows are matched by a guess.** macOS gives windows new identifiers after a restart, so Premove goes by app, title, file, desktop and position. Windows with the same title can be swapped.
- **It restores windows, not their contents.** Browser tabs, terminal sessions and unsaved documents are up to each app.
- **A layout belongs to its displays.** It restores only when exactly the same displays are connected. Save one layout for each setup.
- **Some windows refuse to be dragged.** On macOS 27.2 and later, macOS sometimes stops letting apps with their own title bar (Chrome, for example) be dragged until you log out. Premove then tries to move the whole app if all its windows belong on one desktop. That works in tests, but it has not been seen yet while macOS was really refusing drags. Otherwise it leaves them and says so.
- **Split views** are left in full screen, because macOS offers no way to put one back together.
- **Menus have to be in English** for reopening windows through New Window, Open Recent or Chrome's Profiles menu.
- **The automatic save is less complete than Save New Layout.** It leaves out windows in full screen, windows of hidden apps and minimized windows on the desktop on screen. Minimized windows on another desktop are stored as normal windows. For a Finder window it can keep an older folder than the one shown now.
- **Very small windows** (under 200 by 150 points) on desktops that are not on screen are ignored.
- **Undo has gaps.** It does not show an app again that the restore had hidden, and it does not put windows back into full screen.
- **Leftover desktops.** Restoring the same layout a second time can add an empty desktop.
- **Tidy skips some windows without saying so**, when the desktop they belong on no longer exists.
- "Displays have separate Spaces" turned off has not been tried. Neither has force-quitting Premove in the middle of a restore. Quitting it normally gives the mouse and keyboard back.

## Uninstall

1. In the menu, turn off Settings > Launch at Login if it is on, then choose Quit Premove.
2. Move `Premove.app` from `~/Applications` to the Trash. If you installed the command, delete `premove` from the folder you chose.
3. To delete your layouts and logs as well, move the folder `~/Library/Application Support/Premove` to the Trash. To delete the settings, run `defaults delete com.premove.Premove`.
4. In System Settings > Privacy & Security, remove Premove under Accessibility and, if you allowed them, under Screen & System Audio Recording and Automation.

## Development

```
swift build
swift test
```

The tests need Xcode; the Command Line Tools alone do not have the `Testing` module. `Scripts/make-app.sh` builds the app bundle into `build/` without installing it. A few tests are skipped by default because they need a real screen, the Accessibility permission, and start an app; `PREMOVE_LIVE_TESTS=1 swift test --no-parallel` includes them. With `PREMOVE_TRACE_MOVES=1` the command prints every step of a restore with its timing.

If the build stops with "was modified during the build", the folder is probably synced by iCloud Drive. Clone it somewhere else, or set `PREMOVE_SCRATCH_PATH` to a folder outside iCloud.

The code is in four parts: `PremoveKit` (matching and planning, no system calls), `PremoveSystem` (everything that touches macOS), `PremoveCLI` and `PremoveMenu` (the commands and the menu, without a user interface), and the two programs `premove` and `premove-app`.

## License

MIT. See [LICENSE](LICENSE).
