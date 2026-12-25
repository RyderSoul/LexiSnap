import AppKit
import CryptoKit
import Foundation

public struct GitHubReleaseInfo: Equatable, Sendable {
    public let version: String
    public let tagName: String
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let downloadURL: URL?
    public let sha256URL: URL?
    public let publishedAt: String
}

public enum UpdateCheckState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case updateAvailable(GitHubReleaseInfo)
    case downloading(progress: String)
    case readyToRelaunch(String)
    case failed(String)
}

@MainActor
public final class UpdateService: ObservableObject {
    public static let repoOwner = "RyderSoul"
    public static let repoName = "LexiSnap"

    @Published public private(set) var state: UpdateCheckState = .idle

    public var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.2.0"
    }

    public var currentBuild: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "2"
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .downloading, .readyToRelaunch:
            return true
        default:
            return false
        }
    }

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func checkForUpdates() async {
        // Prevent re-entrancy while checking, downloading, or relaunching
        guard !isBusy else { return }

        state = .checking
        let apiURL = URL(string: "https://api.github.com/repos/\(Self.repoOwner)/\(Self.repoName)/releases/latest")!
        var request = URLRequest(url: apiURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LexiSnap/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                state = .failed("无效的网络响应")
                return
            }
            if http.statusCode == 404 {
                state = .failed("未找到可访问的 GitHub 发布版本（HTTP 404）")
                return
            }
            guard (200...299).contains(http.statusCode) else {
                state = .failed("GitHub API 返回 HTTP \(http.statusCode)")
                return
            }

            let decoded = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
            let remoteVersion = Self.stripLeadingV(decoded.tagName)
            let localVersion = Self.stripLeadingV(currentVersion)

            if Self.compareVersions(remoteVersion, localVersion) > 0 {
                let macZip = Self.selectCompatibleMacAsset(from: decoded.assets)
                let shaAsset = macZip.flatMap { zip in
                    decoded.assets.first(where: {
                        $0.name.caseInsensitiveCompare("\(zip.name).sha256") == .orderedSame
                    })
                }

                let rawHTML = URL(string: decoded.htmlURL)
                let htmlURL = (rawHTML.flatMap { Self.isAllowedGitHubURL($0) ? $0 : nil })
                    ?? URL(string: "https://github.com/\(Self.repoOwner)/\(Self.repoName)/releases")!

                let downloadURL = macZip
                    .flatMap { URL(string: $0.browserDownloadURL) }
                    .flatMap { Self.isAllowedGitHubURL($0) ? $0 : nil }
                let sha256URL = shaAsset
                    .flatMap { URL(string: $0.browserDownloadURL) }
                    .flatMap { Self.isAllowedGitHubURL($0) ? $0 : nil }

                let info = GitHubReleaseInfo(
                    version: remoteVersion,
                    tagName: decoded.tagName,
                    title: decoded.name.isEmpty ? decoded.tagName : decoded.name,
                    notes: decoded.body,
                    htmlURL: htmlURL,
                    downloadURL: downloadURL,
                    sha256URL: sha256URL,
                    publishedAt: decoded.publishedAt ?? ""
                )
                state = .updateAvailable(info)
            } else {
                state = .upToDate(currentVersion: currentVersion)
            }
        } catch {
            state = .failed("检查更新失败：\(error.localizedDescription)")
        }
    }

    /// Downloads the verified GitHub Release zip, enforces fail-closed SHA-256 verification,
    /// checks archive symlinks / bundle identity / architecture / codesign integrity,
    /// atomically replaces the current `.app` bundle on the same volume, and relaunches cleanly.
    public func downloadAndInstall(_ release: GitHubReleaseInfo) async {
        guard !isBusy else { return }

        guard let zipURL = release.downloadURL, Self.isAllowedGitHubURL(zipURL) else {
            NSWorkspace.shared.open(release.htmlURL)
            state = .failed("未找到匹配当前芯片架构（\(Self.currentArchToken())）的 macOS 安装包，已打开 Release 页面。")
            return
        }

        // Fail-closed: require a companion .sha256 checksum asset over HTTPS GitHub host
        guard let shaURL = release.sha256URL, Self.isAllowedGitHubURL(shaURL) else {
            state = .failed("该 Release 缺少合法的 .sha256 校验文件，为保障安全已中止自动更新。")
            return
        }

        let currentAppURL = Bundle.main.bundleURL
        let isRunningAppBundle = currentAppURL.pathExtension == "app"
        let parentDir = currentAppURL.deletingLastPathComponent()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lexisnap_update_\(UUID().uuidString)", isDirectory: true)
        var shouldCleanupTempDir = true
        var stagingDirToCleanup: URL?

        defer {
            if shouldCleanupTempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
            if let staging = stagingDirToCleanup {
                try? FileManager.default.removeItem(at: staging)
            }
        }

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

            state = .downloading(progress: "正在下载 LexiSnap \(release.tagName)...")
            let (downloadedTempFile, resp) = try await session.download(from: zipURL)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                state = .failed("下载安装包失败")
                return
            }

            let localZip = tempDir.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: downloadedTempFile, to: localZip)

            // Mandatory fail-closed SHA-256 verification
            state = .downloading(progress: "正在校验 SHA-256 完整性...")
            let (shaData, shaResp) = try await session.data(from: shaURL)
            guard let shaHTTP = shaResp as? HTTPURLResponse,
                  (200...299).contains(shaHTTP.statusCode),
                  let expectedText = String(data: shaData, encoding: .utf8) else {
                state = .failed("下载或解析 SHA-256 校验文件失败，已中止更新。")
                return
            }

            let expectedHash = expectedText
                .split(whereSeparator: { $0.isWhitespace })
                .first
                .map { String($0).lowercased() } ?? ""
            guard expectedHash.count == 64,
                  expectedHash.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                state = .failed("SHA-256 校验文件格式非法，已中止更新。")
                return
            }

            let actualHash = try Self.sha256Hex(of: localZip)
            guard actualHash == expectedHash else {
                state = .failed("SHA-256 校验不匹配，已中止更新以防文件损坏或篡改。")
                return
            }

            state = .downloading(progress: "正在解压并校验安装包结构...")
            let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let unzipOK = try await Self.runTool("/usr/bin/ditto", args: ["-x", "-k", localZip.path, extractDir.path])
            guard unzipOK else {
                state = .failed("解压安装包失败")
                return
            }

            // Prevent Zip-Slip / symlink escapes anywhere inside extracted tree
            guard Self.validateNoEscapingSymlinks(in: extractDir) else {
                state = .failed("检测到非法符号链接路径逃逸，已中止更新。")
                return
            }

            let extractedApp = extractDir.appendingPathComponent("LexiSnap.app")
            guard Self.isRegularDirectory(extractedApp) else {
                state = .failed("安装包内未找到合法的 LexiSnap.app 目录")
                return
            }

            // Validate bundle identifier & Mach-O architecture compatibility
            guard let newBundle = Bundle(url: extractedApp),
                  let newBundleID = newBundle.bundleIdentifier,
                  let currentBundleID = Bundle.main.bundleIdentifier,
                  newBundleID == currentBundleID else {
                state = .failed("新版本 Bundle Identifier 与当前应用不一致，已中止更新。")
                return
            }

            guard let newExecURL = newBundle.executableURL,
                  FileManager.default.fileExists(atPath: newExecURL.path),
                  await Self.executableSupportsCurrentArch(newExecURL) else {
                state = .failed("新版本可执行文件与当前芯片架构不兼容，已中止更新。")
                return
            }

            // Verify code signature integrity before stripping quarantine or replacing
            let codesignOK = try await Self.runTool(
                "/usr/bin/codesign",
                args: ["--verify", "--deep", "--strict", extractedApp.path]
            )
            guard codesignOK else {
                state = .failed("新版本代码签名完整性校验失败，已中止更新。")
                return
            }

            guard isRunningAppBundle, FileManager.default.isWritableFile(atPath: parentDir.path) else {
                shouldCleanupTempDir = false
                NSWorkspace.shared.activateFileViewerSelecting([extractedApp])
                state = .failed("当前应用目录不可直接写入，已为你打开已校验的新版本，请手动拖入 /Applications。")
                return
            }

            let isAdHocNew = await Self.isAdHocSigned(extractedApp)

            // Stage on the SAME volume as currentAppURL for atomic replacement
            state = .downloading(progress: "正在原地原子替换并准备重启...")
            let sameVolumeStaging = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: currentAppURL,
                create: true
            )
            stagingDirToCleanup = sameVolumeStaging

            let stagedApp = sameVolumeStaging.appendingPathComponent("LexiSnap.app")
            try FileManager.default.copyItem(at: extractedApp, to: stagedApp)

            // Strip quarantine ONLY after SHA-256, symlink, bundle ID, arch, and codesign checks passed
            _ = try? await Self.runTool("/usr/bin/xattr", args: ["-cr", stagedApp.path])

            // Keep an explicit backup on the same volume until relaunch is confirmed
            let backupName = "LexiSnap.backup-\(UUID().uuidString.prefix(8)).app"
            let backupURL = sameVolumeStaging.appendingPathComponent(backupName)
            try FileManager.default.copyItem(at: currentAppURL, to: backupURL)

            _ = try FileManager.default.replaceItemAt(
                currentAppURL,
                withItemAt: stagedApp,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )

            let tccHint = isAdHocNew
                ? "（临时签名版如遇划词/OCR 失效，请在系统隐私中移除重加后重启）"
                : ""
            state = .readyToRelaunch("已更新到 v\(release.version)，正在重启 LexiSnap...\(tccHint)")

            // Confirm the new app launches before terminating the current instance
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            let launched = await Self.openApplicationAsync(at: currentAppURL, configuration: config)
            if launched {
                NSApplication.shared.terminate(nil)
            } else {
                // Attempt rollback from same-volume backup; keep backup on disk if rollback fails
                do {
                    _ = try FileManager.default.replaceItemAt(currentAppURL, withItemAt: backupURL)
                    state = .failed("新版本启动失败，已自动回滚到原版本。")
                } catch {
                    stagingDirToCleanup = nil
                    state = .failed("新版本启动失败且自动回滚异常，原版本备份保留在：\(backupURL.path)")
                }
            }
        } catch {
            state = .failed("更新失败：\(error.localizedDescription)")
        }
    }

    public static func stripLeadingV(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    public static func normalizeVersion(_ raw: String) -> String {
        let noV = stripLeadingV(raw)
        if let dash = noV.firstIndex(of: "-") {
            return String(noV[..<dash])
        }
        return noV
    }

    /// SemVer comparison aligned with Windows client:
    /// compares numeric major.minor.patch first; a stable release ranks higher than a pre-release
    /// with the same core version (e.g., `0.2.0 > 0.2.0-beta.1`).
    public static func compareVersions(_ a: String, _ b: String) -> Int {
        let aFull = stripLeadingV(a)
        let bFull = stripLeadingV(b)
        let aCore = normalizeVersion(aFull)
        let bCore = normalizeVersion(bFull)

        let pa = aCore.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let pb = bCore.split(separator: ".").map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va < vb ? -1 : 1 }
        }

        let aHasPre = aFull.contains("-")
        let bHasPre = bFull.contains("-")
        if aHasPre != bHasPre {
            return aHasPre ? -1 : 1
        }
        return 0
    }

    private static func selectCompatibleMacAsset(from assets: [GitHubAssetDTO]) -> GitHubAssetDTO? {
        let arch = currentArchToken()
        let oppositeTokens: [String] = arch == "arm64"
            ? ["x86_64", "amd64", "intel"]
            : ["arm64", "aarch64"]

        // 1. Exact architecture match
        if let exact = assets.first(where: {
            let lower = $0.name.lowercased()
            return lower.contains("macos") && lower.contains(arch) && lower.hasSuffix(".zip")
        }) {
            return exact
        }

        // 2. Universal macOS package only (explicitly exclude opposite-architecture zips)
        return assets.first(where: {
            let lower = $0.name.lowercased()
            let isMacZip = lower.contains("macos") && lower.hasSuffix(".zip")
            let isUniversal = lower.contains("universal")
            let isOpposite = oppositeTokens.contains(where: { lower.contains($0) })
            return isMacZip && isUniversal && !isOpposite
        })
    }

    private static func isAllowedGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "github.com"
            || host == "api.github.com"
            || host == "objects.githubusercontent.com"
            || host.hasSuffix(".githubusercontent.com")
    }

    private static func isRegularDirectory(_ url: URL) -> Bool {
        guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return vals.isDirectory == true && vals.isSymbolicLink != true
    }

    private static func validateNoEscapingSymlinks(in rootDir: URL) -> Bool {
        let canonicalRoot = rootDir.resolvingSymlinksInPath().path
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: rootDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: []
        ) else {
            return false
        }
        for case let itemURL as URL in enumerator {
            let resolved = itemURL.resolvingSymlinksInPath().path
            if resolved != canonicalRoot && !resolved.hasPrefix(rootPrefix) {
                return false
            }
        }
        return true
    }

    private static func executableSupportsCurrentArch(_ execURL: URL) async -> Bool {
        let arch = currentArchToken()
        guard let output = await runToolOutput("/usr/bin/lipo", args: ["-archs", execURL.path]) else {
            return false
        }
        let archs = output.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return archs.contains(arch)
    }

    private static func isAdHocSigned(_ appURL: URL) async -> Bool {
        guard let output = await runToolOutput("/usr/bin/codesign", args: ["-dv", appURL.path]) else {
            return true
        }
        return output.contains("Signature=adhoc")
    }

    private static func openApplicationAsync(at url: URL, configuration: NSWorkspace.OpenConfiguration) async -> Bool {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, err in
                continuation.resume(returning: err == nil && app != nil)
            }
        }
    }

    private static func currentArchToken() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 64 * 1024)
            guard !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func runTool(_ executable: String, args: [String]) async throws -> Bool {
        try await withCheckedThrowingContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = args
            proc.terminationHandler = { p in
                continuation.resume(returning: p.terminationStatus == 0)
            }
            do {
                try proc.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private static func runToolOutput(_ executable: String, args: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = args
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            proc.terminationHandler = { p in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                if p.terminationStatus == 0 {
                    continuation.resume(returning: String(data: data, encoding: .utf8))
                } else {
                    continuation.resume(returning: nil)
                }
            }
            do {
                try proc.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }
}

private struct GitHubReleaseDTO: Decodable {
    let tagName: String
    let name: String
    let body: String
    let htmlURL: String
    let publishedAt: String?
    let assets: [GitHubAssetDTO]

    enum CodingKeys: String, CodingKey {
        case name, body, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case publishedAt = "published_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagName = try c.decodeIfPresent(String.self, forKey: .tagName) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        htmlURL = try c.decodeIfPresent(String.self, forKey: .htmlURL) ?? ""
        publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
        assets = try c.decodeIfPresent([GitHubAssetDTO].self, forKey: .assets) ?? []
    }
}

private struct GitHubAssetDTO: Decodable {
    let name: String
    let browserDownloadURL: String

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }
}
