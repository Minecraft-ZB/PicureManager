import PictureManagerCore
import SwiftUI
import UIKit

// MARK: - Section Header & Grouped Card Containers

public struct PMSectionHeader: View {
    public let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(PMFont.sectionHeader)
            .tracking(0.4)
            .foregroundStyle(PMColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 6)
    }
}

/// Cupertino dark grouped card (`#16181F` fill, 1pt `#262936` border, 16pt corner radius).
public struct PMDarkCard<Content: View>: View {
    public let horizontalPadding: CGFloat
    public let verticalPadding: CGFloat
    public let cornerRadius: CGFloat
    public let fillColor: Color
    public let borderColor: Color
    private let content: Content

    public init(
        horizontalPadding: CGFloat = PMSpacing.cardPaddingH,
        verticalPadding: CGFloat = PMSpacing.cardPaddingV,
        cornerRadius: CGFloat = PMRadius.card,
        fillColor: Color = PMColor.bgCard,
        borderColor: Color = PMColor.border,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.cornerRadius = cornerRadius
        self.fillColor = fillColor
        self.borderColor = borderColor
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(fillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 1)
        )
    }
}

/// 1px hairline divider with optional 42pt leading inset matching Cupertino grouped list rows.
public struct PMGroupedDivider: View {
    public let insetLeading: CGFloat
    public let color: Color

    public init(
        insetLeading: CGFloat = PMSpacing.groupedDividerInset,
        color: Color = PMColor.divider
    ) {
        self.insetLeading = insetLeading
        self.color = color
    }

    public var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1.0 / UIScreen.main.scale)
            .padding(.leading, insetLeading)
    }
}

/// Indented dark inset sub-group with a 3pt colored left accent bar (for child switches / nested options).
public struct PMNestedSubGroup<Content: View>: View {
    public let accentColor: Color
    private let content: Content

    public init(
        accentColor: Color = PMColor.accentBlue,
        @ViewBuilder content: () -> Content
    ) {
        self.accentColor = accentColor
        self.content = content()
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(accentColor)
                .frame(width: 3)
                .padding(.vertical, 6)

            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.nested, style: .continuous)
                .fill(PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.nested, style: .continuous)
                .strokeBorder(PMColor.divider, lineWidth: 1)
        )
    }
}

// MARK: - Pressable Spring Button Style

/// Cupertino tactile press-down micro-scale (0.96) + spring rebound matching Android `attachSpringPress`.
public struct PMPressableButtonStyle: ButtonStyle {
    public let scaleDown: CGFloat
    public let dimOpacity: Double

    public init(scaleDown: CGFloat = 0.96, dimOpacity: Double = 0.88) {
        self.scaleDown = scaleDown
        self.dimOpacity = dimOpacity
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scaleDown : 1.0)
            .opacity(configuration.isPressed ? dimOpacity : 1.0)
            .animation(
                configuration.isPressed ? PMAnimation.pressDown : PMAnimation.pressRelease,
                value: configuration.isPressed
            )
    }
}

/// Styled dark-mode primary/colored action button.
public struct PMFilledButton: View {
    public let title: String
    public let backgroundColor: Color
    public let foregroundColor: Color
    public let borderColor: Color?
    public let cornerRadius: CGFloat
    public let height: CGFloat
    public let isLoading: Bool
    public let isDisabled: Bool
    public let action: () -> Void

    public init(
        _ title: String,
        backgroundColor: Color = PMColor.accentBlue,
        foregroundColor: Color = .white,
        borderColor: Color? = nil,
        cornerRadius: CGFloat = PMRadius.button,
        height: CGFloat = 44,
        isLoading: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.backgroundColor = backgroundColor
        self.foregroundColor = foregroundColor
        self.borderColor = borderColor
        self.cornerRadius = cornerRadius
        self.height = height
        self.isLoading = isLoading
        self.isDisabled = isDisabled
        self.action = action
    }

    public var body: some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .tint(foregroundColor)
                        .scaleEffect(0.85)
                }
                Text(title)
                    .font(PMFont.button)
                    .lineLimit(1)
            }
            .foregroundStyle(foregroundColor)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(backgroundColor.opacity(isDisabled ? 0.45 : 1.0))
            )
            .overlay(
                Group {
                    if let borderColor {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 1)
                    }
                }
            )
        }
        .buttonStyle(PMPressableButtonStyle())
        .disabled(isDisabled || isLoading)
    }
}

