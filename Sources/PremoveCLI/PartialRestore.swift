import Foundation
import PremoveKit
import PremoveSystem

/// Partial restore and Tidy: put back part of a layout,
/// or send every window home, without launching, hiding, adding desktops or
/// moving leftovers. Both save the undo buffer first.
public enum PartialRestoreError: Error, CustomStringConvertible, Equatable {
    case nothingSelected(layout: String, asked: String, available: String)
    case noHome
    case homeMissing(String)

    public var description: String {
        switch self {
        case .nothingSelected(let layout, let asked, let available):
            return "Nothing in '\(layout)' matches \(asked). It has: \(available)."
        case .noHome:
            return "No home layout set. Choose one with: premove tidy --home <layout>"
        case .homeMissing(let name):
            return "Home layout '\(name)' no longer exists. Choose one with: premove tidy --home <layout>"
        }
    }
}

/// The layout's app names, in the order they first appear.
private func appNames(_ profile: Profile) -> String {
    var names: [String] = []
    for record in profile.windows where !names.contains(record.appName) { names.append(record.appName) }
    return names.joined(separator: ", ")
}

/// Turns what the user typed into a selection. An app matches its name or
/// bundle id, a screen its UUID or part of its name, case ignored.
public func resolveSelection(app: String?, desktop: Int?, display: String?, profile: Profile,
                             displayNames: [String: String]) throws -> RestoreSelection {
    var apps: Set<String>?
    if let app {
        let wanted = app.lowercased()
        let found = Set(profile.windows.filter { $0.bundleID.lowercased() == wanted || $0.appName.lowercased() == wanted }
                                       .map(\.bundleID))
        guard !found.isEmpty else {
            throw PartialRestoreError.nothingSelected(layout: profile.name, asked: "app '\(app)'", available: appNames(profile))
        }
        apps = found
    }
    var uuid: String?
    if let display {
        let wanted = display.lowercased()
        let uuids = Set(profile.displayFingerprint.displays.map(\.uuid) + profile.windows.map(\.displayUUID)).sorted()
        let found = uuids.filter { $0.lowercased() == wanted || (displayNames[$0]?.lowercased().contains(wanted) ?? false) }
        guard found.count == 1 else {
            let names = uuids.map { displayNames[$0] ?? $0 }.joined(separator: ", ")
            throw PartialRestoreError.nothingSelected(layout: profile.name, asked: "screen '\(display)'", available: names)
        }
        uuid = found[0]
    }
    return RestoreSelection(apps: apps, desktop: desktop, display: uuid)
}

private func describe(_ selection: RestoreSelection, _ profile: Profile) -> String {
    var parts: [String] = []
    if let apps = selection.apps {
        let names = Set(profile.windows.filter { apps.contains($0.bundleID) }.map(\.appName))
        parts.append("app \((names.isEmpty ? apps : names).sorted().joined(separator: ", "))")
    }
    if let desktop = selection.desktop { parts.append("desktop \(desktop)") }
    if let display = selection.display { parts.append("screen \(display)") }
    return parts.isEmpty ? "everything" : parts.joined(separator: " on ")
}

/// What a selection that matched nothing says: the layout's desktops for a
/// desktop criterion, else its apps.
func nothingSelected(_ profile: Profile, _ selection: RestoreSelection,
                     numbering: DesktopNumbering?) -> PartialRestoreError {
    var available = appNames(profile)
    if selection.desktop != nil {
        let desktops = Set(profile.windows.compactMap { record in
            record.spaceOrdinalOnDisplay.map { numbering?.number(display: record.displayUUID, ordinal: $0) ?? $0 }
        }).sorted()
        available = desktops.isEmpty ? "no known desktops" : "desktops " + desktops.map(String.init).joined(separator: ", ")
    }
    return .nothingSelected(layout: profile.name, asked: describe(selection, profile), available: available)
}

/// The records a selection covers; throws when there are none, before
/// anything is scanned, moved or saved.
private func selectedRecords(_ profile: Profile, _ selection: RestoreSelection,
                             numbering: DesktopNumbering?) throws -> [WindowRecord] {
    let selected = profile.windows.filter { selection.includes($0, numbering: numbering) }
    guard !selected.isEmpty else { throw nothingSelected(profile, selection, numbering: numbering) }
    return selected
}

