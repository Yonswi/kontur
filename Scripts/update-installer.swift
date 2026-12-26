import AppKit
import Darwin
import Foundation

@main
struct UpdateInstaller {
    @MainActor
    static func main() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.count >= 3, let parent = pid_t(arguments[1]), parent > 1 else { return }
        let directory = URL(fileURLWithPath: arguments[2], isDirectory: true)
        guard UpdateProcess.isStagingDirectory(directory) else { return }
        let resume = Array(arguments.dropFirst(3))
        let destination = URL(fileURLWithPath: "/Applications/Kontur.app")
        let marker = directory.appendingPathComponent("ready")
        let files = FileManager.default
        defer { try? files.removeItem(at: directory) }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(20)
        while kill(parent, 0) == 0 && clock.now < deadline { Thread.sleep(forTimeInterval: 0.1) }

        do {
            guard kill(parent, 0) != 0, errno == ESRCH else {
                throw UpdateError.installationFailed
            }
            let expectedCDHash = try String(contentsOf: directory.appendingPathComponent("cdhash"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard expectedCDHash.count == 40,
                  expectedCDHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
                throw UpdateError.invalidRelease
            }
            let source = directory.appendingPathComponent("Kontur.app")
            let plan = try AppInstallation.plan(source: source, destination: destination)
            guard plan.action == .replace,
                  plan.sourceCDHashHex == expectedCDHash,
                  let backup = try AppInstallation.install(source: source, destination: destination, plan: plan, keepBackup: true) else {
                throw UpdateError.installationFailed
            }
            do {
                let app = try launch(destination, arguments: resume + ["--finish-update", directory.path])
                let startupDeadline = clock.now + .seconds(30)
                while app.isRunning && !files.fileExists(atPath: marker.path) && clock.now < startupDeadline {
                    Thread.sleep(forTimeInterval: 0.1)
                }
                guard app.isRunning, files.fileExists(atPath: marker.path) else {
                    if app.isRunning {
                        app.terminate()
                        let stopDeadline = clock.now + .seconds(10)
                        while app.isRunning && clock.now < stopDeadline { Thread.sleep(forTimeInterval: 0.1) }
                        if app.isRunning {
                            kill(app.processIdentifier, SIGKILL)
                            app.waitUntilExit()
                        }
                    }
                    throw UpdateError.installationFailed
                }
            } catch {
                try AppInstallation.rollBack(destination: destination, backup: backup, plan: plan)
                try? files.removeItem(at: backup.deletingLastPathComponent())
                throw error
            }
            try? files.removeItem(at: backup.deletingLastPathComponent())
        } catch {
            if NSRunningApplication.runningApplications(withBundleIdentifier: "local.kontur.menubar")
                .allSatisfy({ $0.isTerminated || $0.bundleURL != destination }) {
                try? UpdateProcess.run("/usr/bin/open", ["-n", destination.path, "--args"] + resume)
            }
            let application = NSApplication.shared
            application.setActivationPolicy(.accessory)
            application.activate(ignoringOtherApps: true)
            NSAlert(error: error).runModal()
        }
    }

    private static func launch(_ bundle: URL, arguments: [String]) throws -> Process {
        let app = Process()
        app.executableURL = bundle.appendingPathComponent("Contents/MacOS/Kontur")
        app.arguments = arguments
        try app.run()
        return app
    }
}