// MARK: - Badges, Filter Capsules, Chips & Segmented Control

public struct PMBadge: View {
    public let text: String
    public let foregroundColor: Color
    public let backgroundColor: Color
    public let borderColor: Color?

    public init(
        text: String,
        foregroundColor: Color = .white,
        backgroundColor: Color = PMColor.accentBlue,
        borderColor: Color? = nil
    ) {
        self.text = text
        self.foregroundColor = foregroundColor
        self.backgroundColor = backgroundColor
        self.borderColor = borderColor
    }

    public var body: some View {
        Text(text)
            .font(PMFont.badge)
            .foregroundStyle(foregroundColor)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: PMRadius.badge, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                Group {
                    if let borderColor {
                        RoundedRectangle(cornerRadius: PMRadius.badge, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 1)
                    }
                }
            )
    }
}

/// Selectable capsule button for gallery filters (`全部 / 收藏 / 视频 / GIF / 未打标`) & toolbars.
public struct PMFilterCapsule: View {
    public let title: String
    public let isSelected: Bool
    public let activeColor: Color
    public let action: () -> Void

    public init(
        title: String,
        isSelected: Bool,
        activeColor: Color = PMColor.accentBlue,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isSelected = isSelected
        self.activeColor = activeColor
        self.action = action
    }

    public var body: some View {
        Button {
            PMHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? Color.white : PMColor.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? activeColor : PMColor.bgElevated)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? activeColor.opacity(0.9) : PMColor.border, lineWidth: 1)
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.94))
    }
}

/// Versatile interactive pill chip supporting selection highlight, optional close `×`, and optional long-press.
public struct PMChipPill: View {
    public let title: String
    public let isSelected: Bool
    public let accentColor: Color
    public let isStrikethrough: Bool
    public let leadingText: String?
    public let onTap: (() -> Void)?
    public let onRemove: (() -> Void)?
    public let onLongPress: (() -> Void)?

    public init(
        title: String,
        isSelected: Bool = false,
        accentColor: Color = PMColor.accentBlue,
        isStrikethrough: Bool = false,
        leadingText: String? = nil,
        onTap: (() -> Void)? = nil,
        onRemove: (() -> Void)? = nil,
        onLongPress: (() -> Void)? = nil
    ) {
        self.title = title
        self.isSelected = isSelected
        self.accentColor = accentColor
        self.isStrikethrough = isStrikethrough
        self.leadingText = leadingText
        self.onTap = onTap
        self.onRemove = onRemove
        self.onLongPress = onLongPress
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let leadingText, !leadingText.isEmpty {
                Text(leadingText)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isSelected ? Color.white : accentColor)
            }

            Text(title)
                .font(.system(size: 12.5, weight: isSelected ? .bold : .medium))
                .strikethrough(isStrikethrough, color: PMColor.textSecondary)
                .foregroundStyle(isSelected ? Color.white : PMColor.textSoftWhite)
                .lineLimit(1)

            if let onRemove {
                Button {
                    PMHaptics.light()
                    onRemove()
                } label: {
                    Text("×")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(isSelected ? Color.white.opacity(0.9) : PMColor.textSecondary)
                        .frame(width: 18, height: 18)
                        .background(
                            Circle()
                                .fill(Color.white.opacity(isSelected ? 0.18 : 0.08))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, onRemove == nil ? 11 : 6)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(isSelected ? accentColor : PMColor.bgElevated)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(isSelected ? accentColor : PMColor.border, lineWidth: 1)
        )
        .contentShape(Capsule())
        .onTapGesture {
            if let onTap {
                PMHaptics.selection()
                onTap()
            }
        }
        .onLongPressGesture(minimumDuration: 0.45) {
            if let onLongPress {
                PMHaptics.medium()
                onLongPress()
            }
        }
    }
}

/// Cupertino dark segmented control matching `UiKit.createSegmentedControl`.
public struct PMSegmentedControl<Option: Hashable>: View {
    public let options: [Option]
    @Binding public var selection: Option
    public let titleProvider: (Option) -> String

