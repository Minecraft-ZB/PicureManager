import Foundation
import PictureManagerCore
import UIKit

#if PM_APP_STORE
/// App Store distribution build stub: external package update checking is disabled (Apple Guideline 2.5.2).
public actor AppUpdateChecker {
    public static let defaultLatestReleaseURLString = ""

    public init(
        session: URLSession = URLSessionFactory.shared.standardSession,
        releaseAPIURLString: String = AppUpdateChecker.defaultLatestReleaseURLString,
        currentVersion: String = AppGroupConstants.marketingVersion,
        currentBuild: Int = AppGroupConstants.buildNumber
    ) {
        _ = (session, releaseAPIURLString, currentVersion, currentBuild)
    }

    public func checkLatestRelease() async throws -> AppUpdateInfo {
        .none
    }

    @MainActor
    public static func openDownloadInSafari(info: AppUpdateInfo) {
        _ = info
    }

    public static func isRemoteVersionNewer(
        remoteTag: String,
        remoteName: String = "",
        currentVersion: String = AppGroupConstants.marketingVersion,
        currentBuild: Int = AppGroupConstants.buildNumber
    ) -> Bool {
        _ = (remoteTag, remoteName, currentVersion, currentBuild)
        return false
    }
}
#else
/// GitHub Releases iOS `.ipa` update checker (Decision D5-A).
///
/// Strictly queries `https://api.github.com/repos/Minecraft-ZB/PicureManager/releases/latest`
/// and NEVER calls the backend Android APK endpoints (`/api/app/latest` or `/api/app/download.apk`).
public actor AppUpdateChecker {
    public static let defaultLatestReleaseURLString =
        "https://api.github.com/repos/Minecraft-ZB/PicureManager/releases/latest"

    private struct GitHubReleaseAsset: Decodable {
        let name: String
        let browserDownloadUrl: String
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadUrl = "browser_download_url"
            case size
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            browserDownloadUrl = try c.decodeIfPresent(String.self, forKey: .browserDownloadUrl) ?? ""
            size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
        }
    }

    private struct GitHubReleaseResponse: Decodable {
        let tagName: String
        let name: String
        let body: String
        let htmlUrl: String
        let publishedAt: String
        let assets: [GitHubReleaseAsset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case body
            case htmlUrl = "html_url"
            case publishedAt = "published_at"
            case assets
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tagName = try c.decodeIfPresent(String.self, forKey: .tagName) ?? ""
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
            htmlUrl = try c.decodeIfPresent(String.self, forKey: .htmlUrl) ?? ""
            publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt) ?? ""
            assets = try c.decodeIfPresent([GitHubReleaseAsset].self, forKey: .assets) ?? []
        }
    }

    private let session: URLSession
    private let releaseAPIURL: URL
    private let currentVersion: String
    private let currentBuild: Int

    public init(
        session: URLSession = URLSessionFactory.shared.standardSession,
        releaseAPIURLString: String = AppUpdateChecker.defaultLatestReleaseURLString,
        currentVersion: String = AppUpdateChecker.resolveCurrentVersion(),
        currentBuild: Int = AppUpdateChecker.resolveCurrentBuild()
    ) {
        self.session = session
        self.releaseAPIURL = URL(string: releaseAPIURLString)
            ?? URL(string: Self.defaultLatestReleaseURLString)
            ?? URL(fileURLWithPath: "/")
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
    }

    /// Reads the live marketing version from `Bundle.main.infoDictionary` (`CFBundleShortVersionString`),
    /// falling back to `AppGroupConstants.marketingVersion`.
    public static func resolveCurrentVersion(bundle: Bundle = .main) -> String {
        if let raw = bundle.infoDictionary?["CFBundleShortVersionString"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return AppGroupConstants.marketingVersion
    }

    /// Reads the live build number from `Bundle.main.infoDictionary` (`CFBundleVersion`),
    /// falling back to `AppGroupConstants.buildNumber`.
    public static func resolveCurrentBuild(bundle: Bundle = .main) -> Int {
        if let raw = bundle.infoDictionary?["CFBundleVersion"] as? String,
           let parsed = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed > 0 {
            return parsed
        }
        if let num = bundle.infoDictionary?["CFBundleVersion"] as? NSNumber,
           num.intValue > 0 {
            return num.intValue
        }
        return AppGroupConstants.buildNumber
    }

    /// Queries GitHub Releases API for the latest iOS `.ipa` release and compares semantic version / build.
    public func checkLatestRelease() async throws -> AppUpdateInfo {
        guard releaseAPIURL.scheme == "https" || releaseAPIURL.scheme == "http" else {
            throw APIError.invalidURL(releaseAPIURL.absoluteString)
        }

        var request = URLRequest(url: releaseAPIURL)
        request.httpMethod = "GET"
        request.timeoutInterval = URLSessionFactory.ordinaryGETTimeout
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("QuBaoBao-iOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw APIError.networkError("无法获取更新信息")
        }
        guard (200 ... 299).contains(http.statusCode) else {
            if http.statusCode == 404 {
                return .none
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining")?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let bodyLower = (String(data: data, encoding: .utf8) ?? "").lowercased()
                if http.statusCode == 429 || remaining == "0" || bodyLower.contains("rate limit") {
                    throw APIError.fromHTTP(
                        statusCode: http.statusCode,
                        message: "GitHub 接口访问频次受限，请稍后再试或前往 GitHub Releases 页面手动检查更新"
                    )
                }
                throw APIError.fromHTTP(
                    statusCode: 403,
                    message: "GitHub 接口访问受限（HTTP 403），可能触发频次限制，请稍后再试"
                )
            }
            throw APIError.fromHTTP(statusCode: http.statusCode, message: "检查更新失败（HTTP \(http.statusCode)）")
        }

        let release: GitHubReleaseResponse
        do {
            release = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }

        let tag = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else {
            return .none
        }

        // Ignore releases that do not publish an iOS .ipa asset (e.g. Android-only releases).
        guard let ipaAsset = Self.selectBestIPAAsset(from: release.assets) else {
            return .none
        }

        let isNewer = Self.isRemoteVersionNewer(
            remoteTag: tag,
            remoteName: release.name,
            currentVersion: currentVersion,
            currentBuild: currentBuild
        )

        let cleanDisplayVersion = Self.normalizedDisplayVersion(from: tag)
        let downloadURL = ipaAsset.browserDownloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let releasePageURL = release.htmlUrl.trimmingCharacters(in: .whitespacesAndNewlines)

        return AppUpdateInfo(
            available: isNewer,
            latestVersion: cleanDisplayVersion,
            tagName: tag,
            releaseNotes: release.body.trimmingCharacters(in: .whitespacesAndNewlines),
            downloadUrl: downloadURL.isEmpty ? releasePageURL : downloadURL,
            releasePageUrl: releasePageURL,
            assetName: ipaAsset.name,
            assetSizeBytes: ipaAsset.size,
            publishedAt: release.publishedAt
        )
    }

    /// Opens the `.ipa` download URL (or GitHub Release page fallback) in Safari for TrollStore / AltStore / Sideloadly upgrade.
    @MainActor
    public static func openDownloadInSafari(info: AppUpdateInfo) {
        let candidate = info.downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? info.releasePageUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            : info.downloadUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: candidate),
              url.scheme == "https" || url.scheme == "http" else {
            return
        }
        UIApplication.shared.open(url)
    }

    // MARK: - Semantic Version Comparison

    public static func isRemoteVersionNewer(
        remoteTag: String,
        remoteName: String = "",
        currentVersion: String = AppUpdateChecker.resolveCurrentVersion(),
        currentBuild: Int = AppUpdateChecker.resolveCurrentBuild()
    ) -> Bool {
        let remoteSemver = parseSemverTuple(remoteTag)
        let localSemver = parseSemverTuple(currentVersion)

        if remoteSemver.major != localSemver.major {
            return remoteSemver.major > localSemver.major
        }
        if remoteSemver.minor != localSemver.minor {
            return remoteSemver.minor > localSemver.minor
        }
        if remoteSemver.patch != localSemver.patch {
            return remoteSemver.patch > localSemver.patch
        }

        if let remoteBuild = extractBuildNumber(from: remoteTag) ?? extractBuildNumber(from: remoteName) {
            return remoteBuild > currentBuild
        }
        return false
    }

    private static func selectBestIPAAsset(from assets: [GitHubReleaseAsset]) -> GitHubReleaseAsset? {
        let ipaAssets = assets.filter { asset in
            asset.name.lowercased().hasSuffix(".ipa")
                && !asset.browserDownloadUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !ipaAssets.isEmpty else { return nil }
        if let unsignedMatch = ipaAssets.first(where: { $0.name.lowercased().contains("unsigned") }) {
            return unsignedMatch
        }
        return ipaAssets.first
    }

    private static func normalizedDisplayVersion(from rawTag: String) -> String {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return trimmed
        }
        return "v\(trimmed)"
    }

    private static func parseSemverTuple(_ raw: String) -> (major: Int, minor: Int, patch: Int) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Strip prerelease or build suffix (`-multihost`, `+44`, etc.)
        if let cutIdx = cleaned.firstIndex(where: { $0 == "-" || $0 == "+" || $0 == " " }) {
            cleaned = String(cleaned[..<cutIdx])
        }
        let components = cleaned.split(separator: ".").map { part -> Int in
            let digits = part.prefix(while: \.isNumber)
            return Int(digits) ?? 0
        }
        let major = components.indices.contains(0) ? components[0] : 0
        let minor = components.indices.contains(1) ? components[1] : 0
        let patch = components.indices.contains(2) ? components[2] : 0
        return (major, minor, patch)
    }

    private static func extractBuildNumber(from raw: String) -> Int? {
        let patterns = [
            #"\+(\d+)"#,
            #"\(build\s*(\d+)\)"#,
            #"build[\s._-]*(\d+)"#,
            #"\((\d+)\)"#,
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: raw),
               let number = Int(raw[range]) {
                return number
            }
        }
        return nil
    }
}
#endif
