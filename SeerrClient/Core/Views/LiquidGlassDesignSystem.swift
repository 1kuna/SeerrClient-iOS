// LiquidGlassDesignSystem.swift
// SeerrClient
//
// Native iOS 26 Liquid Glass design system helpers (`GlassEffectContainer`,
// `.glassEffect(_:in:)`, `.buttonStyle(.glass)` / `.glassProminent`, and
// `.tabBarMinimizeBehavior(.onScrollDown)`) with clean material fallbacks
// for iOS 17–18 and fluid adaptability for iPhone Duo (5.4" outer <-> 7.6" inner).

import SwiftUI

// MARK: - AdaptiveGlassGroup

/// Wraps adjacent glass elements inside `GlassEffectContainer` on iOS 26+
/// so sibling glass capsules/cards refract and morph cohesively.
struct AdaptiveGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

// MARK: - Liquid Glass View Modifiers

extension View {

    /// Applies a native iOS 26 Liquid Glass rounded-rect surface (`.rect(cornerRadius:)`),
    /// falling back to a refined `.ultraThinMaterial` card on iOS 17–18.
    @ViewBuilder
    func liquidGlassCard(
        cornerRadius: CGFloat = 20,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self.glassEffect(baseGlass, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder((tint ?? Color.primary).opacity(tint == nil ? 0.08 : 0.24), lineWidth: 1)
                )
        }
    }

    /// Applies a native iOS 26 Liquid Glass capsule surface (`.capsule`),
    /// ideal for filter chips, resolution pills, status badges, and floating controls.
    @ViewBuilder
    func liquidGlassPill(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = {
                var glass = Glass.regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            self.glassEffect(baseGlass, in: .capsule)
        } else {
            self
                .background {
                    if let tint {
                        Capsule().fill(tint.opacity(0.22))
                            .overlay(Capsule().strokeBorder(tint.opacity(0.45), lineWidth: 1))
                    } else {
                        Capsule().fill(.ultraThinMaterial)
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                    }
                }
        }
    }

    /// Applies native iOS 26 `.glassProminent` button style with graceful fallback.
    @ViewBuilder
    func liquidGlassProminentButton(tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.buttonStyle(.glassProminent).tint(tint)
            } else {
                self.buttonStyle(.glassProminent)
            }
        } else {
            if let tint {
                self.buttonStyle(.borderedProminent).tint(tint)
            } else {
                self.buttonStyle(.borderedProminent)
            }
        }
    }

    /// Applies native iOS 26 `.glass` button style with graceful fallback.
    @ViewBuilder
    func liquidGlassSecondaryButton(tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.buttonStyle(.glass).tint(tint)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if let tint {
                self.buttonStyle(.bordered).tint(tint)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }

    /// Configures adaptive iPhone Duo & iOS 26 Liquid Glass TabView behavior:
    /// floating sidebar-adaptable tab bar that minimizes smoothly on scroll.
    @ViewBuilder
    func liquidGlassAdaptiveTabChrome() -> some View {
        if #available(iOS 26.0, *) {
            self
                .tabViewStyle(.sidebarAdaptable)
                .tabBarMinimizeBehavior(.onScrollDown)
        } else if #available(iOS 18.0, *) {
            self.tabViewStyle(.sidebarAdaptable)
        } else {
            self
        }
    }
}