    public init(
        options: [Option],
        selection: Binding<Option>,
        titleProvider: @escaping (Option) -> String
    ) {
        self.options = options
        self._selection = selection
        self.titleProvider = titleProvider
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button {
                    if selection != option {
                        PMHaptics.selection()
                        withAnimation(PMAnimation.appleEaseOut(duration: 0.18)) {
                            selection = option
                        }
                    }
                } label: {
                    Text(titleProvider(option))
                        .font(.system(size: 13, weight: isSelected ? .bold : .regular))
                        .foregroundStyle(isSelected ? PMColor.textPrimary : PMColor.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .background(
                            Group {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: PMRadius.segmentedInner, style: .continuous)
                                        .fill(PMColor.segmentedActive)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: PMRadius.segmentedInner, style: .continuous)
                                                .strokeBorder(PMColor.segmentedActiveBorder, lineWidth: 1)
                                        )
                                }
                            }
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.segmentedOuter, style: .continuous)
                .fill(PMColor.surfaceInset)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.segmentedOuter, style: .continuous)
                .strokeBorder(PMColor.divider, lineWidth: 1)
        )
    }
}

// MARK: - Dark Text Field

public struct PMDarkTextField: View {
    public let placeholder: String
    @Binding public var text: String
    public let isSecure: Bool
    public let keyboardType: UIKeyboardType
    public let submitLabel: SubmitLabel
    public let showsClearButton: Bool
    public let onSubmit: (() -> Void)?

    public init(
        _ placeholder: String,
        text: Binding<String>,
        isSecure: Bool = false,
        keyboardType: UIKeyboardType = .default,
        submitLabel: SubmitLabel = .done,
        showsClearButton: Bool = false,
        onSubmit: (() -> Void)? = nil
    ) {
        self.placeholder = placeholder
        self._text = text
        self.isSecure = isSecure
        self.keyboardType = keyboardType
        self.submitLabel = submitLabel
        self.showsClearButton = showsClearButton
        self.onSubmit = onSubmit
    }

