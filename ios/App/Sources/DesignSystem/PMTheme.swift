import SwiftUI
import UIKit

// MARK: - Color Hex Helper

public extension Color {
    /// Creates an sRGB `Color` from a 24-bit RGB hex integer (`0xRRGGBB`) and optional opacity.
    init(hex: UInt32, opacity: Double = 1.0) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

public extension UIColor {
    /// Creates an sRGB `UIColor` from a 24-bit RGB hex integer (`0xRRGGBB`) and optional alpha.
    convenience init(pmHex: UInt32, alpha: CGFloat = 1.0) {
        let red = CGFloat((pmHex >> 16) & 0xFF) / 255.0
        let green = CGFloat((pmHex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(pmHex & 0xFF) / 255.0
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }
}

// MARK: - Cupertino Dark Mode Color Tokens (1:1 Aligned with Android UiKit.kt)

public enum PMColor {
    // Surfaces & Backgrounds
    public static let oledBlack = Color(hex: 0x000000)
    public static let bgCanvas = Color(hex: 0x0B0D12)
    public static let bgCard = Color(hex: 0x16181F)
    public static let bgCardPressed = Color(hex: 0x21242E)
    public static let bgModal = Color(hex: 0x14161D)
    public static let bgDock = Color(hex: 0x14161D, opacity: 0.95)
    public static let bgElevated = Color(hex: 0x1E212B)
    public static let surfaceElevated = Color(hex: 0x1C1F28)
    public static let bgInput = Color(hex: 0x1A1D26)
    public static let surfaceInset = Color(hex: 0x101218)

    // Specialized Gallery / Viewer / Modal Surfaces
    public static let albumCardSurface = Color(hex: 0x141B26)
    public static let browserChrome = Color(hex: 0x0D131E, opacity: 0.95)
    public static let viewerTopBar = Color(hex: 0x070B12, opacity: 0.80)
    public static let viewerBottomBar = Color(hex: 0x0A0F1C, opacity: 0.92)
    public static let videoControlsBar = Color(hex: 0x0B1220, opacity: 0.85)
    public static let segmentedActive = Color(hex: 0x2C303D)
    public static let segmentedActiveBorder = Color(hex: 0x3E4354)
    public static let secondaryButtonFill = Color(hex: 0x232632)
    public static let secondaryButtonPressed = Color(hex: 0x2F3342)
    public static let secondaryButtonBorder = Color(hex: 0x35394A)

    // Accents
    public static let accentBlue = Color(hex: 0x0A84FF)
    public static let accentBluePressed = Color(hex: 0x0070E0)
    public static let accentGreen = Color(hex: 0x30D158)
    public static let accentGreenPressed = Color(hex: 0x24B44B)
    public static let accentIndigo = Color(hex: 0x5E5CE6)
    public static let accentPurple = Color(hex: 0xBF5AF2)
    public static let accentOrange = Color(hex: 0xFF9F0A)
    public static let accentRed = Color(hex: 0xFF453A)
    public static let accentRedPressed = Color(hex: 0xD9382E)
    public static let accentTeal = Color(hex: 0x64D2FF)

    // WeChat & Domain Semantic Accents
    public static let wechatGreen = Color(hex: 0x07C160)
    public static let wechatGreenPressed = Color(hex: 0x059669)
    public static let wechatGreenDark = Color(hex: 0x065F46)
    public static let trashAmberBg = Color(hex: 0x9A3412)
    public static let trashAmberBorder = Color(hex: 0xFB923C)
    public static let speedEmerald = Color(hex: 0x34D399)
    public static let albumBorderBoth = Color(hex: 0x38BDF8)
    public static let albumBorderSearchOnly = Color(hex: 0x10B981)
    public static let albumBorderUploadOnly = Color(hex: 0x6366F1)
    public static let albumBorderInactive = Color(hex: 0x1F2A3C)
    public static let selectionOverlay = Color(hex: 0x0284C7, opacity: 0.33)
    public static let gifBadgeBg = Color(hex: 0x7C3AED, opacity: 0.80)

    // Text Hierarchy
    public static let textPrimary = Color(hex: 0xFFFFFF)
    public static let textSecondary = Color(hex: 0x98989F)
    public static let textMuted = Color(hex: 0x636366)
    public static let textTertiary = Color(hex: 0x636366)
    public static let textSlate = Color(hex: 0x94A3B8)
    public static let textSoftWhite = Color(hex: 0xE5E5EA)

    // Borders & Dividers
    public static let divider = Color(hex: 0x2A2D39)
    public static let border = Color(hex: 0x262936)
    public static let modalBackdrop = Color.black.opacity(0.62)
}

// MARK: - Corner Radius Tokens

public enum PMRadius {
    public static let modalLarge: CGFloat = 22
    public static let modal: CGFloat = 20
    public static let capsule: CGFloat = 18
    public static let card: CGFloat = 16
    public static let album: CGFloat = 14
    public static let nested: CGFloat = 13
    public static let button: CGFloat = 12
    public static let input: CGFloat = 12
    public static let segmentedOuter: CGFloat = 11
    public static let segmentedInner: CGFloat = 8
    public static let badge: CGFloat = 8
    public static let indicator: CGFloat = 1.5
}

// MARK: - Typography Scale

public enum PMFont {
    public static let pageTitle = Font.system(size: 28, weight: .bold)
    public static let galleryTitle = Font.system(size: 26, weight: .bold)
    public static let modalTitle = Font.system(size: 17, weight: .bold)
    public static let modalTitleLarge = Font.system(size: 18, weight: .bold)
    public static let sectionHeader = Font.system(size: 12.5, weight: .bold)
    public static let rowTitle = Font.system(size: 15, weight: .bold)
    public static let rowTitleCompact = Font.system(size: 14.5, weight: .bold)
    public static let childRowTitle = Font.system(size: 13.5, weight: .regular)
    public static let body = Font.system(size: 14, weight: .regular)
    public static let bodyMedium = Font.system(size: 14, weight: .medium)
    public static let button = Font.system(size: 14, weight: .bold)
    public static let buttonCompact = Font.system(size: 13, weight: .bold)
    public static let subtitle = Font.system(size: 12.5, weight: .regular)
    public static let caption = Font.system(size: 11.5, weight: .regular)
    public static let metricValue = Font.system(size: 12.5, weight: .bold)
    public static let metricLabel = Font.system(size: 10.5, weight: .regular)
    public static let badge = Font.system(size: 10.5, weight: .bold)
    public static let micro = Font.system(size: 9.5, weight: .bold)
}

// MARK: - Spacing & Layout Constants

public enum PMSpacing {
    public static let pageHorizontal: CGFloat = 18
    public static let cardPaddingH: CGFloat = 16
    public static let cardPaddingV: CGFloat = 10
    public static let groupedDividerInset: CGFloat = 42
    public static let dockHeight: CGFloat = 60
    public static let dockIndicatorWidth: CGFloat = 24
    public static let dockIndicatorHeight: CGFloat = 3
    public static let modalDefaultWidthRatio: CGFloat = 0.92
}

// MARK: - Motion Curves (1:1 Aligned with Android APPLE_EASE_OUT / APPLE_SPRING)

public enum PMAnimation {
    /// Signature Cupertino ease-out curve: `cubic-bezier(0.22, 1.0, 0.36, 1.0)`.
    public static let appleEaseOut: Animation = .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.23)

    /// Parameterized `APPLE_EASE_OUT` curve for transitions with custom durations.
    public static func appleEaseOut(duration: Double) -> Animation {
        .timingCurve(0.22, 1.0, 0.36, 1.0, duration: duration)
    }

    public static let appleSpring: Animation = .spring(response: 0.28, dampingFraction: 0.72, blendDuration: 0)
    public static let pressDown: Animation = .easeOut(duration: 0.085)
    public static let pressRelease: Animation = .spring(response: 0.24, dampingFraction: 0.68, blendDuration: 0)
    public static let dockHide: Animation = .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.19)
    public static let dockShow: Animation = .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.20)
    public static let sectionExpand: Animation = .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.20)
    public static let sectionCollapse: Animation = .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.14)
    public static let tabSwitch: Animation = .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.18)
    public static let viewerChromeFade: Animation = .easeInOut(duration: 0.16)
}

// MARK: - Taptic Feedback Utility

@MainActor
public enum PMHaptics {
    private static let lightGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let notificationGenerator = UINotificationFeedbackGenerator()

    public static func light() {
        lightGenerator.impactOccurred()
    }

    public static func medium() {
        mediumGenerator.impactOccurred()
    }

    public static func selection() {
        selectionGenerator.selectionChanged()
    }

    public static func success() {
        notificationGenerator.notificationOccurred(.success)
    }

    public static func warning() {
        notificationGenerator.notificationOccurred(.warning)
    }

    public static func error() {
        notificationGenerator.notificationOccurred(.error)
    }
}
