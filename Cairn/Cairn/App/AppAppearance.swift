import SwiftUI

/// User-selectable app appearance, persisted via `@AppStorage("appAppearance")`.
/// `system` (the default) follows the iOS setting; light/dark force a scheme.
enum AppAppearance: String, CaseIterable {
    case system
    case light
    case dark

    var displayName: String {
        switch self {
        case .system: return "Sistema"
        case .light: return "Claro"
        case .dark: return "Escuro"
        }
    }

    /// `nil` = follow the system (iOS Settings ▸ Display & Brightness).
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