    public var body: some View {
        HStack(spacing: 8) {
            Group {
                if isSecure {
                    SecureField(
                        "",
                        text: $text,
                        prompt: Text(placeholder).foregroundColor(PMColor.textMuted)
                    )
                } else {
                    TextField(
                        "",
                        text: $text,
                        prompt: Text(placeholder).foregroundColor(PMColor.textMuted)
                    )
                }
            }
            .font(.system(size: 14.5))
            .foregroundStyle(PMColor.textPrimary)
            .keyboardType(keyboardType)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(submitLabel)
            .onSubmit {
                onSubmit?()
            }

            if showsClearButton && !text.isEmpty {
                Button {
                    PMHaptics.light()
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(PMColor.textMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                .fill(PMColor.bgInput)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PMRadius.input, style: .continuous)
                .strokeBorder(PMColor.border, lineWidth: 1)
        )
    }
}

// MARK: - Unified Dark Modal Card Container

/// Unified Cupertino Dark Modal container matching Android `UiKit.showDarkCardDialog`:
/// - Width 88%–94% of screen width (default 92%, max 520pt on iPad)
/// - Dimmed backdrop `0.62`
/// - 230ms `APPLE_EASE_OUT` scale (0.94 -> 1.0) + vertical glide (18pt -> 0) + fade-in entrance
public struct PMDarkDialogCard<Content: View>: View {
    public let widthRatio: CGFloat
    public let maxWidth: CGFloat
    public let cornerRadius: CGFloat
    public let dismissOnBackdropTap: Bool
    public let onDismiss: (() -> Void)?
    private let content: Content

    @State private var appeared = false

    public init(
        widthRatio: CGFloat = PMSpacing.modalDefaultWidthRatio,
        maxWidth: CGFloat = 520,
        cornerRadius: CGFloat = PMRadius.modal,
        dismissOnBackdropTap: Bool = true,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.widthRatio = min(0.94, max(0.88, widthRatio))
        self.maxWidth = maxWidth
        self.cornerRadius = cornerRadius
        self.dismissOnBackdropTap = dismissOnBackdropTap
        self.onDismiss = onDismiss
        self.content = content()
    }

    public var body: some View {
        GeometryReader { geo in
            let targetWidth = min(maxWidth, geo.size.width * widthRatio)
            ZStack {
                PMColor.modalBackdrop
                    .ignoresSafeArea()
                    .opacity(appeared ? 1.0 : 0.0)
                    .onTapGesture {
                        if dismissOnBackdropTap {
                            onDismiss?()
                        }
                    }

                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .padding(20)
                .frame(width: targetWidth)
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(PMColor.bgModal)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(PMColor.border, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.45), radius: 24, x: 0, y: 12)
                .scaleEffect(appeared ? 1.0 : 0.94)
                .offset(y: appeared ? 0 : 18)
                .opacity(appeared ? 1.0 : 0.0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                withAnimation(PMAnimation.appleEaseOut(duration: 0.23)) {
                    appeared = true
                }
            }
        }
    }
}

// MARK: - 3.5-Second Two-Step Anti-Accidental-Delete Button

public enum PMTwoStepButtonVariant: Sendable {
    /// Standard full-width or flexible destructive button (e.g. bottom viewer bar / modal footer).
    case standard
    /// Compact capsule or toolbar button (e.g. inline trash row or multi-select bar).
    case compact
}

/// 1:1 port of Android's 3.5-second two-step confirmation guardrail:
/// First tap arms the button (`删除` -> `再点确认删除`) with warning haptics and auto-resets after 3.5s.
/// Second tap within 3.5s commits `onConfirm()` immediately.
public struct PMTwoStepConfirmButton: View {
    public let title: String
    public let confirmTitle: String
    public let variant: PMTwoStepButtonVariant
    public let timeoutSeconds: TimeInterval
    public let isDisabled: Bool
    public let normalBackgroundColor: Color
    public let normalForegroundColor: Color
    public let armedBackgroundColor: Color
    public let onConfirm: () -> Void

    @State private var isArmed = false
    @State private var resetTask: Task<Void, Never>?

    public init(
        title: String = "🗑️ 删除",
        confirmTitle: String = "再点确认删除",
        variant: PMTwoStepButtonVariant = .standard,
        timeoutSeconds: TimeInterval = 3.5,
        isDisabled: Bool = false,
        normalBackgroundColor: Color = PMColor.secondaryButtonFill,
        normalForegroundColor: Color = PMColor.accentRed,
        armedBackgroundColor: Color = PMColor.accentRed,
        onConfirm: @escaping () -> Void
    ) {
        self.title = title
        self.confirmTitle = confirmTitle
        self.variant = variant
        self.timeoutSeconds = timeoutSeconds
        self.isDisabled = isDisabled
        self.normalBackgroundColor = normalBackgroundColor
        self.normalForegroundColor = normalForegroundColor
        self.armedBackgroundColor = armedBackgroundColor
        self.onConfirm = onConfirm
    }

    public var body: some View {
        Button {
            handleTap()
        } label: {
            Text(isArmed ? confirmTitle : title)
                .font(variant == .compact ? .system(size: 12.5, weight: .bold) : PMFont.buttonCompact)
                .foregroundStyle(isArmed ? Color.white : normalForegroundColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, variant == .compact ? 10 : 12)
                .frame(maxWidth: variant == .compact ? nil : .infinity)
                .frame(height: variant == .compact ? 32 : 38)
                .background(
                    RoundedRectangle(
                        cornerRadius: variant == .compact ? 10 : PMRadius.button,
                        style: .continuous
                    )
                    .fill(isArmed ? armedBackgroundColor : normalBackgroundColor)
                )
                .overlay(
                    RoundedRectangle(
                        cornerRadius: variant == .compact ? 10 : PMRadius.button,
                        style: .continuous
                    )
                    .strokeBorder(
                        isArmed ? armedBackgroundColor : PMColor.accentRed.opacity(0.35),
                        lineWidth: 1
                    )
                )
        }
        .buttonStyle(PMPressableButtonStyle(scaleDown: 0.95))
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .animation(PMAnimation.appleEaseOut(duration: 0.16), value: isArmed)
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
            isArmed = false
        }
    }

    private func handleTap() {
        if isArmed {
            resetTask?.cancel()
            resetTask = nil
            isArmed = false
            PMHaptics.medium()
            onConfirm()
        } else {
            PMHaptics.warning()
            isArmed = true
            resetTask?.cancel()
            let nanos = UInt64(max(0.5, timeoutSeconds) * 1_000_000_000)
            resetTask = Task {
                try? await Task.sleep(nanoseconds: nanos)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    isArmed = false
                    resetTask = nil
                }
            }
        }
    }
}

// MARK: - Remote Async Image View

public enum PMRemoteImageTier: Hashable, Sendable {
    case thumbnail(maxPixelSize: Int = 512)
    case preview(maxPixelSize: Int = 2048)

    public var cacheCategory: MediaCacheCategory {
        switch self {
        case .thumbnail:
            return .thumbnail
        case .preview:
            return .preview
        }
    }
}

