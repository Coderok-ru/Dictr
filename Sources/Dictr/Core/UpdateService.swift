import AppKit
import Foundation
import os

private let updateLog = Logger(subsystem: "app.dictr", category: "update")

struct AppUpdateInfo: Equatable, Sendable {
    var version: String
    var build: Int
    var url: URL
    var notes: String
}

enum UpdateStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(AppUpdateInfo)
    case downloading(Double)
    case installing
    case failed(String)
}

/// Проверка обновлений по `latest.json` (GitHub Pages) и fallback на GitHub Releases API.
@MainActor
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    /// Публичный канал версий (GitHub Pages).
    static let feedURL = URL(string: "https://coderok-ru.github.io/Dictr/latest.json")!
    static let releasesAPI = URL(string: "https://api.github.com/repos/Coderok-ru/Dictr/releases/latest")!

    @Published private(set) var status: UpdateStatus = .idle

    private var task: Task<Void, Never>?
    private var started = false

    private init() {}

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        guard SettingsStore.shared.autoUpdateEnabled else { return }
        // Небольшая пауза после старта, чтобы не мешать прогреву ASR.
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await check(interactive: false)
        }
    }

    func check(interactive: Bool) async {
        task?.cancel()
        status = .checking
        do {
            let info = try await fetchLatest()
            if isNewer(info) {
                // Только уведомление: тихая автоустановка убивала процесс и сбрасывала
                // ощущение «всё сломалось / снова разрешения». Ставит пользователь кнопкой.
                status = .available(info)
                updateLog.notice("update available: \(info.version, privacy: .public) (\(info.build))")
            } else {
                status = .upToDate
            }
        } catch {
            if Task.isCancelled { return }
            status = .failed(error.localizedDescription)
            updateLog.error("update check failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func installAvailable() async {
        guard case .available(let info) = status else { return }
        await downloadAndInstall(info)
    }

    private func downloadAndInstall(_ info: AppUpdateInfo) async {
        status = .downloading(0)
        do {
            let local = try await download(info.url) { [weak self] progress in
                Task { @MainActor in
                    self?.status = .downloading(progress)
                }
            }
            status = .installing
            try install(from: local)
        } catch {
            status = .failed(error.localizedDescription)
            updateLog.error("update install failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func fetchLatest() async throws -> AppUpdateInfo {
        if let info = try? await fetchFeed(Self.feedURL) {
            return info
        }
        return try await fetchGitHubRelease()
    }

    private func fetchFeed(_ url: URL) async throws -> AppUpdateInfo {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Dictr/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw URLError(.badServerResponse)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? String,
              let urlString = json["url"] as? String,
              let download = URL(string: urlString)
        else {
            throw URLError(.cannotParseResponse)
        }
        let build = (json["build"] as? Int) ?? Int("\(json["build"] ?? 0)") ?? 0
        let notes = (json["notes"] as? String) ?? ""
        return AppUpdateInfo(version: version, build: build, url: download, notes: notes)
    }

    private func fetchGitHubRelease() async throws -> AppUpdateInfo {
        var request = URLRequest(url: Self.releasesAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Dictr/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw URLError(.badServerResponse)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let tag = (json["tag_name"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "v")) ?? ""
        let notes = (json["body"] as? String) ?? ""
        let assets = json["assets"] as? [[String: Any]] ?? []
        let asset = assets.first { (($0["name"] as? String) ?? "").hasSuffix(".dmg") }
            ?? assets.first { (($0["name"] as? String) ?? "").hasSuffix(".zip") }
        guard let asset,
              let urlString = asset["browser_download_url"] as? String,
              let url = URL(string: urlString)
        else {
            throw URLError(.fileDoesNotExist)
        }
        let parts = tag.split(separator: ".")
        let version = parts.prefix(3).joined(separator: ".")
        let build = parts.count > 3 ? Int(parts[3]) ?? 0 : 0
        return AppUpdateInfo(version: version.isEmpty ? tag : version, build: build, url: url, notes: notes)
    }

    private func isNewer(_ info: AppUpdateInfo) -> Bool {
        let cmp = compareVersion(info.version, currentVersion)
        if cmp != 0 { return cmp > 0 }
        return info.build > currentBuild
    }

    private func compareVersion(_ a: String, _ b: String) -> Int {
        let lhs = a.split(separator: ".").compactMap { Int($0) }
        let rhs = b.split(separator: ".").compactMap { Int($0) }
        let n = max(lhs.count, rhs.count)
        for i in 0..<n {
            let x = i < lhs.count ? lhs[i] : 0
            let y = i < rhs.count ? rhs[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    private func download(_ url: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        progress(0.05)
        let (temp, response) = try await URLSession.shared.download(from: url)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw URLError(.badServerResponse) }
        let ext = url.pathExtension.isEmpty ? "dmg" : url.pathExtension
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("Dictr-update-\(UUID().uuidString).\(ext)")
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        progress(1)
        return dest
    }

    private func install(from archive: URL) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("Dictr-update-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        let appURL: URL
        if archive.pathExtension.lowercased() == "dmg" {
            appURL = try extractApp(fromDMG: archive, into: staging)
        } else {
            appURL = try extractApp(fromZip: archive, into: staging)
        }

        // Всегда ставим только в /Applications — иначе build/ и staging
        // регистрируются как отдельные копии Dictr.
        let target = URL(fileURLWithPath: "/Applications/Dictr.app")
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        let script = staging.appendingPathComponent("install.sh")
        let scriptBody = """
        #!/bin/bash
        set -euo pipefail
        sleep 1
        rm -rf "\(target.path)"
        ditto "\(appURL.path)" "\(target.path)"
        xattr -cr "\(target.path)" >/dev/null 2>&1 || true
        "\(lsregister)" -u "\(appURL.path)" >/dev/null 2>&1 || true
        "\(lsregister)" -f "\(target.path)" >/dev/null 2>&1 || true
        rm -rf "\(staging.path)"
        rm -f "\(archive.path)"
        open "\(target.path)"
        """
        try scriptBody.write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        try process.run()
        NSApp.terminate(nil)
    }

    private func extractApp(fromDMG dmg: URL, into staging: URL) throws -> URL {
        let mount = staging.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let attach = Process()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", dmg.path, "-mountpoint", mount.path, "-nobrowse", "-quiet"]
        try attach.run()
        attach.waitUntilExit()
        guard attach.terminationStatus == 0 else {
            throw NSError(domain: "Dictr.Update", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось смонтировать DMG"])
        }
        defer {
            let detach = Process()
            detach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            detach.arguments = ["detach", mount.path, "-quiet"]
            try? detach.run()
            detach.waitUntilExit()
        }
        guard let app = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" })
        else {
            throw NSError(domain: "Dictr.Update", code: 2, userInfo: [NSLocalizedDescriptionKey: "В DMG нет Dictr.app"])
        }
        let dest = staging.appendingPathComponent("Dictr.app")
        try FileManager.default.copyItem(at: app, to: dest)
        return dest
    }

    private func extractApp(fromZip zip: URL, into staging: URL) throws -> URL {
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-q", zip.path, "-d", staging.path]
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else {
            throw NSError(domain: "Dictr.Update", code: 3, userInfo: [NSLocalizedDescriptionKey: "Не удалось распаковать архив"])
        }
        if let app = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" })
        {
            return app
        }
        throw NSError(domain: "Dictr.Update", code: 4, userInfo: [NSLocalizedDescriptionKey: "В архиве нет Dictr.app"])
    }
}
