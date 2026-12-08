import Foundation

/// The silence settings last chosen in any project, used as the starting point for projects without their own.
struct SilenceSettingsPreference {
    static let key = "editor.silence.lastSettings"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var settings: SilenceRemovalSettings {
        guard let data = defaults.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode(SilenceRemovalSettings.self, from: data),
              stored.intensity > 0
        else { return .standard }
        return stored.sanitized
    }

    func remember(_ settings: SilenceRemovalSettings) {
        guard settings.intensity > 0, let data = try? JSONEncoder().encode(settings.sanitized) else { return }
        defaults.set(data, forKey: Self.key)
    }
}
