import SwiftUI
import Foundation
import Combine

enum ClockStyle: String, Codable, CaseIterable, Identifiable {
    case classic, rounded, monospaced, outline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .classic: return "Классика"
        case .rounded: return "Мягкий"
        case .monospaced: return "Моно"
        case .outline: return "Тонкий"
        }
    }
    var nativeValue: Int {
        switch self {
        case .classic: return 0
        case .rounded: return 1
        case .monospaced: return 2
        case .outline: return 3
        }
    }
}

enum GlowColor: String, Codable, CaseIterable, Identifiable {
    case white, violet, blue, mint, amber
    var id: String { rawValue }
    var title: String {
        switch self {
        case .white: return "Белый"
        case .violet: return "Фиолетовый"
        case .blue: return "Синий"
        case .mint: return "Мятный"
        case .amber: return "Янтарный"
        }
    }
    var nativeValue: Int {
        switch self {
        case .white: return 0
        case .violet: return 1
        case .blue: return 2
        case .mint: return 3
        case .amber: return 4
        }
    }
}

struct TweakSettings: Codable, Equatable {
    var clockEnabled = false
    var clockStyle: ClockStyle = .rounded
    var clock24Hour = true
    var clockColor: GlowColor = .white
    var glowEnabled = false
    var glowColor: GlowColor = .violet
    var glowStrength = 0.65
    var glowAnimated = true
    var gravityEnabled = false
    var gravityStrength = 0.7
    var bounce = 0.35
    var tiltEnabled = true

    func validated() -> Self {
        var copy = self
        func clamp(_ value: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : 0.5
        }
        copy.glowStrength = clamp(glowStrength)
        copy.gravityStrength = clamp(gravityStrength)
        copy.bounce = clamp(bounce)
        return copy
    }
}

struct SavedProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var settings: TweakSettings
}

struct ProfileArchive: Codable {
    var version = 1
    var settings = TweakSettings()
    var profiles: [SavedProfile] = []
    var applied: TweakSettings? = nil
}

