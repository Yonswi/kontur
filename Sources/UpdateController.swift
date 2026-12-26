import AppKit
import SwiftUI

@MainActor
final class UpdateController: ObservableObject {
    static let automaticKey = "updates.automatic"
    static var savedNotesKey: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "updates.releaseNotes." + build
    }
    private static let attemptedBuildKey = "updates.lastAttemptedBuild"
    @Published private(set) var release: UpdateRelease?
    @Published private(set) var busy = false
    @Published private(set) var message: String?

    private var schedule: Task<Void, Never>?
    private let handoff: @MainActor (URL, Bool) async throws -> Void

    init(handoff: @escaping @MainActor (URL, Bool) async throws -> Void) {
        self.handoff = handoff
    }

    func startSchedule() {
        guard schedule == nil else { return }
        schedule = Task { [weak self] in
            while !Task.isCancelled && self != nil {
                if UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true {
                    await self?.check(installAutomatically: true)
                }
                try? await Task.sleep(for: .seconds(86_400), tolerance: .seconds(300))
            }
        }
    }

    func check(installAutomatically: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        release = nil
        do {
            guard let raw = Bundle.main.object(forInfoDictionaryKey: "KonturUpdatePublicKey") as? String,
                  let publicKey = Data(base64Encoded: raw), !publicKey.isEmpty else { throw UpdateError.unavailable }
            let build = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            release = try await UpdateRelease.latest(after: build, installedVersion: version, publicKey: publicKey)
            if let release {
                if installAutomatically, UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true,
                   NetworkAccess.isInstalled,
                   release.manifest.build > UserDefaults.standard.integer(forKey: Self.attemptedBuildKey) {
                    try await prepare(release, automatic: true)
                }
            } else {
                message = L10n.text("Kontur is up to date.", "У тебя последняя версия Kontur.")
            }
        } catch { message = error.localizedDescription }
    }

    func install() async {
        guard !busy, let release else { return }
        busy = true
        message = nil
        defer { busy = false }
        do { try await prepare(release) }
        catch { message = error.localizedDescription }
    }

    private func prepare(_ release: UpdateRelease, automatic: Bool = false) async throws {
        guard NetworkAccess.isInstalled else { throw UpdateError.installationRequired }
        let destination = NetworkAccess.installationURL
        let appsDir = destination.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: appsDir) else {
            throw AppInstallation.Failure(L10n.text(
                "No permission to update Applications. Ask an administrator or install Kontur from the DMG.",
                "Нет прав на запись в папку «Программы». Установи обновление с правами администратора из DMG."
            ))
        }
        let publicKey = Bundle.main.object(forInfoDictionaryKey: "KonturUpdatePublicKey") as? String
        let directory = try await Task.detached(priority: .userInitiated) {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kontur-update-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            do {
                let archive = directory.appendingPathComponent("download.zip")
                try await UpdateProcess.downloadArchive(from: release.archive, to: archive)
                try release.manifest.verifyArchive(archive)
                try UpdateProcess.run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])
                try FileManager.default.removeItem(at: archive)
                let source = directory.appendingPathComponent("Kontur.app")
                guard let bundle = Bundle(url: source),
                      bundle.object(forInfoDictionaryKey: "KonturUpdatePublicKey") as? String == publicKey,
                      bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == release.manifest.version,
                      bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == String(release.manifest.build) else {
                    throw UpdateError.invalidRelease
                }
                let plan = try AppInstallation.plan(source: source, destination: destination)
                guard plan.action == .replace else {
                    throw UpdateError.invalidRelease
                }
                let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/KonturUpdater")
                let stagedHelper = directory.appendingPathComponent("KonturUpdater")
                try FileManager.default.copyItem(at: helper, to: stagedHelper)
                AppInstallation.clearQuarantine(at: stagedHelper)
                try Data(plan.sourceCDHashHex.utf8).write(to: directory.appendingPathComponent("cdhash"), options: .atomic)
                try Data(release.notes.utf8).write(to: directory.appendingPathComponent("notes"), options: .atomic)
                return directory
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }.value
        let preferences = UserDefaults.standard
        if automatic, preferences.object(forKey: Self.automaticKey) as? Bool == false {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        // A rolled-back build must not retry itself on every automatic launch.
        let previousAttempt = preferences.integer(forKey: Self.attemptedBuildKey)
        preferences.set(max(release.manifest.build, previousAttempt), forKey: Self.attemptedBuildKey)
        do {
            try await handoff(directory, automatic)
        } catch {
            preferences.set(previousAttempt, forKey: Self.attemptedBuildKey)
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