/// Environment key providing `RemoteImageLoader` across the SwiftUI view hierarchy without coupling DesignSystem to `AppContainer`.
private struct RemoteImageLoaderEnvironmentKey: EnvironmentKey {
    static let defaultValue: RemoteImageLoader? = nil
}

public extension EnvironmentValues {
    var remoteImageLoader: RemoteImageLoader? {
        get { self[RemoteImageLoaderEnvironmentKey.self] }
        set { self[RemoteImageLoaderEnvironmentKey.self] = newValue }
    }
}

/// Authenticated remote image view powered by `RemoteImageLoader` + `DiskMediaCache` + `ImageIO` downsampling.
/// Automatically cancels in-flight downloads when scrolled offscreen via SwiftUI `.task(id:)`.
public struct PMAsyncImageView: View {
    public let url: String
    public let cacheKey: String
    public let tier: PMRemoteImageTier
    public let contentMode: ContentMode
    public let placeholderColor: Color
    public let forceRefreshToken: UInt64
    private let explicitLoader: RemoteImageLoader?

    @Environment(\.remoteImageLoader) private var environmentLoader
    @State private var loadedImage: UIImage?
    @State private var failed = false

    public init(
        url: String,
        cacheKey: String,
        tier: PMRemoteImageTier = .thumbnail(),
        contentMode: ContentMode = .fill,
        placeholderColor: Color = PMColor.bgElevated,
        forceRefreshToken: UInt64 = 0,
        loader: RemoteImageLoader? = nil
    ) {
        self.url = url
        self.cacheKey = cacheKey
        self.tier = tier
        self.contentMode = contentMode
        self.placeholderColor = placeholderColor
        self.forceRefreshToken = forceRefreshToken
        self.explicitLoader = loader
    }

    private var activeLoader: RemoteImageLoader? {
        explicitLoader ?? environmentLoader
    }

    private struct TaskIdentity: Equatable {
        let url: String
        let cacheKey: String
        let tier: PMRemoteImageTier
        let forceRefreshToken: UInt64
    }

    public var body: some View {
        let fastCached = loadedImage ?? activeLoader?.cachedImage(
            cacheKey: cacheKey,
            category: tier.cacheCategory
        )

        ZStack {
            placeholderColor

            if let image = fastCached {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity.animation(.easeIn(duration: 0.16)))
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(PMColor.textMuted)
            }
        }
        .clipped()
        .task(id: TaskIdentity(
            url: url,
            cacheKey: cacheKey,
            tier: tier,
            forceRefreshToken: forceRefreshToken
        )) {
            await loadImageIfNeeded()
        }
    }

    @MainActor
    private func loadImageIfNeeded() async {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, let loader = activeLoader else {
            loadedImage = nil
            failed = trimmedURL.isEmpty
            return
        }

        let forceRefresh = forceRefreshToken > 0
        if !forceRefresh,
           let mem = loader.cachedImage(cacheKey: cacheKey, category: tier.cacheCategory) {
            loadedImage = mem
            failed = false
            return
        }

        failed = false
        do {
            let image: UIImage
            switch tier {
            case let .thumbnail(maxPixelSize):
                image = try await loader.loadThumb(
                    url: trimmedURL,
                    cacheKey: cacheKey,
                    maxPixelSize: maxPixelSize,
                    forceRefresh: forceRefresh
                )
            case let .preview(maxPixelSize):
                image = try await loader.loadPreview(
                    url: trimmedURL,
                    cacheKey: cacheKey,
                    maxPixelSize: maxPixelSize,
                    forceRefresh: forceRefresh
                )
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.16)) {
                loadedImage = image
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if loadedImage == nil {
                failed = true
            }
        }
    }
}

// MARK: - Lightweight Dark Capsule Toast Queue & Overlay

public enum PMToastStyle: Sendable, Equatable {
    case info
    case success
    case warning
    case error

    public var accentColor: Color {
        switch self {
        case .info:
            return PMColor.accentBlue
        case .success:
            return PMColor.accentGreen
        case .warning:
            return PMColor.accentOrange
        case .error:
            return PMColor.accentRed
        }
    }

    public var iconName: String {
        switch self {
        case .info:
            return "info.circle.fill"
        case .success:
            return "checkmark.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .error:
            return "xmark.circle.fill"
        }
    }
}

public enum PMToastPosition: Sendable, Equatable {
    case top
    case bottom
}

