import SwiftUI
import UniformTypeIdentifiers
import Darwin

@main
struct NacreApp: App {
    @StateObject private var store = StudioStore()
    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack { CatalogView() }
                    .tabItem { Label("Твики", systemImage: "square.grid.2x2") }
                NavigationStack { ProfilesView() }
                    .tabItem { Label("Профили", systemImage: "person.crop.rectangle.stack") }
                NavigationStack { StatusView() }
                    .tabItem { Label("Статус", systemImage: "info.circle") }
            }
            .environmentObject(store)
            .tint(Color(red: 0.53, green: 0.40, blue: 0.91))
            .alert("Nacre", isPresented: Binding(
                get: { store.notice != nil },
                set: { if !$0 { store.notice = nil } }
            )) {
                Button("ОК", role: .cancel) { store.notice = nil }
            } message: {
                Text(store.notice ?? "")
            }
        }
    }
}

enum TweakKind: String, CaseIterable, Identifiable {
    case clock, island, gravity
    var id: String { rawValue }
    var title: String {
        switch self {
        case .clock: return "Часы"
        case .island: return "Свечение острова"
        case .gravity: return "Gravity"
        }
    }
    var subtitle: String {
        switch self {
        case .clock: return "Шрифт, цвет и формат времени"
        case .island: return "Цвет и пульсация свечения"
        case .gravity: return "Физика значков и наклон"
        }
    }
    var symbol: String {
        switch self {
        case .clock: return "clock"
        case .island: return "circle.hexagongrid"
        case .gravity: return "atom"
        }
    }
    func enabled(in settings: TweakSettings) -> Bool {
        switch self {
        case .clock: return settings.clockEnabled
        case .island: return settings.glowEnabled
        case .gravity: return settings.gravityEnabled
        }
    }
}

