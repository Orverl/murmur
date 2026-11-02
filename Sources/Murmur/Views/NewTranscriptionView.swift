import SwiftUI

struct NewTranscriptionView: View {
    @Environment(Library.self) private var library
    @Environment(ModelManager.self) private var models
    @Environment(\.openSettings) private var openSettings

    @AppStorage(Keys.modelID) private var modelID = ModelCatalog.defaultID
    @AppStorage(Keys.language) private var language = "auto"
    @AppStorage(Keys.translate) private var translate = false
    @AppStorage(Keys.highAccuracy) private var highAccuracy = false
    @AppStorage(Keys.diarize) private var diarize = true
    @AppStorage(Keys.speakerCount) private var speakerCount = 0

    @State private var hovering = false
    @AppStorage("new.showOptions") private var showOptions = false

    private var selectedModel: WhisperModel? { ModelCatalog.model(modelID) }
    private var modelReady: Bool { models.path(for: modelID) != nil }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 6) {
                    Text("Новая расшифровка")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("Всё распознаётся локально на вашем Маке — файлы никуда не отправляются")
                        .foregroundStyle(.secondary)
                }
                dropCard
                HStack(spacing: Theme.Space.m) {
                    sourceCard("Скачать по ссылке", "YouTube, VK, Rutube и 1000+ сайтов", icon: "link", tint: Theme.kindColor(.video)) {
                        library.showDownloader = true
                    }
                    sourceCard("Записать созвон", "Zoom, Telegram, Meet, FaceTime", icon: "record.circle", tint: Theme.kindColor(.call)) {
                        library.showRecorder = true
                    }
                }
                if !modelReady { missingModelBanner }
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    Button { withAnimation(.snappy) { showOptions.toggle() } } label: {
                        HStack {
                            Image(systemName: "chevron.right").rotationEffect(.degrees(showOptions ? 90 : 0))
                            Text("Настройки распознавания").font(.callout.weight(.medium))
                            Text(optionsSummary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if showOptions { options }
                }
            }
            .frame(maxWidth: 680)
            .padding(40)
            .frame(maxWidth: .infinity, minHeight: 560)
        }
        .navigationTitle("")
    }

    private var dropCard: some View {
        Button { FilePicker.pick { library.add($0) } } label: {
            VStack(spacing: 18) {
                ZStack {
                    Circle()
                        .fill(Theme.accent.opacity(hovering ? 0.2 : 0.13))
                        .frame(width: 84, height: 84)
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .symbolEffect(.bounce, value: hovering)
                }
                VStack(spacing: 6) {
                    Text("Перетащите аудио или видео")
                        .font(.title2.weight(.semibold))
                    Text("или нажмите, чтобы выбрать файлы")
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    ForEach(["MP3", "M4A", "WAV", "MP4", "MOV", "OGG", "FLAC"], id: \.self) { ext in
                        Text(ext)
                            .font(.caption.weight(.semibold).monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(.quaternary.opacity(0.7)))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 48)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.background.secondary)
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(hovering ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(0.15)),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [8, 6]))
            }
            .contentShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.2), value: hovering)
    }

    private func sourceCard(_ title: String, _ subtitle: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: icon).font(.title3).foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.14)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .card(padding: Theme.Space.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var optionsSummary: String {
        var parts = [selectedModel?.name ?? modelID, Languages.name(language) == "Определять автоматически" ? "язык авто" : Languages.name(language)]
        if diarize { parts.append("спикеры") }
        if translate { parts.append("перевод на англ.") }
        return "· " + parts.joined(separator: " · ")
    }

    private var options: some View {
        VStack(spacing: 0) {
            optionRow(icon: "cpu", title: "Модель") {
                Picker("", selection: $modelID) {
                    ForEach(ModelCatalog.all) { m in
                        Text(models.path(for: m.id) != nil ? m.name : "\(m.name) — не скачана").tag(m.id)
                    }
                }
                .labelsHidden()
                .frame(width: 260)
            }
            Divider().padding(.leading, 44)
            optionRow(icon: "globe", title: "Язык речи") {
                Picker("", selection: $language) {
                    ForEach(Languages.all, id: \.code) { Text($0.name).tag($0.code) }
                }
                .labelsHidden()
                .frame(width: 260)
            }
            Divider().padding(.leading, 44)
            optionRow(icon: "person.2.wave.2", title: "Разделять по спикерам", subtitle: "Определяет, кто что сказал") {
                HStack(spacing: 10) {
                    if diarize {
                        Picker("", selection: $speakerCount) {
                            Text("Сколько людей — авто").tag(0)
                            ForEach(2...8, id: \.self) { Text("\($0) человека").tag($0) }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }
                    Toggle("", isOn: $diarize).labelsHidden().toggleStyle(.switch)
                }
            }
            Divider().padding(.leading, 44)
            optionRow(icon: "character.bubble", title: "Перевести на английский") {
                Toggle("", isOn: $translate).labelsHidden().toggleStyle(.switch)
            }
            Divider().padding(.leading, 44)
            optionRow(icon: "scope", title: "Повышенная точность", subtitle: "Медленнее примерно в 2 раза") {
                Toggle("", isOn: $highAccuracy).labelsHidden().toggleStyle(.switch)
            }
        }
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background.secondary))
    }

    private func optionRow<Control: View>(icon: String, title: String, subtitle: String? = nil,
                                          @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 20)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var missingModelBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2)
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Модель «\(selectedModel?.name ?? modelID)» ещё не скачана")
                    .font(.headline)
                if let p = models.downloads[modelID] {
                    ProgressView(value: p).tint(Theme.accent)
                } else {
                    Text("Размер \(selectedModel?.sizeText ?? "—"), скачивается один раз")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if models.downloads[modelID] == nil, let m = selectedModel {
                Button("Скачать") { models.download(m) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.accent.opacity(0.1)))
    }
}