public struct PMToastItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let message: String
    public let style: PMToastStyle
    public let position: PMToastPosition
    public let duration: TimeInterval

    public init(
        id: UUID = UUID(),
        message: String,
        style: PMToastStyle = .info,
        position: PMToastPosition = .top,
        duration: TimeInterval = 2.4
    ) {
        self.id = id
        self.message = message
        self.style = style
        self.position = position
        self.duration = max(0.8, duration)
    }
}

/// MainActor toast queue observable powering `PMToastOverlay` across the entire app.
@MainActor
public final class PMToastCenter: ObservableObject {
    @Published public private(set) var currentToast: PMToastItem?

    private var queue: [PMToastItem] = []
    private var dismissTask: Task<Void, Never>?

    public init() {}

    public func show(
        _ message: String,
        style: PMToastStyle = .info,
        position: PMToastPosition = .top,
        duration: TimeInterval = 2.4
    ) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let item = PMToastItem(
            message: trimmed,
            style: style,
            position: position,
            duration: duration
        )

        if let current = currentToast, current.message == trimmed, current.style == style {
            scheduleDismiss(for: current)
            return
        }

        if currentToast == nil {
            present(item)
        } else {
            // Keep queue responsive: replace pending duplicate or cap queue depth at 3.
            queue.removeAll { $0.message == trimmed }
            if queue.count >= 3 {
                queue.removeFirst()
            }
            queue.append(item)
        }
    }

    public func showSuccess(_ message: String, position: PMToastPosition = .top) {
        show(message, style: .success, position: position)
    }

    public func showWarning(_ message: String, position: PMToastPosition = .top) {
        show(message, style: .warning, position: position)
    }

    public func showError(_ message: String, position: PMToastPosition = .top) {
        show(message, style: .error, position: position, duration: 3.0)
    }

    public func dismissCurrent() {
        dismissTask?.cancel()
        dismissTask = nil
        withAnimation(PMAnimation.appleEaseOut(duration: 0.18)) {
            currentToast = nil
        }
        advanceQueueIfNeeded()
    }

    private func present(_ item: PMToastItem) {
        withAnimation(PMAnimation.appleSpring) {
            currentToast = item
        }
        scheduleDismiss(for: item)
    }

    private func scheduleDismiss(for item: PMToastItem) {
        dismissTask?.cancel()
        let nanos = UInt64(item.duration * 1_000_000_000)
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.finishToast(id: item.id)
        }
    }

    private func finishToast(id: UUID) {
        guard currentToast?.id == id else { return }
        dismissTask = nil
        withAnimation(PMAnimation.appleEaseOut(duration: 0.18)) {
            currentToast = nil
        }
        advanceQueueIfNeeded()
    }

    private func advanceQueueIfNeeded() {
        guard currentToast == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            self?.present(next)
        }
    }
}

/// Top/bottom floating dark capsule Toast overlay hosted at root window level.
public struct PMToastOverlay: View {
    @ObservedObject public var toastCenter: PMToastCenter
    public let bottomInset: CGFloat

    public init(toastCenter: PMToastCenter, bottomInset: CGFloat = 76) {
        self.toastCenter = toastCenter
        self.bottomInset = bottomInset
    }

    public var body: some View {
        ZStack {
            if let toast = toastCenter.currentToast {
                VStack {
                    if toast.position == .bottom {
                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: toast.style.iconName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(toast.style.accentColor)

                        Text(toast.message)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PMColor.textPrimary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        Capsule(style: .continuous)
                            .fill(PMColor.bgModal.opacity(0.96))
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(toast.style.accentColor.opacity(0.45), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.42), radius: 14, x: 0, y: 6)
                    .padding(.horizontal, 20)
                    .padding(.top, toast.position == .top ? 12 : 0)
                    .padding(.bottom, toast.position == .bottom ? bottomInset : 0)
                    .onTapGesture {
                        toastCenter.dismissCurrent()
                    }
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: toast.position == .top ? .top : .bottom)
                                .combined(with: .opacity)
                                .combined(with: .scale(scale: 0.94)),
                            removal: .opacity
                        )
                    )

                    if toast.position == .top {
                        Spacer(minLength: 0)
                    }
                }
                .allowsHitTesting(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(toastCenter.currentToast != nil)
        .animation(PMAnimation.appleSpring, value: toastCenter.currentToast?.id)
    }
}
