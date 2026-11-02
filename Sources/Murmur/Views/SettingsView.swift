import SwiftUI

struct SettingsView: View {
    @AppStorage(Keys.accent) private var accent = AccentChoice.violet.rawValue

    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("Основные", systemImage: "gearshape") }
            ModelsSettings()
                .tabItem { Label("Модели", systemImage: "cpu") }
            RecognitionSettings()
                .tabItem { Label("Распознавание", systemImage: "waveform") }
            AssistantSettings()
                .tabItem { Label("ИИ", systemImage: "sparkles") }
            ClipSettings()
                .tabItem { Label("Клипы", systemImage: "film.stack") }
            ShortcutsSettings()
                .tabItem { Label("Клавиши", systemImage: "command") }
            AboutSettings()
                .tabItem { Label("О программе", systemImage: "info.circle") }
        }
        .frame(width: 680, height: 660)
        .tint(Theme.accent)
        .id(accent)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Keys.appearance) private var appearance = AppearanceChoice.system.rawValue
    @AppStorage(Keys.accent) private var accent = AccentChoice.violet.rawValue
    @AppStorage(Keys.textSize) private var textSize = 15.0
    @AppStorage(Keys.openTab) private var openTab = "smart"
    @AppStorage(Keys.followPlayback) private var follow = true
    @AppStorage(Keys.doneSound) private var doneSound = true
    @AppStorage(Keys.doneNotify) private var doneNotify = true
    @AppStorage(Keys.menuBar) private var menuBar = true
    @State private var dataSize = "…"

    var body: some View {
        Form {
            Section("Оформление") {
                Picker("Тема", selection: $appearance) {
                    ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, _ in AppearanceChoice.apply() }
                LabeledContent("Цвет") {
                    HStack(spacing: 10) {
                        ForEach(AccentChoice.allCases) { c in
                            Button { accent = c.rawValue } label: {
                                Circle().fill(c.color).frame(width: 22, height: 22)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: accent == c.rawValue ? 2.5 : 0).padding(1))
                                    .overlay(Circle().strokeBorder(c.color, lineWidth: accent == c.rawValue ? 1.5 : 0).padding(-2))
                            }
                            .buttonStyle(.plain)
                            .help(c.title)
                        }
                    }
                }
                LabeledContent("Размер текста") {
                    HStack {
                        Text("А").font(.caption)
                        Slider(value: $textSize, in: 12...22, step: 1).frame(width: 180)
                        Text("А").font(.title3)
                        Text("\(Int(textSize))").monospacedDigit().foregroundStyle(.secondary).frame(width: 24)
                    }
                }
            }
            Section("Поведение") {
                Picker("Открывать запись на вкладке", selection: $openTab) {
                    Text("Обзор, если есть разбор").tag("smart")
                    Text("Всегда «Обзор»").tag("overview")
                    Text("Всегда «Расшифровка»").tag("transcript")
                }
                Toggle("Прокручивать текст за воспроизведением", isOn: $follow)
                Toggle("Звук, когда расшифровка готова", isOn: $doneSound)
                Toggle("Уведомление, если Murmur в фоне", isOn: $doneNotify)
                Toggle("Иконка в строке меню", isOn: $menuBar)
            }
            Section("Папки") {
                LabeledContent("Данные Murmur") {
                    HStack {
                        Text(dataSize).foregroundStyle(.secondary)
                        Button("Показать") { NSWorkspace.shared.open(AppPaths.root) }
                    }
                }
                LabeledContent("Загрузки") {
                    Button(DownloadStore.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                        NSWorkspace.shared.open(DownloadStore.folder)
                    }
                    .buttonStyle(.link)
                }
                LabeledContent("Клипы") {
                    Button(AppPaths.clips.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
                        NSWorkspace.shared.open(AppPaths.clips)
                    }
                    .buttonStyle(.link)
                }
                Button("Очистить кэш звуковых волн") {
                    try? FileManager.default.removeItem(at: AppPaths.root.appendingPathComponent("Waveforms"))
                    dataSize = Self.size(of: AppPaths.root)
                }
            }
        }
        .formStyle(.grouped)
        .task { dataSize = await Task.detached { Self.size(of: AppPaths.root) }.value }
    }

    nonisolated static func size(of url: URL) -> String {
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])
        var total = 0
        while let f = files?.nextObject() as? URL {
            total += (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        return ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
    }
}