/// Positional arguments, without flags or the values of flags that take one,
/// so `premove restore --app Finder laptop` names the layout.
public func positionalArguments(_ arguments: [String]) -> [String] {
    let valueFlags: Set<String> = ["--app", "--desktop", "--display", "--home"]
    var out: [String] = []
    var skipNext = false
    for argument in arguments {
        if skipNext { skipNext = false; continue }
        if valueFlags.contains(argument) { skipNext = true; continue }
        if !argument.hasPrefix("--") { out.append(argument) }
    }
    return out
}

/// Sets the home layout: it must exist and be one of the user's own (the
/// automatic saves change every 10 minutes).
public func setTidyHome(_ name: String, env: Environment) throws {
    guard !AutoSave.allNames.contains(name) else {
        throw CLIError.usage("'\(name)' is an automatic save and changes every 10 minutes; choose one of your own layouts.")
    }
    _ = try env.store.load(name: name)
    try env.store.saveTidyHome(name)
}

/// Keeps a report's scan gaps for the selected apps only.
private func onlySelectedGaps(_ report: RestoreReport, appNames: Set<String>) -> RestoreReport {
    var kept = RestoreReport()
    for row in report.rows {
        if row.status == .unreadable, !appNames.contains(where: { row.detail.hasPrefix($0 + " — ") }) { continue }
        kept.add(row.status, row.detail, windows: row.windows)
    }
    return kept
}

private func gentleCapabilities(_ env: Environment) -> PlannerCapabilities {
    Narrowing.capabilities(env.capabilities)
}

/// Esc during a scan is a stop, not a failure, as in `commandRestore`.
private func stoppedReport() -> RestoreReport {
    var report = RestoreReport()
    report.add(.note, RestoreReport.stoppedBeforeAnyMoveNote)
    return report
}

/// Window ids an action list places or puts back into full screen.
private func placedIDs(_ actions: [RestoreAction]) -> Set<UInt32> {
    Set(actions.compactMap { action -> UInt32? in
        switch action {
        case .setFrame(let id, _, _), .moveToSpace(let id, _, _), .enterFullScreen(let id): return id
        default: return nil
        }
    })
}

private func executor(_ env: Environment, allDesktops: Bool) -> RestoreExecutor {
    RestoreExecutor(source: env.scanner(allDesktops: allDesktops), launcher: env.launcher,
                    spaces: env.spaces, topology: env.topology,
                    tolerance: env.capabilities.frameTolerance,
                    numbering: env.desktopNumbering, windowsOffScreen: env.windowsOffScreen,
                    learnedUngrabbable: env.rememberUngrabbable(bundleID:),
                    cannotDrag: env.isUngrabbable(bundleID:))
}

public func commandRestoreOnly(name: String, selection: RestoreSelection, env: Environment,
                               allDesktops: Bool = true) throws -> RestoreReport {
    let profile = try env.store.load(name: name)
    _ = try checkDisplays(profile: profile, env: env)
    let numbering = env.desktopNumbering
    let selected = try selectedRecords(profile, selection, numbering: numbering)

    env.spaces.beginSession(desktops: env.spaces.userSpaceOrdinals().values.map(\.count).reduce(0, +))
    defer { env.spaces.endSession() }
    // Full screen is per app: the selected apps leave it, as a restore does
    // for its layout. A window of theirs the narrowed plan does not place
    // (outside the selection, or not found) goes back in afterwards, and so
    // does everything on Esc.
    let fullScreen = env.spaces.exitFullScreen(onlyApps: Set(selected.map(\.bundleID)))
    var placed = Set<UInt32>()
    do {
        let skipWalk = fullScreen.exited.isEmpty
        let (_, undoScan) = try captureUndoScan(for: name, env: env, allDesktops: allDesktops,
                                                skipWalkFor: skipWalk ? profile.windows : nil)
        let capabilities = gentleCapabilities(env)
        var report = try executor(env, allDesktops: allDesktops).run(launches: [], initialScan: undoScan) { live in
            let actions = env.skipUngrabbable(
                Narrowing.gentle(RestorePlanner.planPlacement(profile: profile, live: live, capabilities: capabilities),
                                 profile: profile, live: live, selection: selection, numbering: numbering),
                live: live)
            placed = placedIDs(actions)
            return actions
        }
        let notPlaced = fullScreen.exited.filter { !placed.contains($0) }
        report.addFullScreen(fullScreen, putBack: notPlaced)
        for failure in env.spaces.reenterFullScreen(notPlaced) { report.add(.failed, failure) }
        return onlySelectedGaps(report, appNames: Set(selected.map(\.appName)))
    } catch let error as DesktopMoveError where error == .cancelled {
        for failure in env.spaces.reenterFullScreen(fullScreen.exited) { print("  note: \(failure)") }
        return stoppedReport()
    }
}

