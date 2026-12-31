import Foundation
import PremoveKit
import PremoveSystem
import PremoveCLI

let arguments = Array(CommandLine.arguments.dropFirst())
let env = Environment()

/// `record` and `verify` read every desktop unless told not to, which can mean
/// switching through them (~0.8s each); --current-only is the escape hatch for
/// when that is not wanted.
let allDesktops = !arguments.contains("--current-only")

/// Positional arguments only. Reading the profile name as `arguments[1]` would
/// take the flag as the name in `premove record --current-only work`, saving a
/// profile called "current-only" and reporting success.
let positional = positionalArguments(arguments)

/// The value after a flag (`--app Finder`). A flag with nothing after it, or
/// another flag after it, is a usage error rather than an empty value.
func flagValue(_ flag: String) throws -> String? {
    guard let index = arguments.firstIndex(of: flag) else { return nil }
    guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") else { throw CLIError.usage(usage) }
    return arguments[index + 1]
}

do {
    switch arguments.first {
    case "record":
        guard positional.count >= 2 else { throw CLIError.usage(usage) }
        try commandRecord(name: positional[1], env: env, allDesktops: allDesktops)

    case "autosave":
        // What the menu bar app does before a restart, by hand: ~100ms, no
        // desktop switching. Handy right before installing an update.
        let started = Date()
        let snapshot = try QuickSnapshot.capture(topology: env.topology)
        let outcome = try commandAutoSave(env: env, windows: snapshot.windows,
                                          fingerprint: snapshot.fingerprint, lowRunBefore: 0)
        print("Saved '\(outcome.savedAs)': \(outcome.windows) window(s) in "
            + "\(Int(Date().timeIntervalSince(started) * 1000))ms, no desktops switched.")
        if outcome.decision == .partial {
            print("note: far fewer windows than the last '\(AutoSave.name)', so that one was kept and this "
                + "went to '\(AutoSave.partialName)'.")
        }

    case "sheet":
        guard positional.count >= 2 else { throw CLIError.usage(usage) }
        let profile = try env.store.load(name: positional[1])
        print(arguments.contains("--csv") ? LayoutSheet.csv(profile) : LayoutSheet.markdown(profile))

    case "list":
        try commandList(env: env)

    case "restore" where ["--app", "--desktop", "--display"].contains(where: arguments.contains):
        guard positional.count >= 2 else { throw CLIError.usage(usage) }
        let name = positional[1]
        var desktop: Int?
        if let text = try flagValue("--desktop") {
            guard let number = Int(text) else { throw CLIError.usage(usage) }
            desktop = number
        }
        let selection = try resolveSelection(app: try flagValue("--app"), desktop: desktop,
                                             display: try flagValue("--display"),
                                             profile: try env.store.load(name: name),
                                             displayNames: OfferPanel.screenNames())
        if arguments.contains("--dry-run") {
            let plan = try planRestoreOnly(name: name, selection: selection, env: env, allDesktops: allDesktops)
            print("Plan for part of '\(name)':")
            for action in plan.actions { print("  " + describe(action, numbering: env.desktopNumbering)) }
            print("\n\(plan.actions.count) action(s). Nothing was changed.")
            reportScanGaps(plan.scan)
        } else {
            let report = try commandRestoreOnly(name: name, selection: selection, env: env, allDesktops: allDesktops)
            print(report.rendered())
            if !report.stoppedBeforeAnyMove { print("\nUndo with: premove undo") }
            if !report.failed.isEmpty { exit(2) }
        }

    case "tidy":
        let home = try flagValue("--home")
        if let home, !arguments.contains("--dry-run") {
            try setTidyHome(home, env: env)
            print("Home layout for tidy: \(home)")
        } else if arguments.contains("--dry-run") {
            // With --home: a plan against that layout, nothing saved.
            let plan = try planTidy(env: env, allDesktops: allDesktops, home: home)
            print("Tidy plan (home '\(plan.home)'):")
            for action in plan.actions { print("  " + describe(action, numbering: env.desktopNumbering)) }
            print("\n\(plan.actions.count) action(s). Nothing was changed.")
            reportScanGaps(plan.scan)
        } else {
            let report = try commandTidy(env: env, allDesktops: allDesktops)
            print(report.rendered())
            if !report.stoppedBeforeAnyMove { print("\nUndo with: premove undo") }
            if !report.failed.isEmpty { exit(2) }
        }

    case "restore":
        guard positional.count >= 2 else { throw CLIError.usage(usage) }
        if arguments.contains("--dry-run") {
            let (_, launches, placement, scan) = try buildPlan(profileName: positional[1], env: env,
                                                               allDesktops: allDesktops)
            print("Plan for '\(positional[1])':")
            for action in launches + placement { print("  " + describe(action, numbering: env.desktopNumbering)) }
            // Not in the plan proper: these are decided after the launches,
            // against the world they leave. Shown for apps already running.
            let profile = try env.store.load(name: positional[1])
            let running = env.launcher.runningBundleIDs()
            for record in WindowReopen.missing(recorded: profile.windows, live: scan.windows, running: running,
                                               reopenedFromFile: DocumentReopen.missing(recorded: profile.windows,
                                                                                        live: scan.windows)) {
                let folder = record.documentURL.map { " in \($0)" } ?? ""
                print("  new-window    \(record.appName) “\(record.title)”\(folder)")
            }
            print("\n\(launches.count + placement.count) action(s). Nothing was changed.")
            reportScanGaps(scan)
        } else {
            // Deliberately NOT buildPlan: its scan exists to render a dry run,
            // and the executing path discards the placement it produces and
            // replans against a fresh scan anyway. With a walk costing ~0.8s per
            // desktop, keeping it meant walking the machine three times per
            // restore instead of twice — several seconds of the user's screen
            // moving to build a plan that is thrown away.
            let report = try commandRestore(name: positional[1], env: env, allDesktops: allDesktops)
            print(report.rendered())
            // Nothing to undo when it stopped before anything moved.
            if !report.stoppedBeforeAnyMove { print("\nUndo with: premove undo") }
            // A restore that half-worked must not look like a success to a
            // script. The report already spells out every failure.
            if !report.failed.isEmpty { exit(2) }
        }

    case "verify":
        guard positional.count >= 2 else { throw CLIError.usage(usage) }
        let rows = try commandVerify(name: positional[1], env: env, allDesktops: allDesktops)
        // Nonzero exit on anything that is not ok, so this is usable as a gate.
        if rows.contains(where: { $0.verdict != .ok }) { exit(2) }

    case "undo":
        let report = try commandUndo(env: env, allDesktops: allDesktops)
        print(report.rendered())
        if !report.failed.isEmpty { exit(2) }

    case "--help", "-h", nil:
        print(usage)

    default:
        throw CLIError.usage(usage)
    }
} catch let error as PermissionError {
    // Distinct exit code so a script can tell "not permitted" from "bad usage".
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(3)
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
