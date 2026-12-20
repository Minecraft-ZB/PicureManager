import PictureManagerCore
import SwiftUI
import UIKit

// MARK: - Shared Internal Sheet Chrome Helpers (Scoped to Settings Module)

struct SettingsSheetHeader: View {
    let title: String
    let subtitle: String?
    let onClose: () -> Void

    init(title: String, subtitle: String? = nil, onClose: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.onClose = onClose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(PMFont.modalTitleLarge)
                        .foregroundStyle(PMColor.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(PMFont.caption)
                            .foregroundStyle(PMColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button {
                    PMHaptics.light()
                    onClose()
                } label: {
                    Text("✕")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(PMColor.textSecondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(PMColor.bgElevated))
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.90))
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 12)

            PMGroupedDivider(insetLeading: 0)
        }
    }
}

struct SettingsFieldLabel: View {
    let title: String
    let trailingButtonTitle: String?
    let onTrailingTap: (() -> Void)?

    init(
        _ title: String,
        trailingButtonTitle: String? = nil,
        onTrailingTap: (() -> Void)? = nil
    ) {
        self.title = title
        self.trailingButtonTitle = trailingButtonTitle
        self.onTrailingTap = onTrailingTap
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(PMColor.textSecondary)
                .padding(.leading, 2)
            Spacer(minLength: 0)
            if let trailingButtonTitle, let onTrailingTap {
                Button {
                    PMHaptics.selection()
                    onTrailingTap()
                } label: {
                    Text(trailingButtonTitle)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(Color(hex: 0x93C5FD))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(hex: 0x172554))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color(hex: 0x3B82F6), lineWidth: 1)
                        )
                }
                .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
            }
        }
    }
}

struct SettingsInlineStatusBanner: View {
    enum Kind {
        case info
        case success
        case error

        var color: Color {
            switch self {
            case .info:
                return PMColor.accentTeal
            case .success:
                return PMColor.accentGreen
            case .error:
                return PMColor.accentRed
            }
        }
    }

    let message: String
    let kind: Kind

    var body: some View {
        Text(message)
            .font(PMFont.caption)
            .foregroundStyle(kind.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(kind.color.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(kind.color.opacity(0.38), lineWidth: 1)
            )
    }
}

private enum AuthValidationHelper {
    static func isValidHTTPURL(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    static func isLikelyEmail(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let atIdx = trimmed.firstIndex(of: "@"),
              atIdx != trimmed.startIndex else {
            return false
        }
        let domain = trimmed[trimmed.index(after: atIdx)...]
        return domain.contains(".") && domain.count >= 3
    }
}

// MARK: - 1. ServerConfigSheet (Strict Dual-Branch Save & Test — MainActivity.kt:551)

public struct ServerConfigSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var serverUrl: String = ""
    @State private var apiToken: String = ""
    @State private var showTokenPlain = true
    @State private var isTesting = false
    @State private var statusMessage: String = ""
    @State private var statusKind: SettingsInlineStatusBanner.Kind = .info
    @State private var didSeed = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "🔧 服务器与口令配置",
                subtitle: "仅填服务器地址将先探活 /health 并引导邮箱登录；填满 ≥8 位访问口令则直连验证身份。"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("服务器地址（支持 HTTP / HTTPS）")
                        PMDarkTextField(
                            "例如 https://img.example.com 或 http://IP:端口",
                            text: $serverUrl,
                            keyboardType: .URL,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("访问口令（可选，旧版口令或客服只读口令）", trailingButtonTitle: "📋 粘贴") {
                            let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            if clip.isEmpty {
                                toastCenter.showWarning("剪贴板为空")
                            } else {
                                apiToken = clip
                                toastCenter.showSuccess("已粘贴口令")
                            }
                        }

                        HStack(spacing: 8) {
                            PMDarkTextField(
                                "留空将自动引导邮箱登录；填 ≥8 位直连校验",
                                text: $apiToken,
                                isSecure: !showTokenPlain,
                                submitLabel: .done,
                                showsClearButton: true
                            ) {
                                Task { await saveAndTest() }
                            }

                            Button {
                                PMHaptics.light()
                                showTokenPlain.toggle()
                            } label: {
                                Image(systemName: showTokenPlain ? "eye.slash" : "eye")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PMColor.textSecondary)
                                    .frame(width: 40, height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                            .fill(PMColor.bgInput)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                            .strokeBorder(PMColor.border, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                        }
                    }

                    PMDarkCard(
                        horizontalPadding: 12,
                        verticalPadding: 10,
                        cornerRadius: 12,
                        fillColor: PMColor.surfaceInset
                    ) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("连接模式说明")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(PMColor.textSoftWhite)
                            Text("• 分支一（口令留空）：验证 /health 连通后保存地址，并自动打开「邮箱账号登录」。\n• 分支二（口令 ≥8 位）：直接校验 /api/auth/me 与 /api/stats，支持主管理员口令与客服只读口令。")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                                .lineSpacing(3)
                        }
                    }

