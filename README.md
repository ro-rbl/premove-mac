# Premove

**Save where your macOS windows live and put them back with one click.**

Premove is a macOS menu bar app and CLI that restores window layouts across every desktop (Space) and connected display—without turning off System Integrity Protection.

> [!NOTE]
> Moving windows between Spaces without disabling SIP relies on private macOS APIs and simulated input, which a macOS update can break. Check **Known limits** below before relying on it.

## Why Premove?

- **Every desktop and monitor** — Captures and restores window positions, sizes, displays, and Spaces after a restart or unplugged monitor.
- **No SIP disable required** — Runs as a normal macOS app built from source with zero networking or analytics.
- **Menu bar + CLI** — Trigger restores from the menu bar, global keyboard shortcuts, or scripts (`premove restore work`).
- **One-step Undo & Tidy** — Revert any restore with Undo, or send stray windows back to their home desktop without resizing them.
- **Automatic safety saves** — Optionally snapshots `before-restart` every 10 minutes and offers a layout popup when displays change (never restores without asking).

## Installation

Requires macOS 14+ (tested on macOS 27 on Apple silicon) and Swift 6+ (`xcode-select --install`).

```bash
git clone https://github.com/ro-rbl/premove-mac.git
cd premove-mac
./install.sh
```

This builds `Premove.app` into `~/Applications`. To install the CLI too:

```bash
./install.sh --cli ~/bin
```

### First-time macOS setup

1. Open **Premove** from `~/Applications` (it lives in the menu bar—no Dock icon).
2. Enable Premove in **System Settings → Privacy & Security → Accessibility**.
3. Turn **off** *Automatically rearrange Spaces based on most recent use* in **System Settings → Desktop & Dock → Mission Control**.
4. Keep the default Mission Control shortcuts (`⌃←`, `⌃→`, `⌃↑`).

<details>
<summary><strong>Optional permissions & rebuilding tips</strong></summary>

| Permission | Needed? | Why |
|---|---|---|
| Accessibility | Yes | Read, move, and resize windows across Spaces. (Your terminal also needs it for the CLI.) |
| Automation (Finder) | Optional | Reopen Finder windows to the right folder. |
| Screen Recording | Optional | Read window titles during autosaves and find Mission Control's `+` button when adding a desktop. Screenshots are deleted immediately. |

macOS ties Accessibility permission to the app signature. Without a signing certificate, ad-hoc signatures change on every rebuild, so either remove and re-add Premove in Accessibility after rebuilding, or create an **Apple Development** certificate in Xcode once (`PREMOVE_SIGN_IDENTITY` selects a specific identity; `PREMOVE_SIGN_IDENTITY=-` forces ad hoc).

</details>

## Usage

### Menu bar

- **Click a saved layout** to restore it (mouse and keyboard lock during the restore; press **Esc** anytime to stop).
- **Save New Layout…** captures every window across every desktop.
- **Tidy Windows** moves windows back to their home desktops while keeping their current sizes.
- **Undo Last Restore** reverts the previous restore in one step.

### CLI

```bash
premove record work              # save every desktop as "work"
premove restore work --dry-run   # preview changes without moving anything
premove restore work             # restore the layout
premove undo                     # revert the last restore
```

<details>
<summary><strong>All CLI commands</strong></summary>

| Command | What it does |
|---|---|
| `premove record <name>` | Save all desktops under `<name>` (replaces existing). |
| `premove list` | List saved layouts. |
| `premove sheet <name> [--csv]` | Print every window with its desktop, position, and size. |
| `premove restore <name> [--dry-run]` | Restore a layout. Filter with `--app`, `--desktop`, or `--display`. |
| `premove tidy [--dry-run]` | Return windows to their home layout desktops (`--home <name>` sets it). |
| `premove verify <name>` | Compare current windows against a layout. |
| `premove undo` | Revert the last restore. |
| `premove autosave` | Save `before-restart` now. |

`record` and `verify` also accept `--current-only`. Exit codes: `0` success, `2` incomplete or diff found, `3` missing permission, `1` other error.

</details>

## Privacy & Storage

Layouts and logs live locally in `~/Library/Application Support/Premove` as plain JSON, and preferences live in `com.premove.Premove`. Treat layout files as private—they store window titles, file paths, and front browser URLs. Premove contains no networking code.

<details>
<summary><strong>Known limits</strong></summary>

- **macOS updates can break it** because Space switching relies on private APIs ([docs/how-it-works.md](docs/how-it-works.md)).
- **Unexplained screen freezes:** On the dev Mac, macOS froze and ended the login 5 times in a month; two followed an autosave running `osascript` (since removed from autosave, still used when reopening Finder windows). If you see freezes, turn off *Save Layout Before Restart* and open an issue.
- **Display-specific layouts:** A layout restores only when the exact same displays are connected.
- **Best-effort window matching:** Windows are matched by app, title, file, desktop, and position; identical titles can swap. Premove restores windows, not tabs or unsaved contents.
- **Other gaps:** Menus must be in English for auto-reopening windows; split views stay in full screen; Undo does not unhide apps or re-enter full screen; tiny off-screen windows (< 200×150 pt) are ignored; unresponsive apps add a ~6 s pause (press Esc to cancel).

</details>

<details>
<summary><strong>Development & Uninstall</strong></summary>

**Build & test** (tests require Xcode for the `Testing` module):
```bash
swift build
swift test
PREMOVE_LIVE_TESTS=1 swift test --no-parallel   # includes live screen tests
```
If the build fails with "was modified during the build", move the repo out of iCloud Drive or set `PREMOVE_SCRATCH_PATH`.

**Uninstall:**
1. Turn off *Launch at Login* and quit Premove.
2. Delete `~/Applications/Premove.app` (and your CLI binary if installed).
3. Remove `~/Library/Application Support/Premove` and run `defaults delete com.premove.Premove`.
4. Remove Premove from **System Settings → Privacy & Security**.

</details>

## License

[MIT](LICENSE)