private struct ClipSettings: View {
    @AppStorage("clip.style") private var style: SubtitleStyle = .karaoke
    @AppStorage("clip.position") private var position: SubtitlePosition = .lower
    @AppStorage("clip.zoomStyle") private var zoomStyle: ZoomStyle = .smooth
    @AppStorage("clip.follow") private var follow = true
    @AppStorage("clip.fade") private var fade = true
    @AppStorage("clip.showTitle") private var showTitle = true

    var body: some View {
        Form {
            Section {
                Picker("Субтитры", selection: $style) {
                    ForEach(SubtitleStyle.allCases) { Text($0.title).tag($0) }
                }
                Picker("Положение субтитров", selection: $position) {
                    Text("Внизу").tag(SubtitlePosition.lower)
                    Text("По центру").tag(SubtitlePosition.middle)
                }
                Toggle("Заголовок в первые 3 секунды", isOn: $showTitle)
            } header: { Text("По умолчанию для новых клипов") }
            Section("Камера") {
                Toggle(isOn: $follow) {
                    Text("Следить за говорящим")
                    Text("Ведёт лицо, переключается на того, кто говорит")
                }
                Picker("Приближение", selection: $zoomStyle) {
                    ForEach(ZoomStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Плавное появление и затухание", isOn: $fade)
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShortcutsSettings: View {
    private let items: [(String, String)] = [
        ("Новая расшифровка", "⌘N"), ("Открыть файлы", "⌘O"), ("Скачать по ссылке", "⌘L"),
        ("Записать созвон", "⇧⌘R"), ("Воспроизведение / пауза", "Пробел"), ("Назад / вперёд на 5 с", "⌘← / ⌘→"),
        ("Чат с записью", "⌘J"), ("Клипы", "⇧⌘K"), ("Поиск в тексте", "⌘F"), ("Крупнее / мельче текст", "⌘+ / ⌘−"),
        ("Настройки", "⌘,"),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(items, id: \.0) { item in
                    LabeledContent(item.0) {
                        Text(item.1).font(.system(.body, design: .rounded).weight(.medium))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.6)))
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutSettings: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
            Text("Murmur").font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Версия \(version)").foregroundStyle(.secondary)
            Text("Бесплатное приложение с открытым исходным кодом.\nРасшифровка, созвоны, локальный ИИ и клипы — всё на вашем Маке.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("Сделано на открытых проектах:").font(.caption.weight(.semibold))
                Text("whisper.cpp (MIT) · FluidAudio (Apache 2.0) · yt-dlp (Unlicense) · Ollama (MIT) · модели Whisper (MIT), pyannote, Qwen (Apache 2.0)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 460)
            .card(padding: Theme.Space.m)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ModelsSettings: View {
    @Environment(ModelManager.self) private var models
    @AppStorage(Keys.modelID) private var modelID = ModelCatalog.defaultID

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Модель распознавания речи. Скачивается один раз и работает без интернета.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let e = models.lastError {
                Label(e, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(ModelCatalog.all) { row($0) }
                }
            }
            HStack {
                Spacer()
                Button("Открыть папку моделей") { NSWorkspace.shared.open(AppPaths.models) }
                    .buttonStyle(.link)
            }
        }
        .padding(20)
    }

    private func row(_ m: WhisperModel) -> some View {
        let installed = models.path(for: m.id) != nil
        let selected = modelID == m.id
        return HStack(spacing: 14) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(m.name).font(.headline)
                    Text(m.sizeText).font(.caption).foregroundStyle(.secondary)
                }
                Text(m.note).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) { Text("скорость").font(.caption2).foregroundStyle(.secondary); Meter(value: m.speed, tint: .green) }
                HStack(spacing: 6) { Text("точность").font(.caption2).foregroundStyle(.secondary); Meter(value: m.quality, tint: Theme.accent) }
            }
            Group {
                if let p = models.downloads[m.id] {
                    HStack(spacing: 6) {
                        ProgressView(value: p).frame(width: 70).tint(Theme.accent)
                        Button { models.cancelDownload(m.id) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                    }
                } else if installed {
                    HStack(spacing: 6) {
                        Text("Скачана").font(.caption).foregroundStyle(.green)
                        if models.isDeletable(m.id) {
                            Button { models.delete(m.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .help("Удалить модель")
                        }
                    }
                } else {
                    Button("Скачать") { models.download(m) }
                }
            }
            .frame(width: 110, alignment: .trailing)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? AnyShapeStyle(Theme.accent.opacity(0.08)) : AnyShapeStyle(.background.secondary))
        )
        .contentShape(Rectangle())
        .onTapGesture { modelID = m.id }
    }
}

private struct RecognitionSettings: View {
    @AppStorage(Keys.language) private var language = "auto"
    @AppStorage(Keys.translate) private var translate = false
    @AppStorage(Keys.highAccuracy) private var highAccuracy = false
    @AppStorage(Keys.prompt) private var prompt = ""
    @AppStorage(Keys.diarize) private var diarize = true
    @AppStorage(Keys.speakerCount) private var speakerCount = 0

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $diarize) {
                    Text("Разделять по спикерам")
                    Text("При первом использовании скачается модель (~30 МБ). Работает на Neural Engine.")
                }
                Picker("Количество людей", selection: $speakerCount) {
                    Text("Определять автоматически").tag(0)
                    ForEach(2...8, id: \.self) { Text("\($0)").tag($0) }
                }
                .disabled(!diarize)
            }
            Picker("Язык речи по умолчанию", selection: $language) {
                ForEach(Languages.all, id: \.code) { Text($0.name).tag($0.code) }
            }
            Toggle("Переводить на английский", isOn: $translate)
            Toggle(isOn: $highAccuracy) {
                Text("Повышенная точность")
                Text("Beam search: меньше ошибок, но примерно в 2 раза медленнее")
            }
            Section {
                TextField("Подсказка", text: $prompt, prompt: Text("Имена, термины, названия компаний…"), axis: .vertical)
                    .lineLimit(3...6)
            } header: {
                Text("Словарь")
            } footer: {
                Text("Перечислите слова, которые часто встречаются в ваших записях, — модель будет писать их правильно.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AssistantSettings: View {
    @State private var ai = AIEngine.shared
    @AppStorage(Keys.autoAnalyze) private var autoAnalyze = true
    @State private var model = AIEngine.shared.model

    var body: some View {
        Form {
            Section {
                if !ai.isReady { AISetupCard(compact: true) } else {
                    Label("Локальный ИИ работает · \(ai.model)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Picker("Модель", selection: $model) {
                    ForEach(AIEngine.recommendedModels, id: \.id) { m in
                        Text("\(m.name) · \(m.size) — \(m.note)").tag(m.id)
                    }
                    let others = ai.installedModels.filter { name in !AIEngine.recommendedModels.contains { name.hasPrefix($0.id) } && !name.contains("embed") }
                    if !others.isEmpty {
                        Divider()
                        ForEach(others, id: \.self) { Text($0).tag($0) }
                    }
                }
                .onChange(of: model) { _, m in ai.model = m }
                Toggle(isOn: $autoAnalyze) {
                    Text("Разбирать запись автоматически")
                    Text("После расшифровки: сводка, главы, задачи, реклама и моменты для клипов")
                }
            } footer: {
                Text("ИИ работает на вашем Маке через Ollama — тексты никуда не отправляются.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