struct CatalogView: View {
    @EnvironmentObject private var store: StudioStore
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "sparkle")
                        .font(.title2)
                    Text("Nacre Studio")
                        .font(.system(size: 35, weight: .bold, design: .rounded))
                    Text("Настройте внешний вид и сохраните набор эффектов.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
                .background {
                    LinearGradient(colors: [Color(red: 0.17, green: 0.13, blue: 0.34),
                                             Color(red: 0.42, green: 0.30, blue: 0.68)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .clipShape(RoundedRectangle(cornerRadius: 28))
                VStack(alignment: .leading, spacing: 12) {
                    Text("Применённый набор").font(.headline)
                    Text(store.applied == nil
                         ? "Набор ещё не применён. Сохранённые настройки готовы к применению."
                         : "Набор применён к SpringBoard в этой сессии.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let status = store.lastStatus {
                        Text(status)
                            .font(.footnote)
                            .foregroundStyle(store.lastError == nil ? Color.secondary : Color.red)
                    }
                    HStack {
                        Button {
                            store.applyToSystem()
                        } label: {
                            HStack(spacing: 8) {
                                if store.isApplying { ProgressView().tint(.white) }
                                Text(store.isApplying ? "Применение…" : "Применить")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isBusy || !store.deviceSupported)

                        Button {
                            store.restoreAll()
                        } label: {
                            HStack(spacing: 8) {
                                if store.isRestoring { ProgressView() }
                                Text(store.isRestoring ? "Восстановление…" : "Восстановить всё")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isBusy || !store.deviceSupported)
                    }
                    if !store.deviceSupported {
                        Label("Нужен iPhone15,4 с iOS 27.0.1 (24A446). Текущее устройство: \(store.deviceSummary).",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                Text("Коллекция")
                    .font(.title2.bold())
                ForEach(TweakKind.allCases) { kind in
                    NavigationLink {
                        TweakDetailView(kind: kind)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: kind.symbol)
                                .font(.title2)
                                .frame(width: 50, height: 50)
                                .foregroundStyle(.white)
                                .background(Color(red: 0.38, green: 0.29, blue: 0.69),
                                            in: RoundedRectangle(cornerRadius: 15))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(kind.title).font(.headline).foregroundStyle(.primary)
                                Text(kind.subtitle).font(.subheadline).foregroundStyle(.secondary)
                                Text(kind.enabled(in: store.settings) ? "Включён в профиле" : "Выключен в профиле")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                        }
                        .padding(15)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                }
                Label("Применение выполняется в памяти SpringBoard через KRW и RemoteCall. После перезагрузки нажмите «Применить» ещё раз.",
                      systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Твики")
    }
}

struct TweakDetailView: View {
    let kind: TweakKind
    @EnvironmentObject private var store: StudioStore
    private var enabled: Binding<Bool> {
        switch kind {
        case .clock: return $store.settings.clockEnabled
        case .island: return $store.settings.glowEnabled
        case .gravity: return $store.settings.gravityEnabled
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Предпросмотр").font(.headline)
                switch kind {
                case .clock: ClockPreview(settings: store.settings)
                case .island: IslandPreview(settings: store.settings)
                case .gravity: GravityPreview(settings: store.settings)
                }
                Toggle("Включить в профиле", isOn: enabled)
                Text("Настройки").font(.headline)
                switch kind {
                case .clock:
                    Picker("Стиль", selection: $store.settings.clockStyle) {
                        ForEach(ClockStyle.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Цвет", selection: $store.settings.clockColor) {
                        ForEach(GlowColor.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("24-часовой формат", isOn: $store.settings.clock24Hour)
                case .island:
                    Picker("Цвет", selection: $store.settings.glowColor) {
                        ForEach(GlowColor.allCases) { Text($0.title).tag($0) }
                    }
                    ValueSlider(title: "Яркость", value: $store.settings.glowStrength)
                    Toggle("Пульсация", isOn: $store.settings.glowAnimated)
                case .gravity:
                    ValueSlider(title: "Сила гравитации", value: $store.settings.gravityStrength)
                    ValueSlider(title: "Отскок", value: $store.settings.bounce)
                    Toggle("Учитывать наклон устройства", isOn: $store.settings.tiltEnabled)
                    Text("Перетаскивайте значки в области предпросмотра.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("Изменения сохраняются автоматически.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    var body: some View {
        VStack {
            HStack {
                Text(title)
                Spacer()
                Text(value, format: .percent.precision(.fractionLength(0)))
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: $value, in: 0...1)
                .accessibilityLabel(title)
        }
    }
}

struct ArchiveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        guard data.count <= 1_048_576 else { throw ArchiveError.tooLarge }
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ProfilesView: View {
    @EnvironmentObject private var store: StudioStore
    @State private var name = ""
    @State private var exporting = false
    @State private var importing = false
    @State private var document = ArchiveDocument()
    @State private var pendingImport: Data?
    @State private var confirmImport = false
    @State private var confirmReset = false

    var body: some View {
        List {
            Section("Текущие настройки") {
                TextField("Название профиля", text: $name)
                Button("Сохранить снимок", systemImage: "plus.circle") {
                    store.saveProfile(name: name)
                    name = ""
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Сбросить настройки", role: .destructive) { confirmReset = true }
            }
            Section("Сохранённые профили") {
                if store.profiles.isEmpty {
                    Text("Снимков пока нет.").foregroundStyle(.secondary)
                }
                ForEach(store.profiles) { profile in
                    Button {
                        store.restore(profile)
                    } label: {
                        HStack {
                            Text(profile.name).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "arrow.uturn.backward").foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete(perform: store.removeProfiles)
            }
            Section("Перенос") {
                Button("Экспорт в JSON", systemImage: "square.and.arrow.up") {
                    do {
                        document = ArchiveDocument(data: try store.exportArchive())
                        exporting = true
                    } catch { store.notice = error.localizedDescription }
                }
                Button("Импорт JSON", systemImage: "square.and.arrow.down") { importing = true }
            }
        }
        .navigationTitle("Профили")
        .confirmationDialog("Сбросить текущие настройки?", isPresented: $confirmReset) {
            Button("Сбросить", role: .destructive) { store.reset() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Заменить текущие настройки и сохранённые профили?",
                            isPresented: $confirmImport) {
            Button("Импортировать", role: .destructive) {
                if let data = pendingImport {
                    do { try store.importArchive(data) }
                    catch { store.notice = error.localizedDescription }
                }
                pendingImport = nil
            }
            Button("Отмена", role: .cancel) { pendingImport = nil }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "Nacre-profiles") { result in
            if case .failure(let error) = result { store.notice = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 1_048_576 else { throw ArchiveError.tooLarge }
                let data = try Data(contentsOf: url)
                guard data.count <= 1_048_576 else { throw ArchiveError.tooLarge }
                pendingImport = data
                confirmImport = true
            } catch { store.notice = error.localizedDescription }
        }
    }
}

private func systemValue(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "Неизвестно" }
    var bytes = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "Неизвестно" }
    return String(cString: bytes)
}

private struct ReferenceDevice: Decodable {
    let machine: String
    let build: String
    let osVersion: String
    let sourceStatus: String

    static func load() -> Self? {
        guard let url = Bundle.main.url(forResource: "ReferenceDevice", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

struct StatusView: View {
    @EnvironmentObject private var store: StudioStore
    private let reference = ReferenceDevice.load()
    private let machine = systemValue("hw.machine")
    private let build = systemValue("kern.osversion")
    var body: some View {
        List {
            Section("Устройство") {
                LabeledContent("Модель", value: machine)
                LabeledContent("Сборка", value: build)
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                LabeledContent("Совпадение с профилем",
                               value: reference.map { machine == $0.machine && build == $0.build ? "Да" : "Нет" } ?? "Неизвестно")
            }
            Section("Движок") {
                LabeledContent("Поддержка", value: store.deviceSupported ? "Да" : "Нет")
                LabeledContent("Цель", value: store.deviceSummary)
                LabeledContent("KRW", value: store.kernelReady ? "Готов" : "Не инициализирован")
                LabeledContent("Операция", value: store.isBusy ? "Выполняется…" : "Ожидание")
                if let error = store.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            Section("Базовый профиль") {
                if let reference {
                    LabeledContent("Модель", value: reference.machine)
                    LabeledContent("iOS", value: reference.osVersion)
                    LabeledContent("Сборка", value: reference.build)
                } else {
                    Text("Справочный профиль недоступен.")
                }
                Text("Nacre использует ядро KRW и постоянную сессию RemoteCall из Terminus. Изменения применяются только в памяти SpringBoard.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Журнал") {
                if store.logs.isEmpty {
                    Text("Журнал появится после первой операции.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(store.logs.suffix(40).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
            Section("Восстановление") {
                Text("После перезагрузки устройства или SpringBoard эффекты не активны. Откройте Nacre и нажмите «Применить» на вкладке «Твики», чтобы заново применить сохранённый набор. Кнопка «Восстановить всё» возвращает исходные параметры SpringBoard.")
                    .font(.subheadline)
            }
        }
        .navigationTitle("Статус")
    }
}
