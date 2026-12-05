// Theme — shared visual constants and modifiers for native sumire UI.

import SwiftUI

// MARK: - Colors

extension Color {
    /// Primary accent color (system blue, respects appearance).
    static let sumireAccent = Color.accentColor

    /// Secondary grouped background.
    static let sumireSecondaryGrouped = Color(NSColor.windowBackgroundColor)

    /// Tertiary grouped background.
    static let sumireTertiaryGrouped = Color(NSColor.controlBackgroundColor)

    /// Subtle border.
    static let sumireBorder = Color(NSColor.separatorColor)

    /// Destructive red.
    static let sumireDestructive = Color(NSColor.systemRed)
}

// MARK: - Spacing

enum SumireSpacing {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

// MARK: - Corner Radius

enum SumireRadius {
    static let sm: CGFloat = 4
    static let md: CGFloat = 8
    static let lg: CGFloat = 12
    static let xl: CGFloat = 16
    static let pill: CGFloat = 999
}

// MARK: - View Modifiers

extension View {
    /// Apply the standard sumire theming: background, font, etc.
    func sumireThemed() -> some View {
        self
            .font(.system(size: 13))
            .background(Color.sumireSecondaryGrouped)
    }

    /// Card-style container with subtle border and shadow.
    func sumireCard() -> some View {
        self
            .padding(SumireSpacing.md)
            .background(Color.sumireTertiaryGrouped)
            .clipShape(RoundedRectangle(cornerRadius: SumireRadius.md))
            .overlay(
                RoundedRectangle(cornerRadius: SumireRadius.md)
                    .stroke(Color.sumireBorder, lineWidth: 0.5)
            )
    }

    /// Section header style.
    func sumireSectionHeader() -> some View {
        self
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .tracking(0.5)
    }

    /// Monospaced label for technical values.
    func sumireMonospaced() -> some View {
        self.font(.system(.body, design: .monospaced))
    }

    /// Status pill (colored background, rounded).
    func sumireStatusPill(color: Color) -> some View {
        self
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - Standard Controls

struct SumireButtonStyle: ButtonStyle {
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: prominent ? .semibold : .regular))
            .padding(.horizontal, prominent ? 16 : 12)
            .padding(.vertical, prominent ? 8 : 6)
            .background(prominent ? Color.sumireAccent : Color.sumireTertiaryGrouped)
            .foregroundStyle(prominent ? .white : .primary)
            .clipShape(RoundedRectangle(cornerRadius: SumireRadius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: SumireRadius.sm)
                    .stroke(prominent ? Color.clear : Color.sumireBorder, lineWidth: 0.5)
            )
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct SumireTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.sumireTertiaryGrouped)
            .clipShape(RoundedRectangle(cornerRadius: SumireRadius.sm))
            .overlay(
                RoundedRectangle(cornerRadius: SumireRadius.sm)
                    .stroke(Color.sumireBorder, lineWidth: 0.5)
            )
    }
}

// MARK: - Standard Layout

struct SumireFormSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SumireSpacing.sm) {
            Text(title).sumireSectionHeader()
            content
        }
    }
}

struct SumireLabeledContent<Content: View>: View {
    let label: String
    let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: SumireSpacing.md)
            content
        }
    }
}

// MARK: - Empty State

struct SumireEmptyState: View {
    let systemImage: String
    let title: String
    let description: String?

    init(systemImage: String, title: String, description: String? = nil) {
        self.systemImage = systemImage
        self.title = title
        self.description = description
    }

    var body: some View {
        VStack(spacing: SumireSpacing.md) {
            Image(systemName: systemImage)
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
            if let description {
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(SumireSpacing.xxl)
    }
}

// MARK: - Divider

struct SumireDivider: View {
    var body: some View {
        Divider()
            .background(Color.sumireBorder)
    }
}
