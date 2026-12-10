import Foundation
import Darwin

// libsystem, the same call Claude's own `disclaimer` helper uses. Not in the public headers.
@_silgen_name("responsibility_spawnattrs_setdisclaim")
func responsibility_spawnattrs_setdisclaim(_ attrs: UnsafeMutablePointer<posix_spawnattr_t?>, _ disclaim: Int32) -> Int32

// The program macOS starts when you open an account app (Claude Work.app).
// It refreshes this account's copy of Claude if the installed Claude has been updated,
// then becomes Claude itself, pointed at this account's own data folder.

func fail(_ message: String) -> Never {
    let alert = Process()
    alert.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    let safe = message.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'")
    alert.arguments = ["-e", "display alert \"Claude Accounts\" message \"\(safe)\""]
    try? alert.run()
    alert.waitUntilExit()
    exit(1)
}

var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
var pathSize = UInt32(pathBuffer.count)
guard _NSGetExecutablePath(&pathBuffer, &pathSize) == 0 else { fail("Could not work out where this account app lives.") }
let launcherURL = URL(fileURLWithPath: String(cString: pathBuffer)).resolvingSymlinksInPath()
let wrapper = launcherURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

guard let configData = try? Data(contentsOf: wrapper.appendingPathComponent("Contents/profile.json")),
      let config = try? JSONDecoder().decode(LaunchConfig.self, from: configData) else {
    fail("This account app has lost its settings. Open Claude Accounts and recreate it.")
}

// Pick up a newer Claude, but never swap files under an account that is already open.
let source = URL(fileURLWithPath: config.sourceApp)
if Core.runningPIDs(wrapper: wrapper).isEmpty, Core.needsRuntimeSync(wrapper: wrapper, source: source) {
    do {
        try Core.syncRuntime(wrapper: wrapper, source: source)
        try Core.writeSkeleton(wrapper: wrapper, id: config.id, displayName: config.displayName)
    } catch {
        // Keep going with the copy we already have, if there is one.
        FileHandle.standardError.write("claude-accounts: refresh skipped: \(error.localizedDescription)\n".data(using: .utf8)!)
    }
}

// Start Claude through the link inside this app, so macOS sees it as this account's app.
let target = wrapper.appendingPathComponent("Contents/MacOS/Claude").path
guard FileManager.default.isExecutableFile(atPath: target) else {
    fail("Claude isn't installed at \(config.sourceApp), so this account can't start. Install Claude, then open this account again.")
}
try? FileManager.default.createDirectory(atPath: config.dataDir, withIntermediateDirectories: true)

// This account never updates itself: the installed Claude updates, and accounts copy it at next launch.
setenv("DISABLE_UPDATE_CHECK", "1", 1)
for (key, value) in config.env { setenv(key, value, 1) }

// Once Claude is up, take its inner copy back out of the macOS app registry (see Core.hidePayload).
Core.hidePayload(of: wrapper, delays: [4, 10, 30])

let passthrough = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn") }
let arguments = [target, "--user-data-dir=\(config.dataDir)"] + passthrough
var cArguments: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
cArguments.append(nil)

// Become Claude in this same process (SETEXEC keeps the pid, so the Dock tile stays this account's),
// and disclaim responsibility. Without the disclaim, macOS privacy checks (Accessibility, Screen
// Recording: computer use) are made against this ad-hoc signed wrapper, whose grant never matches
// the Anthropic-signed Claude that is actually running, so they are denied even when switched on.
// Disclaimed, the running Claude answers for itself and uses the original Claude's grants.
var attrs: posix_spawnattr_t? = nil
posix_spawnattr_init(&attrs)
posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETEXEC))
_ = responsibility_spawnattrs_setdisclaim(&attrs, 1)
var pid: pid_t = 0
let spawnError = posix_spawn(&pid, target, nil, &attrs, cArguments, environ)
// Only reached if the spawn failed: fall back to a plain exec.
FileHandle.standardError.write("claude-accounts: disclaimed start failed (\(spawnError)), using exec\n".data(using: .utf8)!)
execv(target, cArguments)
fail("Could not start Claude: \(String(cString: strerror(errno))).")