@MainActor
final class StudioStore: ObservableObject {
    @Published var settings: TweakSettings {
        didSet { persist() }
    }
    @Published private(set) var profiles: [SavedProfile] {
        didSet { persist() }
    }
    @Published private(set) var applied: TweakSettings? {
        didSet { persist() }
    }
    @Published var notice: String?
    @Published private(set) var isApplying = false
    @Published private(set) var isRestoring = false
    @Published private(set) var lastStatus: String?
    @Published private(set) var lastError: String?
    @Published private(set) var logs: [String] = []
    private let defaults: UserDefaults
    private let key = "nacre.archive.v1"
    private let engine = NacreEngine.shared()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: key),
           let archive = try? JSONDecoder().decode(ProfileArchive.self, from: data),
           archive.version == 1 {
            settings = archive.settings.validated()
            retainedProfiles = archive.profiles.map {
                var profile = $0
                profile.settings = profile.settings.validated()
                return profile
            }
        } else {
            settings = TweakSettings()
            retainedProfiles = []
        }
        profiles = retainedProfiles
        // In-memory SpringBoard changes never survive an app relaunch or a
        // reboot, so an old archive must not claim that they are still active.
        applied = nil
        engine.setLogHandler { [weak self] line in
            Task { @MainActor [weak self] in
                self?.appendLog(line)
            }
        }
    }

    private var retainedProfiles: [SavedProfile]

    private func appendLog(_ line: String) {
        logs.append(line)
        if logs.count > 240 {
            logs.removeFirst(logs.count - 240)
        }
    }

    private func persist() {
        let archive = ProfileArchive(settings: settings.validated(), profiles: profiles, applied: applied)
        do {
            defaults.set(try JSONEncoder().encode(archive), forKey: key)
        } catch {
            notice = "Не удалось сохранить настройки: \(error.localizedDescription)"
        }
    }

    var isBusy: Bool { isApplying || isRestoring }
    var deviceSupported: Bool { engine.isSupported }
    var deviceSummary: String { engine.deviceSummary }
    var kernelReady: Bool { engine.kernelReady }

    private func makeConfiguration(from settings: TweakSettings) -> NacreConfiguration {
        let value = settings.validated()
        let configuration = NacreConfiguration()
        configuration.clockEnabled = value.clockEnabled
        configuration.clockStyle = value.clockStyle.nativeValue
        configuration.clock24Hour = value.clock24Hour
        configuration.clockColor = value.clockColor.nativeValue
        configuration.glowEnabled = value.glowEnabled
        configuration.glowColor = value.glowColor.nativeValue
        configuration.glowStrength = value.glowStrength
        configuration.glowAnimated = value.glowAnimated
        configuration.gravityEnabled = value.gravityEnabled
        configuration.gravityStrength = value.gravityStrength
        configuration.bounce = value.bounce
        configuration.tiltEnabled = value.tiltEnabled
        return configuration
    }

    func applyToSystem() {
        guard !isBusy else { return }
        let configuration = makeConfiguration(from: settings)
        let value = settings.validated()
        isApplying = true
        lastError = nil
        lastStatus = "Подготовка KRW и RemoteCall…"
        logs.removeAll(keepingCapacity: true)
        engine.apply(configuration) { [weak self] success, message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isApplying = false
                if success {
                    self.applied = value
                    self.lastStatus = message ?? "Набор применён."
                    self.notice = message ?? "Набор применён к SpringBoard."
                } else {
                    self.lastStatus = "Применение не завершено."
                    self.lastError = message ?? "Неизвестная ошибка."
                    self.notice = message ?? "Не удалось применить набор."
                }
            }
        }
    }

    func restoreAll() {
        guard !isBusy else { return }
        isRestoring = true
        lastError = nil
        lastStatus = "Восстановление эффектов…"
        logs.removeAll(keepingCapacity: true)
        engine.restoreAll { [weak self] success, message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isRestoring = false
                if success {
                    self.applied = nil
                    self.lastStatus = message ?? "Все эффекты восстановлены."
                    self.notice = message ?? "Все эффекты восстановлены."
                } else {
                    self.lastStatus = "Восстановление не завершено."
                    self.lastError = message ?? "Неизвестная ошибка."
                    self.notice = message ?? "Не удалось восстановить эффекты."
                }
            }
        }
    }

    /// Возвращает в редактор настройки последнего применённого набора.
    func restoreApplied() {
        guard let applied else { return }
        settings = applied
        notice = "Настройки последнего применённого набора возвращены в редактор."
    }

    func saveProfile(name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !clean.isEmpty else { return }
        profiles.append(SavedProfile(name: clean, settings: settings.validated()))
    }

    func restore(_ profile: SavedProfile) {
        settings = profile.settings.validated()
        notice = "Профиль «\(profile.name)» восстановлен в Nacre."
    }

    func removeProfiles(at offsets: IndexSet) {
        profiles.remove(atOffsets: offsets)
    }

    func importArchive(_ data: Data) throws {
        guard data.count <= 1_048_576 else { throw ArchiveError.tooLarge }
        let archive = try JSONDecoder().decode(ProfileArchive.self, from: data)
        guard archive.version == 1, archive.profiles.count <= 100 else {
            throw ArchiveError.unsupported
        }
        let cleaned = archive.profiles.map { profile in
            SavedProfile(id: UUID(),
                         name: String(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)),
                         settings: profile.settings.validated())
        }.filter { !$0.name.isEmpty }
        profiles = cleaned
        applied = nil
        settings = archive.settings.validated()
        notice = "Профили импортированы."
    }

    func exportArchive() throws -> Data {
        try JSONEncoder().encode(ProfileArchive(settings: settings, profiles: profiles, applied: applied))
    }

    func reset() {
        settings = TweakSettings()
        notice = "Настройки сброшены."
    }
}

enum ArchiveError: LocalizedError {
    case tooLarge, unsupported
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "Файл превышает 1 МБ."
        case .unsupported: return "Версия или размер списка профилей не поддерживается."
        }
    }
}