/// What `commandRestoreOnly` would do, read only: no session, nothing saved.
public func planRestoreOnly(name: String, selection: RestoreSelection, env: Environment,
                            allDesktops: Bool = true) throws -> (actions: [RestoreAction], scan: AXWindowSource.Scan) {
    let profile = try env.store.load(name: name)
    let current = try checkDisplays(profile: profile, env: env)
    _ = try selectedRecords(profile, selection, numbering: env.desktopNumbering)
    let scan = try env.scanEveryDesktop(fingerprint: current, allDesktops: allDesktops)
    let actions = env.skipUngrabbable(
        Narrowing.gentle(RestorePlanner.planPlacement(profile: profile, live: scan.windows,
                                                      capabilities: gentleCapabilities(env)),
                         profile: profile, live: scan.windows, selection: selection, numbering: env.desktopNumbering),
        live: scan.windows)
    return (actions, scan)
}

private func homeLayout(_ env: Environment) throws -> Profile {
    guard let home = env.store.loadTidyHome() else { throw PartialRestoreError.noHome }
    do { return try env.store.load(name: home) } catch StoreError.notFound { throw PartialRestoreError.homeMissing(home) }
}

/// Every window of the home layout back on its recorded desktop and screen,
/// keeping its size and position. Full-screen windows are left where they
/// are: taking them out means a walk of every desktop, and Tidy is one click.
public func commandTidy(env: Environment, allDesktops: Bool = true) throws -> RestoreReport {
    let profile = try homeLayout(env)
    let current = try checkDisplays(profile: profile, env: env)
    let numbering = env.desktopNumbering

    env.spaces.beginSession(desktops: env.spaces.userSpaceOrdinals().values.map(\.count).reduce(0, +))
    defer { env.spaces.endSession() }
    do {
        let (_, undoScan) = try captureUndoScan(for: profile.name, env: env, allDesktops: allDesktops,
                                                skipWalkFor: profile.windows)
        let capabilities = gentleCapabilities(env)
        return try executor(env, allDesktops: allDesktops).run(launches: [], initialScan: undoScan) { live in
            env.skipUngrabbable(
                Tidy.actions(Narrowing.gentle(RestorePlanner.planPlacement(profile: profile, live: live,
                                                                           capabilities: capabilities),
                                              profile: profile, live: live, selection: .everything, numbering: numbering),
                             live: live, displays: current.displays),
                live: live)
        }
    } catch let error as DesktopMoveError where error == .cancelled {
        return stoppedReport()
    }
}

/// What `commandTidy` would do, read only.
/// `home` plans against that layout without making it the home.
public func planTidy(env: Environment, allDesktops: Bool = true, home: String? = nil) throws -> (home: String, actions: [RestoreAction], scan: AXWindowSource.Scan) {
    let profile = try home.map { try env.store.load(name: $0) } ?? homeLayout(env)
    let current = try checkDisplays(profile: profile, env: env)
    let scan = try env.scanEveryDesktop(fingerprint: current, allDesktops: allDesktops)
    let actions = env.skipUngrabbable(
        Tidy.actions(Narrowing.gentle(RestorePlanner.planPlacement(profile: profile, live: scan.windows,
                                                                   capabilities: gentleCapabilities(env)),
                                      profile: profile, live: scan.windows, selection: .everything,
                                      numbering: env.desktopNumbering),
                     live: scan.windows, displays: current.displays),
        live: scan.windows)
    return (profile.name, actions, scan)
}

