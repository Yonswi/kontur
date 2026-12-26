import Darwin
import Foundation

@main struct InstallationTests {
    static func main() throws {
        let files = FileManager.default
        let source = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let scratch = files.temporaryDirectory.appendingPathComponent("kontur-install-test-" + UUID().uuidString)
        try files.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: scratch) }

        let destination = scratch.appendingPathComponent("Kontur.app")
        let fresh = try AppInstallation.plan(source: source, destination: destination)
        precondition(fresh.action == .install)
        try AppInstallation.install(source: source, destination: destination, plan: fresh)
        let installed = try AppInstallation.plan(source: source, destination: destination)
        precondition(installed.action == .openInstalled)
        try AppInstallation.install(source: source, destination: destination, plan: installed)

        try signPreview(destination, build: "1")
        let update = try AppInstallation.plan(source: source, destination: destination)
        precondition(update.action == .replace)
        try signPreview(destination, build: "2")
        do {
            try AppInstallation.install(source: source, destination: destination, plan: update)
            preconditionFailure("Replaced a changed destination")
        } catch is AppInstallation.Failure {}
        let revised = try AppInstallation.plan(source: source, destination: destination)
        precondition(revised.action == .replace && revised != update)
        let backup = try AppInstallation.install(source: source, destination: destination, plan: revised, keepBackup: true)!
        try AppInstallation.rollBack(destination: destination, backup: backup, plan: revised)
        let rolledBack = try AppInstallation.plan(source: source, destination: destination)
        precondition(rolledBack == revised)
        try AppInstallation.install(source: source, destination: destination, plan: rolledBack)
        let updated = try AppInstallation.plan(source: source, destination: destination)
        precondition(updated.action == .openInstalled)

        try files.removeItem(at: destination)
        let quarantinedSource = scratch.appendingPathComponent("Quarantined.app")
        try files.copyItem(at: source, to: quarantinedSource)
        let qval = Array("0081;675c1234;Safari;12345678-1234-1234-1234-1234567890AB".utf8)
        precondition(setxattr(quarantinedSource.path, "com.apple.quarantine", qval, qval.count, 0, XATTR_NOFOLLOW) == 0)
        let qPlan = try AppInstallation.plan(source: quarantinedSource, destination: destination)
        try AppInstallation.install(source: quarantinedSource, destination: destination, plan: qPlan)
        precondition(getxattr(destination.path, "com.apple.quarantine", nil, 0, 0, XATTR_NOFOLLOW) < 0)

        try signPreview(destination, build: "1", publicKey: "DIFFERENT_KEY_VALUE")
        do {
            _ = try AppInstallation.plan(source: source, destination: destination)
            preconditionFailure("Accepted an ad-hoc build with a different update public key")
        } catch is AppInstallation.Failure {}

        try files.removeItem(at: destination)
        let editableSource = scratch.appendingPathComponent("Source.app")
        try files.copyItem(at: source, to: editableSource)
        let approved = try AppInstallation.plan(source: editableSource, destination: destination)
        try signPreview(editableSource, build: "321")
        do {
            try AppInstallation.install(source: editableSource, destination: destination, plan: approved)
            preconditionFailure("Installed a changed source")
        } catch is AppInstallation.Failure {}
        precondition(!files.fileExists(atPath: destination.path))

        try files.createSymbolicLink(at: destination, withDestinationURL: scratch.appendingPathComponent("missing"))
        do {
            _ = try AppInstallation.plan(source: source, destination: destination)
            preconditionFailure("Accepted a dangling symlink")
        } catch is AppInstallation.Failure {}
        try files.removeItem(at: destination)
        try Data("unrelated file".utf8).write(to: destination)
        do {
            try AppInstallation.install(source: source, destination: destination, plan: fresh)
            preconditionFailure("Replaced an unrelated file")
        } catch is AppInstallation.Failure {}
        precondition(try! String(contentsOf: destination, encoding: .utf8) == "unrelated file")
        print("App installation: signed copy, re-open, atomic update, source/destination drift and collision checks passed")
    }

    private static func signPreview(_ app: URL, build: String, publicKey: String? = nil) throws {
        let metadata = app.appendingPathComponent("Contents/Info.plist")
        let old = NSMutableDictionary(contentsOf: metadata)!
        old["CFBundleVersion"] = build
        if let publicKey { old["KonturUpdatePublicKey"] = publicKey }
        try old.write(to: metadata)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", app.path]
        try sign.run()
        sign.waitUntilExit()
        precondition(sign.terminationStatus == 0)
    }
}