                    if !statusMessage.isEmpty {
                        SettingsInlineStatusBanner(message: statusMessage, kind: statusKind)
                    }
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 10) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }
                .frame(maxWidth: 110)

                PMFilledButton(
                    "保存并连接测试",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isLoading: isTesting
                ) {
                    Task { await saveAndTest() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .onAppear {
            if !didSeed {
                didSeed = true
                serverUrl = appState.serverURL
                apiToken = appState.apiToken
            }
        }
    }

    private func saveAndTest() async {
        guard !isTesting else { return }
        appState.dismissKeyboard()

        let normalizedUrl = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let trimmedToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard AuthValidationHelper.isValidHTTPURL(normalizedUrl) else {
            PMHaptics.error()
            statusKind = .error
            statusMessage = "服务地址请以 http:// 或 https:// 开头且包含有效域名或 IP"
            return
        }

        if !trimmedToken.isEmpty && trimmedToken.count < 8 {
            PMHaptics.error()
            statusKind = .error
            statusMessage = "访问口令至少需要 8 位；如需邮箱登录请将口令留空"
            return
        }

        isTesting = true
        statusKind = .info
        defer { isTesting = false }

        // Branch 1: Server URL only (empty token) -> probe /health, save URL, redirect to AuthLoginSheet.
        if trimmedToken.isEmpty {
            statusMessage = "正在探活服务器 /health ..."
            do {
                let health = try await container.apiClient.checkHealth(serverUrl: normalizedUrl)
                await appState.applyServerConfig(serverUrl: normalizedUrl, token: nil)
                let verSuffix = health.version.isEmpty ? "" : "（\(health.version)）"
                PMHaptics.success()
                toastCenter.showSuccess("✅ 服务器地址已保存\(verSuffix)，请登录邮箱账号")
                router.replaceSheet(.authLogin)
            } catch {
                PMHaptics.error()
                statusKind = .error
                statusMessage = "❌ 探活 /health 失败：\(error.localizedDescription)"
            }
            return
        }

        // Branch 2: Token >= 8 chars -> verify /api/auth/me AND /api/stats, save credentials & refresh identity.
        statusMessage = "正在校验 /api/auth/me 与 /api/stats ..."
        do {
            async let meReq = container.apiClient.fetchMe(serverUrl: normalizedUrl, token: trimmedToken)
            async let statsReq = container.apiClient.fetchStats(serverUrl: normalizedUrl, token: trimmedToken)
            let (profile, stats) = try await (meReq, statsReq)

            let persisted = await appState.applyTokenSession(
                serverUrl: normalizedUrl,
                token: trimmedToken,
                profile: profile,
                stats: stats
            )
            guard persisted else {
                PMHaptics.error()
                statusKind = .error
                statusMessage = "❌ 口令验证通过，但本机凭据未能持久保存，请重试"
                return
            }

            let privNote: String
            if profile.isStaff {
                privNote = "（当前为客服只读模式）"
            } else if stats.canAccessPrivate {
                privNote = "，私密相册 \(stats.privateActive) 张（默认隐藏）"
            } else {
                privNote = ""
            }
            PMHaptics.success()
            toastCenter.showSuccess("✅ 连接成功！在线 \(stats.sampleActive) 张\(privNote) · \(stats.folderCount) 个目录")
            router.dismissSheet()
        } catch {
            PMHaptics.error()
            statusKind = .error
            statusMessage = "❌ 连接验证失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 2. AuthLoginSheet

public struct AuthLoginSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var serverUrl: String = ""
    @State private var showServerField = false
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var showPassword = false
    @State private var isSubmitting = false
    @State private var errorMessage: String = ""
    @State private var didSeed = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "📧 邮箱账号登录",
                subtitle: "登录你的独立图库账号（设备标识：iOS）"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if showServerField || serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel("服务器地址")
                            PMDarkTextField(
                                "例如 https://img.example.com",
                                text: $serverUrl,
                                keyboardType: .URL,
                                submitLabel: .next,
                                showsClearButton: true
                            )
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("服务器：\(serverUrl)")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Button("修改地址") {
                                PMHaptics.light()
                                withAnimation(PMAnimation.sectionExpand) {
                                    showServerField = true
                                }
                            }
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(PMColor.accentBlue)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PMColor.surfaceInset)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("邮箱地址")
                        PMDarkTextField(
                            "输入已绑定的邮箱",
                            text: $email,
                            keyboardType: .emailAddress,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("登录密码")
                        HStack(spacing: 8) {
                            PMDarkTextField(
                                "输入登录密码",
                                text: $password,
                                isSecure: !showPassword,
                                submitLabel: .go
                            ) {
                                Task { await submitLogin() }
                            }

                            Button {
                                PMHaptics.light()
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PMColor.textSecondary)
                                    .frame(width: 40, height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                            .fill(PMColor.bgInput)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                            .strokeBorder(PMColor.border, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                        }
                    }

                    if !errorMessage.isEmpty {
                        SettingsInlineStatusBanner(message: errorMessage, kind: .error)
                    }

                    HStack(spacing: 12) {
                        Button {
                            PMHaptics.selection()
                            router.replaceSheet(.authRegister)
                        } label: {
                            Text("没有账号？凭邀请码注册 ›")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PMColor.accentGreen)
                        }
                        Spacer(minLength: 0)
                        Button {
                            PMHaptics.selection()
                            router.replaceSheet(.serverConfig)
                        } label: {
                            Text("改用口令登录 ›")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(PMColor.textSecondary)
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 10) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }
                .frame(maxWidth: 110)

                PMFilledButton(
                    "登录",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isLoading: isSubmitting
                ) {
                    Task { await submitLogin() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .onAppear {
            if !didSeed {
                didSeed = true
                serverUrl = appState.serverURL
                showServerField = serverUrl.isEmpty
                email = appState.preferences.userEmail
            }
        }
    }

    private func submitLogin() async {
        guard !isSubmitting else { return }
        appState.dismissKeyboard()
        errorMessage = ""

        let normalizedUrl = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)

        guard AuthValidationHelper.isValidHTTPURL(normalizedUrl) else {
            PMHaptics.error()
            showServerField = true
            errorMessage = "请先填写有效的服务器地址（以 http:// 或 https:// 开头）"
            return
        }
        guard AuthValidationHelper.isLikelyEmail(cleanEmail) else {
            PMHaptics.error()
            errorMessage = "请输入有效的邮箱地址"
            return
        }
        guard !password.isEmpty else {
            PMHaptics.error()
            errorMessage = "请输入登录密码"
            return
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let result = try await container.apiClient.loginWithEmail(
                serverUrl: normalizedUrl,
                email: cleanEmail,
                password: password,
                deviceLabel: "iOS"
            )
            let persisted = await appState.applyAuthResult(result, serverUrl: normalizedUrl)
            guard persisted else {
                PMHaptics.error()
                errorMessage = "登录已通过，但本机安全存储写入失败，请重试"
                return
            }
            PMHaptics.success()
            toastCenter.showSuccess("✅ 欢迎回来：\(result.user.email)")
            router.dismissSheet()
        } catch {
            PMHaptics.error()
            errorMessage = "登录失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 3. AuthRegisterSheet

public struct AuthRegisterSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var serverUrl: String = ""
    @State private var showServerField = false
    @State private var inviteCode: String = ""
    @State private var email: String = ""
    @State private var password: String = ""
    @State private var displayName: String = ""
    @State private var showPassword = false
    @State private var isSubmitting = false
    @State private var errorMessage: String = ""
    @State private var didSeed = false

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "✨ 邀请码注册独立图库",
                subtitle: "每个注册邮箱拥有完全独立的私人图库空间与相册分类"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if showServerField || serverUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel("服务器地址")
                            PMDarkTextField(
                                "例如 https://img.example.com",
                                text: $serverUrl,
                                keyboardType: .URL,
                                submitLabel: .next,
                                showsClearButton: true
                            )
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("服务器：\(serverUrl)")
                                .font(PMFont.caption)
                                .foregroundStyle(PMColor.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Button("修改地址") {
                                PMHaptics.light()
                                withAnimation(PMAnimation.sectionExpand) {
                                    showServerField = true
                                }
                            }
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(PMColor.accentBlue)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(PMColor.surfaceInset)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(PMColor.divider, lineWidth: 1)
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("管理员邀请码", trailingButtonTitle: "📋 粘贴") {
                            let clip = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            if clip.isEmpty {
                                toastCenter.showWarning("剪贴板为空")
                            } else {
                                inviteCode = clip
                                toastCenter.showSuccess("已粘贴邀请码")
                            }
                        }
                        PMDarkTextField(
                            "输入管理员邀请码（如 QBB-XXXX-YYYY）",
                            text: $inviteCode,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("邮箱地址")
                        PMDarkTextField(
                            "输入你的邮箱（每个邮箱独立图库）",
                            text: $email,
                            keyboardType: .emailAddress,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("登录密码（至少 6 位）")
                        HStack(spacing: 8) {
                            PMDarkTextField(
                                "设置登录密码（至少 6 位）",
                                text: $password,
                                isSecure: !showPassword,
                                submitLabel: .next
                            )

                            Button {
                                PMHaptics.light()
                                showPassword.toggle()
                            } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PMColor.textSecondary)
                                    .frame(width: 40, height: 42)
                                    .background(
                                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                            .fill(PMColor.bgInput)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                                            .strokeBorder(PMColor.border, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("昵称（选填）")
                        PMDarkTextField(
                            "例如：老张 / 销售一部（可留空）",
                            text: $displayName,
                            submitLabel: .done,
                            showsClearButton: true
                        ) {
                            Task { await submitRegister() }
                        }
                    }

                    if !errorMessage.isEmpty {
                        SettingsInlineStatusBanner(message: errorMessage, kind: .error)
                    }

                    Button {
                        PMHaptics.selection()
                        router.replaceSheet(.authLogin)
                    } label: {
                        Text("已有账号？直接邮箱登录 ›")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PMColor.accentBlue)
                    }
                    .padding(.top, 2)
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 10) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }
                .frame(maxWidth: 110)

                PMFilledButton(
                    "注册并登录",
                    backgroundColor: PMColor.accentGreen,
                    height: 44,
                    isLoading: isSubmitting
                ) {
                    Task { await submitRegister() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .onAppear {
            if !didSeed {
                didSeed = true
                serverUrl = appState.serverURL
                showServerField = serverUrl.isEmpty
            }
        }
    }

    private func submitRegister() async {
        guard !isSubmitting else { return }
        appState.dismissKeyboard()
        errorMessage = ""

        let normalizedUrl = AppPreferencesSnapshot.normalizeServerURL(serverUrl)
        let cleanCode = inviteCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard AuthValidationHelper.isValidHTTPURL(normalizedUrl) else {
            PMHaptics.error()
            showServerField = true
            errorMessage = "请先填写有效的服务器地址（以 http:// 或 https:// 开头）"
            return
        }
        guard !cleanCode.isEmpty else {
            PMHaptics.error()
            errorMessage = "请输入管理员邀请码"
            return
        }
        guard AuthValidationHelper.isLikelyEmail(cleanEmail) else {
            PMHaptics.error()
            errorMessage = "请输入有效的邮箱地址"
            return
        }
        guard password.count >= 6 else {
            PMHaptics.error()
            errorMessage = "登录密码长度至少需要 6 位"
            return
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let result = try await container.apiClient.registerWithEmail(
                serverUrl: normalizedUrl,
                email: cleanEmail,
                password: password,
                inviteCode: cleanCode,
                displayName: cleanName.isEmpty ? nil : cleanName,
                deviceLabel: "iOS"
            )
            let persisted = await appState.applyAuthResult(result, serverUrl: normalizedUrl)
            guard persisted else {
                PMHaptics.error()
                errorMessage = "注册已通过，但本机安全存储写入失败，请重试"
                return
            }
            PMHaptics.success()
            toastCenter.showSuccess("✅ 注册成功！已进入你的独立图库")
            router.dismissSheet()
        } catch {
            PMHaptics.error()
            errorMessage = "注册失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 4. AuthBindEmailSheet

public struct AuthBindEmailSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var email: String = ""
    @State private var currentPassword: String = ""
    @State private var newPassword: String = ""
    @State private var displayName: String = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String = ""
    @State private var didSeed = false

    public init() {}

    private var alreadyBound: Bool {
        appState.currentProfile?.emailBound == true
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: alreadyBound ? "📧 修改绑定邮箱 / 密码" : "📧 绑定主管理员邮箱",
                subtitle: "绑定后可在任意设备直接用「邮箱 + 密码」登录完整图库，成功后将自动更新本地登录令牌。"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("要绑定的邮箱")
                        PMDarkTextField(
                            "输入邮箱地址",
                            text: $email,
                            keyboardType: .emailAddress,
                            submitLabel: .next,
                            showsClearButton: true
                        )
                    }

                    if alreadyBound {
                        VStack(alignment: .leading, spacing: 6) {
                            SettingsFieldLabel("当前登录密码")
                            PMDarkTextField(
                                "输入当前密码以验证身份",
                                text: $currentPassword,
                                isSecure: true,
                                submitLabel: .next
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel(alreadyBound ? "新密码（不改可留空）" : "设置登录密码（至少 6 位）")
                        PMDarkTextField(
                            alreadyBound ? "留空则保留原密码" : "设置至少 6 位登录密码",
                            text: $newPassword,
                            isSecure: true,
                            submitLabel: .next
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("昵称（选填）")
                        PMDarkTextField(
                            "展示昵称（可留空）",
                            text: $displayName,
                            submitLabel: .done,
                            showsClearButton: true
                        ) {
                            Task { await submitBind() }
                        }
                    }

                    if !errorMessage.isEmpty {
                        SettingsInlineStatusBanner(message: errorMessage, kind: .error)
                    }
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            HStack(spacing: 10) {
                PMFilledButton(
                    "取消",
                    backgroundColor: PMColor.secondaryButtonFill,
                    foregroundColor: PMColor.textSoftWhite,
                    borderColor: PMColor.secondaryButtonBorder,
                    height: 44
                ) {
                    router.dismissSheet()
                }
                .frame(maxWidth: 110)

                PMFilledButton(
                    alreadyBound ? "保存修改" : "确定绑定",
                    backgroundColor: PMColor.accentBlue,
                    height: 44,
                    isLoading: isSubmitting
                ) {
                    Task { await submitBind() }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
        .onAppear {
            if !didSeed {
                didSeed = true
                email = appState.currentProfile?.email.isEmpty == false
                    ? (appState.currentProfile?.email ?? "")
                    : appState.preferences.userEmail
                displayName = appState.currentProfile?.displayName ?? appState.preferences.userDisplayName
            }
        }
    }

    private func submitBind() async {
        guard !isSubmitting else { return }
        appState.dismissKeyboard()
        errorMessage = ""

        guard appState.isConfigured else {
            PMHaptics.error()
            errorMessage = "当前未登录服务器，请先配置服务器与口令"
            return
        }

        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AuthValidationHelper.isLikelyEmail(cleanEmail) else {
            PMHaptics.error()
            errorMessage = "请输入有效的邮箱地址"
            return
        }

        if alreadyBound && currentPassword.isEmpty {
            PMHaptics.error()
            errorMessage = "修改绑定邮箱时请输入当前密码"
            return
        }

        if !alreadyBound && newPassword.count < 6 {
            PMHaptics.error()
            errorMessage = "请设置至少 6 位登录密码"
            return
        }

        if alreadyBound && !newPassword.isEmpty && newPassword.count < 6 {
            PMHaptics.error()
            errorMessage = "新密码长度至少需要 6 位"
            return
        }

        let cleanName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let result = try await container.apiClient.bindEmail(
                serverUrl: appState.serverURL,
                token: appState.apiToken,
                email: cleanEmail,
                password: newPassword.isEmpty ? nil : newPassword,
                currentPassword: currentPassword.isEmpty ? nil : currentPassword,
                displayName: cleanName.isEmpty ? nil : cleanName
            )
            // Overwrite local token & session immediately.
            let persisted = await appState.applyAuthResult(result)
            guard persisted else {
                PMHaptics.error()
                errorMessage = "邮箱已绑定，但新令牌未能写入本机存储，请重新登录"
                return
            }
            PMHaptics.success()
            toastCenter.showSuccess("✅ 邮箱绑定成功：\(result.user.email)")
            router.dismissSheet()
        } catch {
            PMHaptics.error()
            errorMessage = "绑定失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 5. InviteGeneratorSheet

public struct InviteGeneratorSheet: View {
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var toastCenter: PMToastCenter

    @State private var note: String = ""
    @State private var maxUses: Int = 1
    @State private var isGenerating = false
    @State private var errorMessage: String = ""
    @State private var generatedInvites: [InviteInfo] = []

    private let quickUseCounts = [1, 3, 5, 10]

    public init() {}

    private var isOwner: Bool {
        appState.currentProfile?.isOwner ?? appState.preferences.userIsOwner
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "🎟️ 生成独立图库邀请码",
                subtitle: "对方使用邀请码注册后将拥有完全独立的私人图库，无法查看你的照片。"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if !appState.isConfigured || !isOwner {
                        SettingsInlineStatusBanner(
                            message: "仅主管理员（Owner）账号可生成邀请码。",
                            kind: .error
                        )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        SettingsFieldLabel("备注（选填）")
                        PMDarkTextField(
                            "例如：同事老张、展厅备用机（可留空）",
                            text: $note,
                            submitLabel: .done,
                            showsClearButton: true
                        )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            SettingsFieldLabel("最大使用次数")
                            Text("\(maxUses) 次")
                                .font(.system(size: 13, weight: .bold).monospacedDigit())
                                .foregroundStyle(PMColor.accentPurple)
                        }

                        HStack(spacing: 8) {
                            ForEach(quickUseCounts, id: \.self) { count in
                                PMFilterCapsule(
                                    title: "\(count) 次",
                                    isSelected: maxUses == count,
                                    activeColor: Color(hex: 0x7C3AED)
                                ) {
                                    maxUses = count
                                }
                            }
                            Spacer(minLength: 0)
                            Stepper("", value: $maxUses, in: 1 ... 100)
                                .labelsHidden()
                        }
                    }

                    if !errorMessage.isEmpty {
                        SettingsInlineStatusBanner(message: errorMessage, kind: .error)
                    }

                    PMFilledButton(
                        "🎟️ 生成并复制邀请码",
                        backgroundColor: Color(hex: 0x7C3AED),
                        borderColor: Color(hex: 0xA78BFA),
                        height: 44,
                        isLoading: isGenerating,
                        isDisabled: !appState.isConfigured || !isOwner
                    ) {
                        Task { await generateInvite() }
                    }

                    if let latest = generatedInvites.first {
                        latestInviteCard(latest)
                    }

                    if generatedInvites.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("本次已生成记录")
                                .font(PMFont.sectionHeader)
                                .foregroundStyle(PMColor.textSecondary)

                            ForEach(generatedInvites.dropFirst()) { invite in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(invite.code)
                                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(PMColor.textPrimary)
                                        let noteText = invite.note.isEmpty ? "无备注" : invite.note
                                        Text("\(noteText) · 可用 \(invite.maxUses) 次")
                                            .font(PMFont.caption)
                                            .foregroundStyle(PMColor.textSecondary)
                                    }
                                    Spacer(minLength: 0)
                                    Button("复制") {
                                        copyInviteCode(invite.code)
                                    }
                                    .font(PMFont.buttonCompact)
                                    .foregroundStyle(PMColor.accentTeal)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(PMColor.surfaceInset)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(PMColor.divider, lineWidth: 1)
                                )
                            }
                        }
                    }
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            PMFilledButton(
                "完成",
                backgroundColor: PMColor.secondaryButtonFill,
                foregroundColor: PMColor.textSoftWhite,
                borderColor: PMColor.secondaryButtonBorder,
                height: 44
            ) {
                router.dismissSheet()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
    }

    private func latestInviteCard(_ invite: InviteInfo) -> some View {
        PMDarkCard(
            horizontalPadding: 14,
            verticalPadding: 14,
            cornerRadius: PMRadius.album,
            fillColor: Color(hex: 0x161E2E),
            borderColor: Color(hex: 0x30D158).opacity(0.65)
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("✅ 邀请码已生成")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(PMColor.accentGreen)
                    Spacer(minLength: 0)
                    PMBadge(
                        text: "可用 \(invite.maxUses) 次",
                        foregroundColor: Color(hex: 0xD8B4FE),
                        backgroundColor: Color(hex: 0x3B0764),
                        borderColor: Color(hex: 0x9333EA)
                    )
                }

                Text(invite.code)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(PMColor.surfaceInset)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(PMColor.divider, lineWidth: 1)
                    )
                    .textSelection(.enabled)

                if !invite.note.isEmpty {
                    Text("备注：\(invite.note)")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textSecondary)
                }

                Text("使用方法：发给朋友，让对方点「邀请码注册」绑定邮箱即可拥有独立图库。")
                    .font(PMFont.caption)
                    .foregroundStyle(PMColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                PMFilledButton(
                    "📋 一键复制邀请码",
                    backgroundColor: PMColor.accentBlue,
                    height: 40
                ) {
                    copyInviteCode(invite.code)
                }
            }
        }
    }

    private func generateInvite() async {
        guard !isGenerating else { return }
        appState.dismissKeyboard()
        errorMessage = ""

        isGenerating = true
        defer { isGenerating = false }

        do {
            let invite = try await container.apiClient.createInviteCode(
                serverUrl: appState.serverURL,
                token: appState.apiToken,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                maxUses: max(1, min(100, maxUses))
            )
            generatedInvites.insert(invite, at: 0)
            note = ""
            copyInviteCode(invite.code)
        } catch {
            PMHaptics.error()
            errorMessage = "生成失败：\(error.localizedDescription)"
        }
    }

    private func copyInviteCode(_ code: String) {
        UIPasteboard.general.string = code
        PMHaptics.success()
        toastCenter.showSuccess("✅ 邀请码已复制到剪贴板：\(code)")
    }
}

// MARK: - 6. UpdateReleaseSheet (D5-A GitHub Releases .ipa Update)

#if PM_APP_STORE
public struct UpdateReleaseSheet: View {
    @EnvironmentObject private var router: AppRouter

    public let info: AppUpdateInfo

    public init(info: AppUpdateInfo) {
        self.info = info
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "版本信息",
                subtitle: "当前为 App Store 发行版本，应用更新由 App Store 统一提供。"
            ) {
                router.dismissSheet()
            }

            VStack(alignment: .leading, spacing: 12) {
                PMDarkCard(
                    horizontalPadding: 14,
                    verticalPadding: 12,
                    cornerRadius: PMRadius.album,
                    fillColor: PMColor.surfaceInset
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("趣宝宝找图 · App Store 版")
                            .font(PMFont.rowTitle)
                            .foregroundStyle(PMColor.textPrimary)
                        Text("当前版本：\(AppGroupConstants.displayVersion) (\(AppGroupConstants.buildNumber))")
                            .font(PMFont.caption.monospacedDigit())
                            .foregroundStyle(PMColor.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            .padding(18)

            PMGroupedDivider(insetLeading: 0)

            PMFilledButton(
                "关闭",
                backgroundColor: PMColor.secondaryButtonFill,
                foregroundColor: PMColor.textSoftWhite,
                borderColor: PMColor.secondaryButtonBorder,
                height: 44
            ) {
                router.dismissSheet()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
    }
}
#else
public struct UpdateReleaseSheet: View {
    @EnvironmentObject private var router: AppRouter

    public let info: AppUpdateInfo

    public init(info: AppUpdateInfo) {
        self.info = info
    }

    public var body: some View {
        VStack(spacing: 0) {
            SettingsSheetHeader(
                title: "🆕 发现新版本",
                subtitle: "来源：GitHub Releases（iOS 原生 .ipa 安装包）"
            ) {
                router.dismissSheet()
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    PMDarkCard(
                        horizontalPadding: 14,
                        verticalPadding: 12,
                        cornerRadius: PMRadius.album,
                        fillColor: Color(hex: 0x0E2419),
                        borderColor: PMColor.accentGreen.opacity(0.6)
                    ) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(info.latestVersion.isEmpty ? info.tagName : info.latestVersion)
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(PMColor.accentGreen)
                                Spacer(minLength: 0)
                                PMBadge(
                                    text: "当前 \(AppGroupConstants.displayVersion)",
                                    foregroundColor: PMColor.textSoftWhite,
                                    backgroundColor: PMColor.bgElevated,
                                    borderColor: PMColor.border
                                )
                            }

                            if !info.assetName.isEmpty {
                                let sizeSuffix = info.assetSizeBytes > 0
                                    ? " · \(ByteFormatters.formatBytes(info.assetSizeBytes))"
                                    : ""
                                Text("安装包：\(info.assetName)\(sizeSuffix)")
                                    .font(PMFont.caption)
                                    .foregroundStyle(Color(hex: 0xA7F3D0))
                            }

                            if !info.publishedAt.isEmpty {
                                Text("发布时间：\(formattedPublishedAt)")
                                    .font(PMFont.caption)
                                    .foregroundStyle(PMColor.textSecondary)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("更新日志")
                            .font(PMFont.sectionHeader)
                            .foregroundStyle(PMColor.textSecondary)

                        PMDarkCard(
                            horizontalPadding: 14,
                            verticalPadding: 12,
                            cornerRadius: PMRadius.album,
                            fillColor: PMColor.surfaceInset
                        ) {
                            Text(
                                info.releaseNotes.isEmpty
                                    ? "本次发布包含新功能优化与稳定性修复，欢迎前往下载更新。"
                                    : info.releaseNotes
                            )
                            .font(PMFont.body)
                            .foregroundStyle(PMColor.textSoftWhite)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        }
                    }

                    Text("说明：受 iOS 系统限制不支持应用内覆盖安装，点击下方按钮将通过 Safari 下载 .ipa 文件，随后可使用 TrollStore、AltStore 或 Sideloadly 完成覆盖升级，原有图库数据与本地配置均完整保留。")
                        .font(PMFont.caption)
                        .foregroundStyle(PMColor.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(18)
            }

            PMGroupedDivider(insetLeading: 0)

            VStack(spacing: 8) {
                PMFilledButton(
                    "🌐 前往 Safari 下载 .ipa",
                    backgroundColor: PMColor.accentGreen,
                    height: 46
                ) {
                    AppUpdateChecker.openDownloadInSafari(info: info)
                }

                if !info.releasePageUrl.isEmpty && info.releasePageUrl != info.downloadUrl {
                    PMFilledButton(
                        "📄 打开 GitHub Release 页面",
                        backgroundColor: PMColor.secondaryButtonFill,
                        foregroundColor: PMColor.textSoftWhite,
                        borderColor: PMColor.secondaryButtonBorder,
                        height: 40
                    ) {
                        if let url = URL(string: info.releasePageUrl),
                           url.scheme == "https" || url.scheme == "http" {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .background(PMColor.bgModal.ignoresSafeArea())
    }

    private var formattedPublishedAt: String {
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: info.publishedAt) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return formatter.string(from: date)
        }
        return info.publishedAt
    }
}
#endif
