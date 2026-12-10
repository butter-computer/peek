import Cocoa
import ServiceManagement

// MARK: - Keeping Peek alive
// Peek runs as a launchd agent (~/Library/LaunchAgents/dev.nihal.peek.keepalive.plist):
// launchd starts it at login and starts it again whenever it exits other than by Quit: a
// crash, a hang caught below, or Peek restarting itself after failing to recover. A copy
// opened by hand (Finder, Spotlight, `open`) hands over to the agent and leaves, so the
// copy running is always one launchd will bring back.
//
// (A plain agent file rather than SMAppService.agent: that one pins the exact build it
// registered, and these ad-hoc-signed builds change with every compile.)

let agentLabel = "dev.nihal.peek.keepalive"
private let installedApp = "/Applications/Peek.app"
private var agentPlist: URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
}
private var domain: String { "gui/\(getuid())" }

var launchedByLaunchd: Bool {
    ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == agentLabel
}

/// Open at login (and kept running): on unless turned off from the menu.
var agentWanted: Bool {
    get { !UserDefaults.standard.bool(forKey: "agentOff") }
    set { UserDefaults.standard.set(!newValue, forKey: "agentOff") }
}

private var installed: Bool { Bundle.main.bundlePath == installedApp }

/// Called first thing at launch. Returns false when this copy should leave (another copy
/// is, or will be, the one running).
func takeOverOrHandOff() -> Bool {
    let me = getpid()
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        .filter { $0.processIdentifier != me }
    if launchedByLaunchd {
        for o in others { o.terminate() }       // a hand-opened copy: the agent's wins
        return true
    }
    guard installed else { return others.isEmpty }   // dev builds run as they are
    cleanUpOldLoginItems()
    if agentWanted && installAgent() && launchctl("kickstart", "\(domain)/\(agentLabel)") {
        // Leave only once the agent's copy is really up; if it isn't, stay and run here.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .contains { $0.processIdentifier != me }
            if running { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        diag("agent didn't start, running without it")
    }
    // No agent (turned off, or failing): run here, as the only copy.
    return others.isEmpty
}

/// Write the agent file if it's missing or out of date, and make sure launchd has it.
@discardableResult
func installAgent() -> Bool {
    let plist: [String: Any] = [
        "Label": agentLabel,
        "Program": "\(installedApp)/Contents/MacOS/Peek",
        "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? "dev.nihal.peek"],
        "RunAtLoad": true,
        "KeepAlive": ["SuccessfulExit": false],    // restart after anything but Quit
        "ThrottleInterval": 3,
        "ProcessType": "Interactive",
        "LimitLoadToSessionType": "Aqua",
    ]
    do {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        if (try? Data(contentsOf: agentPlist)) != data {
            try FileManager.default.createDirectory(at: agentPlist.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: agentPlist, options: .atomic)
            _ = launchctl("bootout", "\(domain)/\(agentLabel)")   // reload a changed file
        }
    } catch {
        NSLog("Peek: couldn't write agent: \(error)")
        return false
    }
    if launchctl("print", "\(domain)/\(agentLabel)") { return true }
    return launchctl("bootstrap", domain, agentPlist.path)
}

/// Stop opening at login. The agent stays loaded for this session (so Peek keeps
/// running, and is still restarted if it dies) and isn't loaded at the next login.
func removeAgent() {
    try? FileManager.default.removeItem(at: agentPlist)
}

var agentInstalled: Bool { FileManager.default.fileExists(atPath: agentPlist.path) }

/// Earlier versions opened at login through ServiceManagement; that's the agent's job now.
private func cleanUpOldLoginItems() {
    if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
    let old = SMAppService.agent(plistName: "dev.nihal.peek.agent.plist")
    if old.status != .notRegistered { try? old.unregister() }
}

@discardableResult
func launchctl(_ args: String...) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run(); p.waitUntilExit() } catch { return false }
    return p.terminationStatus == 0
}

/// Exit so launchd starts a fresh copy. Only when launchd will (otherwise nothing would
/// bring Peek back), and at most once a minute so a lasting problem can't loop.
func restartFresh(_ why: String) {
    diag("restart: \(why)")
    guard launchedByLaunchd else { return }
    let d = UserDefaults.standard
    let now = Date().timeIntervalSince1970
    guard now - d.double(forKey: "lastSelfRestart") > 60 else { return }
    d.set(now, forKey: "lastSelfRestart")
    d.synchronize()
    exit(1)
}

/// A hung main thread can't fix itself. A background thread checks it answers; if it
/// doesn't for 8 s (sleep doesn't count: this clock stops while asleep), exit and let
/// launchd start Peek again.
func startHangWatch() {
    guard launchedByLaunchd else { return }
    let lock = NSLock()
    var pong = CACurrentMediaTime()
    let q = DispatchQueue(label: "peek.hangwatch", qos: .utility)
    let timer = DispatchSource.makeTimerSource(queue: q)
    timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(500))
    timer.setEventHandler {
        lock.lock(); let last = pong; lock.unlock()
        if CACurrentMediaTime() - last > 8 {
            diag(String(format: "main thread hung for %.0f s, exiting for a restart", CACurrentMediaTime() - last))
            Thread.sleep(forTimeInterval: 0.2)   // let the line reach the log
            exit(2)
        }
        DispatchQueue.main.async { lock.lock(); pong = CACurrentMediaTime(); lock.unlock() }
    }
    timer.resume()
    hangTimer = timer
}
private var hangTimer: DispatchSourceTimer?
