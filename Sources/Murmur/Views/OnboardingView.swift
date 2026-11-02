import SwiftUI

/// First launch: what the app does, the speech model (picked for this Mac), and optional local AI.
struct OnboardingView: View {
    let onFinish: () -> Void

    @Environment(ModelManager.self) private var models
    @AppStorage(Keys.modelID) private var modelID = ModelCatalog.defaultID
    @State private var step = 0
    @State private var ai = AIEngine.shared

    /// Large models need memory: 16 GB+ gets the full Turbo, smaller Macs the compressed one.
    private var recommended: WhisperModel {
        let gb = ProcessInfo.processInfo.physicalMemory / 1_073_741_824
        return ModelCatalog.model(gb >= 16 ? "large-v3-turbo" : "large-v3-turbo-q5")!
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: speechModel
                default: aiStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(36)

            Divider()
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<3) { i in
                        Capsule().fill(i == step ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary))
                            .frame(width: i == step ? 20 : 8, height: 8)
                    }
                }
                Spacer()
                if step > 0 { Button("Назад") { withAnimation { step -= 1 } } }
                Button(step == 2 ? "Начать" : "Дальше") {
                    if step == 2 { onFinish() } else { withAnimation { step += 1 } }
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 620, height: 520)
        .onAppear { if models.path(for: modelID) == nil, models.path(for: recommended.id) != nil { modelID = recommended.id } }
    }

    private var welcome: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            VStack(spacing: 6) {
                Text("Добро пожаловать в Murmur").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Бесплатно, открытый код, всё работает на вашем Маке").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 14) {
                feature("text.bubble", "Расшифровка аудио и видео", "Быстрее реального времени, 100 языков, спикеры")
                feature("record.circle", "Запись созвонов", "Zoom, Telegram, Meet — ваш голос и собеседники отдельно")
                feature("sparkles", "Локальный ИИ", "Сводки, главы, задачи, чат с записью, перевод")
                feature("film.stack", "Клипы для Shorts и Reels", "Лучшие моменты, субтитры и слежение за говорящим")
            }
            .frame(maxWidth: 440)
        }
    }

    private func feature(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var speechModel: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform").font(.system(size: 44)).foregroundStyle(Theme.accent)
            Text("Модель распознавания речи").font(.title2.weight(.bold))
            Text("Скачивается один раз и работает без интернета. Мы подобрали лучшую для вашего Мака.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            let m = ModelCatalog.model(modelID) ?? recommended
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(m.name).font(.headline)
                        if m.id == recommended.id { Text("Рекомендуется").font(.caption.weight(.semibold)).foregroundStyle(Theme.accent) }
                    }
                    Text("\(m.sizeText) · \(m.note)").font(.callout).foregroundStyle(.secondary)
                    if let p = models.downloads[m.id] { ProgressView(value: p).tint(Theme.accent) }
                }
                Spacer()
                if models.path(for: m.id) != nil {
                    Label("Готово", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                } else if models.downloads[m.id] == nil {
                    Button("Скачать") { models.download(m) }.buttonStyle(.borderedProminent).tint(Theme.accent)
                }
            }
            .card()
            .frame(maxWidth: 460)
            Picker("Другая модель", selection: $modelID) {
                ForEach(ModelCatalog.all) { Text("\($0.name) · \($0.sizeText)").tag($0.id) }
            }
            .frame(maxWidth: 320)
        }
    }

    private var aiStep: some View {
        VStack(spacing: 18) {
            Image(systemName: "sparkles").font(.system(size: 44)).foregroundStyle(Theme.accent)
            Text("Локальный ИИ").font(.title2.weight(.bold))
            Text("Сводки, главы, задачи, чат, перевод и подбор клипов. Работает на вашем Маке, тексты никуда не отправляются. Можно включить позже в настройках.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
            if ai.isReady {
                Label("ИИ готов к работе", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
            } else {
                AISetupCard().frame(maxWidth: 480)
            }
        }
    }
}

/// Menu bar extra: start/stop a call recording and see what's processing, without opening the window.
struct MenuBarContent: View {
    @Environment(Library.self) private var library
    @State private var recorder = CallRecorder.shared

    var body: some View {
        if recorder.state == .recording {
            Button("Остановить запись (\(Format.time(recorder.elapsed)))") { Task { await recorder.stop() } }
        } else {
            Button("Записать созвон") { Task { await recorder.start() } }
                .disabled(recorder.state == .finishing)
        }
        let active = library.transcripts.filter { $0.status.isActive || $0.analysisProgress != nil }
        if !active.isEmpty {
            Divider()
            ForEach(active.prefix(5)) { t in
                Text("\(t.title.prefix(32)) — \(t.status == .done ? "ИИ-разбор" : "\(Int(t.progress * 100))%")")
            }
        }
        Divider()
        Button("Открыть Murmur") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
        Button("Выйти") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
