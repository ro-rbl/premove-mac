/// Turns a saved profile plus the world as it currently is into an ordered
/// list of actions. Pure: no system calls, no clock, no randomness, so a plan
/// can be printed by `--dry-run`, pinned by golden tests, and diffed.
public enum RestorePlanner {

    /// True when two frames agree to within `tolerance` points on all four
    /// edges. Used to skip a `setFrame` for a window already in place.
    static func within(_ tolerance: Double, _ a: Rect, _ b: Rect) -> Bool {
        abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// Pass one: what must be launched before placement can be planned.
    ///
    /// Planning is two passes because launching changes the world. Trying to
    /// plan placement for an app that is not running yet would mean guessing
    /// what windows it will open; instead the executor performs the launches,
    /// re-observes, and asks for pass two against the world that now exists.
    /// That also keeps matching out of the executor.
    public static func planLaunches(profile: Profile,
                                    runningBundleIDs: Set<String>,
                                    capabilities: PlannerCapabilities = PlannerCapabilities(spacesAvailable: false)) -> [RestoreAction] {
        var seen = Set<String>()
        var actions: [RestoreAction] = []
        for record in profile.windows {
            guard !runningBundleIDs.contains(record.bundleID), seen.insert(record.bundleID).inserted else { continue }
            actions.append(.launch(bundleID: record.bundleID))
            actions.append(.awaitWindows(bundleID: record.bundleID, timeout: capabilities.launchTimeout))
        }
        return actions
    }

    /// Pass two: placement against the world as it now exists.
    ///
    /// `ungrabbable`: apps, by bundle ID, whose windows will stay where they are.
    /// Their moves are planned like any other, because
    /// `UngrabbableApps.skipping` turns those into the row that says so, but
    /// no desktop is added for one.
    public static func planPlacement(profile: Profile,
                                     live: [LiveWindow],
                                     capabilities: PlannerCapabilities,
                                     ungrabbable: Set<String> = []) -> [RestoreAction] {
        var actions: [RestoreAction] = []
        let numbering = capabilities.desktopNumbering

        if !capabilities.spacesAvailable {
            let why = capabilities.spacesUnavailableReason.map { " (\($0))" } ?? ""
            actions.append(.limitation(message: "Desktop assignment unavailable\(why); restoring size and position only."))
        }

        var result = Matcher.match(records: profile.windows, live: live)
        // Windows of an app the recording could not read: the layout says
        // nothing about them, so they are neither leftovers nor strays.
        let unread = Set(profile.unreadableBundles ?? [])
        let untouched = (result.strays + result.extras).filter { unread.contains($0.bundleID) }
        result.strays.removeAll { unread.contains($0.bundleID) }
        result.extras.removeAll { unread.contains($0.bundleID) }
        var noted = Set<String>()
        for window in untouched where noted.insert(window.bundleID).inserted {
            actions.append(.note(message: "\(window.appName)'s windows were left where they are: it did not "
                                        + "answer when this layout was recorded, so the layout does not know them."))
        }

        // Deterministic order: by bundle, then by the record's saved position.
        // A total order, not a partial one. Sorting by bundle and saved
        // position alone leaves ties between windows of the same app recorded
        // at the same index, and a tie means the emitted action order depends
        // on how the matches happened to be built. Window id breaks it.
        let ordered = result.matches.sorted {
            if $0.record.bundleID != $1.record.bundleID { return $0.record.bundleID < $1.record.bundleID }
            if $0.record.indexInApp != $1.record.indexInApp { return $0.record.indexInApp < $1.record.indexInApp }
            return $0.window.id < $1.window.id
        }

        // Desktops a planned move needs that the display does not have yet —
        // added first, on whichever display needs them (a layout can need
        // desktops 3 and 4 of an external display after macOS has moved those
        // to the built-in one). Counted from planned moves only:
        // a record with no open window adds nothing, nor does a window that
        // will not be dragged.
        var counts = capabilities.desktopCounts
        for (display, needed) in neededDesktops(ordered, capabilities, ungrabbable).sorted(by: { $0.key < $1.key }) {
            guard let have = counts[display], needed > have, canCreate(on: display, capabilities) else { continue }
            for _ in have..<needed { actions.append(.createDesktop(displayUUID: display)) }
            counts[display] = needed
        }

        var unhidden = Set<String>()
        // Only an app the layout had visible. One hidden when the layout was
        // recorded is hidden where it belongs.
        for match in ordered where match.window.isHidden && !match.record.isHidden {
            if unhidden.insert(match.window.bundleID).inserted {
                actions.append(.unhideApp(bundleID: match.window.bundleID))
            }
        }

        for match in ordered {
            // Minimized when recorded and minimized now: already where the
            // layout has it. Un-minimizing it would undo the layout, and a
            // minimized window cannot be dragged to a desktop or framed.
            if leftInTheDock(match) {
                // Recorded minimized: that is what was asked. Unknown: it may
                // be a window the restore minimized, so say so.
                if !match.record.isMinimized {
                    actions.append(.note(message: "\(match.record.appName) “\(match.record.title)” is minimized and "
                        + "was left in the Dock: it was on another desktop, where whether it was minimized "
                        + "could not be seen. Click it in the Dock if it should be open."))
                }
                continue
            }
            if match.window.isMinimized {
                actions.append(.unminimize(windowID: match.window.id))
            }
            // Leaving full screen is required before any frame can be set.
            if match.window.isFullScreen, !match.record.isFullScreen {
                actions.append(.exitFullScreen(windowID: match.window.id))
            }
            // Space first: crossing a Space can perturb the frame.
            var moved = false
            // A desktop number only means something on its own display:
            // MacBook desktop 1 is not iMac desktop 1.
            let otherDisplay = match.window.displayUUID != match.record.displayUUID
            if let ordinal = match.record.spaceOrdinalOnDisplay,
               otherDisplay || ordinal != match.window.spaceOrdinalOnDisplay {
                // Only a window whose desktop was read: nil means on every
                // desktop or on a full-screen space, which the drag cannot
                // carry, and which was left alone before moving existed.
                if capabilities.spacesAvailable, match.window.spaceOrdinalOnDisplay != nil,
                   !ungrabbable.contains(match.window.bundleID),
                   let have = counts[match.record.displayUUID], ordinal > have {
                    // Could not be added (above): a move there is certain to fail.
                    // Not said of an ungrabbable window: none was added for it,
                    // and that is not why it stays.
                    actions.append(.missingDesktop(message:
                        "\(match.record.appName) \"\(match.record.title)\" belongs on desktop "
                        + "\(numbering.number(display: match.record.displayUUID, ordinal: ordinal)), but that display has "
                        + "only \(have) desktops and one cannot be added there; left where it is.",
                        windowID: match.window.id))
                } else if capabilities.spacesAvailable, match.window.spaceOrdinalOnDisplay != nil {
                    // The drag moves a window between desktops of the display
                    // it is on, so a window on the wrong display is first
                    // carried across by a frame write. It lands on the desktop
                    // that display is showing, and the move takes it on from
                    // there. Tried with an iMac over AirPlay as the second
                    // display.
                    if otherDisplay {
                        actions.append(.setFrame(windowID: match.window.id,
                                                 displayUUID: match.record.displayUUID,
                                                 frameInDisplay: match.record.frameInDisplay))
                    }
                    actions.append(.moveToSpace(windowID: match.window.id,
                                                displayUUID: match.record.displayUUID,
                                                ordinal: ordinal))
                    moved = true
                } else if !otherDisplay, let actual = match.window.spaceOrdinalOnDisplay {
                    // Same display only: across displays the frame write
                    // below already carries the window over, and "desktop 3,
                    // recorded on desktop 1" would compare two displays' numbers.
                    // The move is impossible here, so this is the whole remedy:
                    // say which window, where it belongs, and where it is. A nil
                    // `actual` is left alone — an unreadable desktop is not a
                    // wrong one, and naming a desktop we did not observe would
                    // be the fabricated instruction the unmatched-record note
                    // already refuses to write.
                    let name = match.record.title.isEmpty
                        ? match.record.appName
                        : "\(match.record.appName) \"\(match.record.title)\""
                    actions.append(.wrongDesktop(message:
                        "\(name) is on desktop \(numbering.number(display: match.window.displayUUID, ordinal: actual)), "
                        + "recorded on desktop \(numbering.number(display: match.record.displayUUID, ordinal: ordinal)) — "
                        + "restore cannot move it right now; drag it across in Mission Control",
                        windowID: match.window.id))
                }
            }
            // frameTolerance is honoured here rather than left declared and
            // unread. A window already where it belongs needs no AX write, and
            // every avoided write is one fewer chance to disturb a window that
            // was already correct.
            //
            // A move always gets one: the move is a synthetic drag and leaves
            // the window a few points off (4pt measured, the drag threshold),
            // so the pre-move frame no longer says anything.
            if !match.record.isFullScreen,
               moved
                || !within(capabilities.frameTolerance,
                           match.window.frameInDisplay, match.record.frameInDisplay)
                || match.window.displayUUID != match.record.displayUUID {
                actions.append(.setFrame(windowID: match.window.id,
                                         displayUUID: match.record.displayUUID,
                                         frameInDisplay: match.record.frameInDisplay))
            }
        }

        // Full screen last: it invalidates any frame set before it.
        for match in ordered where match.record.isFullScreen && !match.window.isFullScreen {
            actions.append(.enterFullScreen(windowID: match.window.id))
        }

        // A record with no live window becomes a note, never a silent drop.
        // The user must be able to see what the restore could not do.
        //
        // Naming the desktop matters now that `record` walks all of them.
        // Accessibility enumerates only the desktop on screen, so a profile
        // routinely holds windows that cannot be seen from where the user is
        // standing — and a bare "no window found for Terminal" sends them
        // hunting a window sitting in plain sight one desktop over. A nil
        // ordinal is left unmentioned rather than guessed: it means the desktop
        // could not be read (a full-screen space, or a window pinned to every
        // desktop), and inventing one there would be a fabricated instruction.
        for record in result.unmatchedRecords {
            var message = "No window found for \(record.appName) (\(record.bundleID))"
            if let ordinal = record.spaceOrdinalOnDisplay {
                message += ", recorded on desktop \(numbering.number(display: record.displayUUID, ordinal: ordinal))"
            }
            actions.append(.notFound(message: message + "; left unplaced."))
        }

        // Leftovers — windows that were not open when the layout was recorded —
        // go to a desktop of their own, so the restored desktops hold only what
        // the layout holds.
        let asideBundles = planLeftovers(result: result, live: live, counts: counts, capabilities: capabilities,
                                         ungrabbable: ungrabbable, into: &actions)

        // Strays last, so a mistake here cannot disturb placement already done.
        // An app whose leftover windows are moved aside, now or by an earlier
        // restore, is not hidden on top of that: hiding it would hide the
        // windows that were moved. Nor
        // is one with a full-screen window: that window is on its own space,
        // not one of the layout's desktops, and hiding it left the space
        // showing nothing (seen with Dictionary).
        let fullScreenApps = Set(live.filter(\.isFullScreen).map(\.bundleID))
        var hidden = Set<String>()
        for stray in result.strays
        where !asideBundles.contains(stray.bundleID) && !fullScreenApps.contains(stray.bundleID)
            && hidden.insert(stray.bundleID).inserted {
            actions.append(.hideApp(bundleID: stray.bundleID))
        }

        return actions
    }

    /// True when `inner` lies within `outer`, a bigger window of the same app
    /// on the same display and desktop.
    static func isInside(_ inner: LiveWindow, _ outer: LiveWindow) -> Bool {
        guard inner.id != outer.id, inner.bundleID == outer.bundleID, inner.displayUUID == outer.displayUUID,
              inner.spaceOrdinalOnDisplay == outer.spaceOrdinalOnDisplay else { return false }
        let a = inner.frameInDisplay, b = outer.frameInDisplay
        guard a.width * a.height < b.width * b.height else { return false }
        return a.x >= b.x && a.y >= b.y && a.x + a.width <= b.x + b.width && a.y + a.height <= b.y + b.height
    }

    /// The desktop leftovers go to on a display: the last one, if the layout
    /// recorded nothing there, otherwise a new one after it. Nil when neither.
    ///
    /// Reusing a free last desktop is what keeps a second restore from adding a
    /// second desktop: last time's leftovers are already there and stay put.
    public static func leftoverDesktop(desktopCount: Int, recordedOrdinals: Set<Int>,
                                       canCreate: Bool) -> (ordinal: Int, create: Bool)? {
        if desktopCount >= 2, !recordedOrdinals.contains(desktopCount) { return (desktopCount, false) }
        if desktopCount >= 1, canCreate { return (desktopCount + 1, true) }
        return nil
    }

    static func canCreate(on display: String, _ capabilities: PlannerCapabilities) -> Bool {
        capabilities.canCreateDesktop && capabilities.desktopCreationDisplays?.contains(display) != false
    }

    /// A minimized window the record does not ask to bring back: recorded
    /// minimized, or recorded from the window list on a desktop not on screen,
    /// which cannot see minimizing (a restore's undo buffer when the walk was
    /// skipped). Un-minimizing it would change a window the restore never
    /// touched; it cannot be dragged or framed while minimized either.
    static func leftInTheDock(_ match: Match) -> Bool {
        match.window.isMinimized && (match.record.isMinimized || match.record.minimizedUnknown == true)
    }

    /// The desktop a match's window has to move to, nil when it does not have
    /// to — the same conditions as the move itself in `planPlacement`.
    static func destination(_ match: Match) -> Int? {
        guard !leftInTheDock(match),
              let ordinal = match.record.spaceOrdinalOnDisplay, match.window.spaceOrdinalOnDisplay != nil,
              match.window.displayUUID != match.record.displayUUID
                  || ordinal != match.window.spaceOrdinalOnDisplay else { return nil }
        return ordinal
    }

    /// Per display, the highest desktop a window will really be moved to.
    static func neededDesktops(_ matches: [Match], _ capabilities: PlannerCapabilities,
                               _ ungrabbable: Set<String>) -> [String: Int] {
        guard capabilities.spacesAvailable else { return [:] }
        var needed: [String: Int] = [:]
        for match in matches where !ungrabbable.contains(match.window.bundleID) {
            guard let ordinal = destination(match) else { continue }
            needed[match.record.displayUUID] = max(needed[match.record.displayUUID] ?? 0, ordinal)
        }
        return needed
    }

    /// Returns the bundle IDs of the apps with a window aside: a move there
    /// planned, or already on the leftovers' desktop (a second restore plans
    /// no move for those, and must not hide the app for it).
    private static func planLeftovers(result: MatchResult, live: [LiveWindow], counts: [String: Int],
                                      capabilities: PlannerCapabilities, ungrabbable: Set<String>,
                                      into actions: inout [RestoreAction]) -> Set<String> {
        guard capabilities.spacesAvailable, capabilities.leftoverCap > 0 else { return [] }
        // Only windows a drag can carry: on screen, on exactly one known
        // desktop, and not sitting inside another window of the same app — an
        // overlay with no title bar of its own, like Chess's board, which
        // goes wherever its window goes (dragging it fails).
        let movable = (result.strays + result.extras).filter { window in
            !window.isMinimized && !window.isHidden && !window.isFullScreen && window.spaceOrdinalOnDisplay != nil
                && !live.contains { isInside(window, $0) }
        }
        // A window that will not be dragged to its desktop does not claim it.
        // That can be the very desktop added for the leftovers last time: were
        // it taken for the layout's, a second restore would add another, move
        // them on and leave this one empty.
        let claims = result.unmatchedRecords
            + result.matches.filter { !ungrabbable.contains($0.window.bundleID) || destination($0) == nil }.map(\.record)
        var aside = Set<String>()
        for display in Set(movable.map(\.displayUUID)).sorted() {
            // After any desktops added for the layout itself, so the two
            // cannot both add one.
            guard let count = counts[display] else { continue }
            let recorded = Set(claims.filter { $0.displayUUID == display }.compactMap(\.spaceOrdinalOnDisplay))
            guard let spare = leftoverDesktop(desktopCount: count, recordedOrdinals: recorded,
                                              canCreate: canCreate(on: display, capabilities)) else {
                continue
            }
            let alreadyThere = Set(movable
                .filter { $0.displayUUID == display && $0.spaceOrdinalOnDisplay == spare.ordinal }.map(\.bundleID))
            let toMove = movable
                .filter { $0.displayUUID == display && $0.spaceOrdinalOnDisplay != spare.ordinal }
                .sorted { ($0.spaceOrdinalOnDisplay ?? 0, $0.id) < ($1.spaceOrdinalOnDisplay ?? 0, $1.id) }
            guard toMove.count <= capabilities.leftoverCap else {
                actions.append(.note(message:
                    "\(toMove.count) window(s) that were not open when this layout was recorded were left "
                    + "where they are — more than \(capabilities.leftoverCap), and each move takes ~5–15s."))
                aside.formUnion(alreadyThere.subtracting(toMove.map(\.bundleID)))
                continue
            }
            aside.formUnion(alreadyThere)
            // Ungrabbable leftovers stay in `toMove`: that is what gives them
            // their row and keeps their app from being hidden. They add nothing.
            if spare.create, toMove.contains(where: { !ungrabbable.contains($0.bundleID) }) {
                actions.append(.createDesktop(displayUUID: display))
            }
            for window in toMove {
                actions.append(.moveToSpace(windowID: window.id, displayUUID: display, ordinal: spare.ordinal))
                // The drag leaves it a few points off; put it back where it was.
                actions.append(.setFrame(windowID: window.id, displayUUID: display,
                                         frameInDisplay: window.frameInDisplay))
                aside.insert(window.bundleID)
            }
        }
        return aside
    }
}
