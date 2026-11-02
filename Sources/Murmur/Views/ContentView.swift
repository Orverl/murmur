import SwiftUI

struct ContentView: View {
    @Environment(Library.self) private var library
    @State private var dropTargeted = false
    @AppStorage("onboarded") private var onboarded = false
    @AppStorage(Keys.accent) private var accent = AccentChoice.violet.rawValue

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 380)
        } detail: {
            if library.showRecorder {
                RecorderView()
            } else if library.showDownloader {
                DownloaderView()
            } else if let id = library.selectedID, library.transcript(id) != nil {
                TranscriptView(id: id)
                    .id(id)
            } else {
                NewTranscriptionView()
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { Library.shared.add([url]) } }
                }
            }
            return !providers.isEmpty
        }
        .overlay {
            if dropTargeted {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                        .padding(24)
                    VStack(spacing: 14) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(Theme.accent)
                        Text("Отпустите, чтобы расшифровать")
                            .font(.title2.weight(.semibold))
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        .tint(Theme.accent)
        .id(accent)          // the accent is read as a plain value, so rebuild the tree when it changes
        .sheet(isPresented: Binding(get: { !onboarded }, set: { if !$0 { onboarded = true } })) {
            OnboardingView { onboarded = true }
        }
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    enum Filter: String, CaseIterable {
        case all, favorite, call, video, audio
        var title: String {
            switch self {
            case .all: "Все"
            case .favorite: "Избранное"
            case .call: "Созвоны"
            case .video: "Видео"
            case .audio: "Аудио"
            }
        }
        var icon: String {
            switch self {
            case .all: "tray.full"
            case .favorite: "star"
            case .call: Transcript.Kind.call.icon
            case .video: Transcript.Kind.video.icon
            case .audio: Transcript.Kind.audio.icon
            }
        }
    }

    @Environment(Library.self) private var library
    @State private var search = ""
    @AppStorage("sidebar.filter") private var filter: Filter = .all
    @State private var recorder = CallRecorder.shared
    @State private var downloads = DownloadStore.shared

    private var filtered: [Transcript] {
        library.transcripts.filter { t in
            switch filter {
            case .all: true
            case .favorite: t.isFavorite
            case .call: t.kind == .call
            case .video: t.kind == .video
            case .audio: t.kind == .audio
            }
        }.filter { t in
            search.isEmpty || t.title.localizedCaseInsensitiveContains(search) || t.plainText.localizedCaseInsensitiveContains(search)
        }
    }

    /// Smart date groups, like Notes: in progress, favourites, today, yesterday, this week, earlier.
    private var groups: [(title: String, items: [Transcript])] {
        let cal = Calendar.current
        let items = filtered
        let active = items.filter { $0.status.isActive }
        let rest = items.filter { !$0.status.isActive }
        let fav = filter == .all ? rest.filter(\.isFavorite) : []
        let plain = rest.filter { filter != .all || !$0.isFavorite }
        let weekAgo = cal.date(byAdding: .day, value: -7, to: .now) ?? .now
        return [
            ("В работе", active),
            ("Избранное", fav),
            ("Сегодня", plain.filter { cal.isDateInToday($0.createdAt) }),
            ("Вчера", plain.filter { cal.isDateInYesterday($0.createdAt) }),
            ("На этой неделе", plain.filter { !cal.isDateInToday($0.createdAt) && !cal.isDateInYesterday($0.createdAt) && $0.createdAt > weekAgo }),
            ("Раньше", plain.filter { $0.createdAt <= weekAgo }),
        ].filter { !$0.1.isEmpty }
    }

    var body: some View {
        @Bindable var library = library

        List(selection: $library.selectedID) {
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.items) { row($0) }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $search, placement: .sidebar, prompt: "Поиск по всем записям")
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: Theme.Space.s) {
                AddMenu()
                if recorder.state == .recording {
                    Button { library.selectedID = nil; library.showRecorder = true } label: {
                        HStack(spacing: 8) {
                            Circle().fill(.red).frame(width: 8, height: 8)
                            Text("Идёт запись").font(.callout.weight(.medium))
                            Spacer()
                            Text(Format.time(recorder.elapsed)).font(.callout.monospacedDigit())
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.small).fill(.red.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
                filterBar
            }
            .padding(.horizontal, Theme.Space.m)
            .padding(.top, Theme.Space.xs)
            .padding(.bottom, Theme.Space.s)
        }
        .overlay {
            if groups.isEmpty {
                ContentUnavailableView(search.isEmpty ? (filter == .all ? "Пока пусто" : "Ничего нет") : "Не найдено",
                                       systemImage: search.isEmpty ? filter.icon : "magnifyingglass",
                                       description: Text(search.isEmpty ? "Добавьте файл, ссылку или запишите созвон" : "Попробуйте другой запрос"))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: Theme.Space.s) {
                footerButton("Запись", icon: "record.circle", active: library.showRecorder,
                             badge: recorder.state == .recording ? "●" : nil, tint: .red) {
                    library.selectedID = nil; library.showRecorder = true
                }
                footerButton("Загрузки", icon: "arrow.down.circle", active: library.showDownloader,
                             badge: downloads.activeCount > 0 ? "\(downloads.activeCount)" : nil, tint: Theme.accent) {
                    library.selectedID = nil; library.showDownloader = true
                }
                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.body.weight(.medium))
                        .frame(width: 36, height: 34)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous).fill(.quaternary.opacity(0.5)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Настройки  ⌘,")
            }
            .padding(Theme.Space.m)
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Filter.allCases, id: \.self) { f in
                    Button { withAnimation(.snappy) { filter = f } } label: {
                        HStack(spacing: 4) {
                            Image(systemName: filter == f && f == .favorite ? "star.fill" : f.icon)
                            if filter == f || f == .all { Text(f.title) }
                        }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Capsule().fill(filter == f ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary.opacity(0.6))))
                            .foregroundStyle(filter == f ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .help(f.title)
                }
            }
        }
    }

    private func footerButton(_ title: String, icon: String, active: Bool, badge: String?, tint: Color,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(active ? .white : tint)
                Text(title).font(.callout.weight(.medium))
                if let badge {
                    Text(badge).font(.caption2.weight(.bold)).foregroundStyle(active ? .white : tint)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(active ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                .fill(active ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.quaternary.opacity(0.5))))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func row(_ t: Transcript) -> some View {
        TranscriptRow(t: t)
            .tag(t.id)
            .contextMenu {
                Button(t.isFavorite ? "Убрать из избранного" : "В избранное", systemImage: t.isFavorite ? "star.slash" : "star") {
                    library.toggleFavorite(t.id)
                }
                Button("Показать в Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([t.sourceURL])
                }
                .disabled(!t.sourceExists)
                if t.status == .done {
                    Menu("Экспорт") {
                        ForEach(ExportFormat.allCases) { f in
                            Button(f.title) { Exporter.save(t, as: f) }
                        }
                    }
                    Button("Скопировать текст", systemImage: "doc.on.doc") { Exporter.copy(t.dialogText) }
                }
                if t.status.isActive {
                    Button("Отменить", systemImage: "stop.circle") { library.cancel(t.id) }
                }
                Divider()
                Button("Удалить", systemImage: "trash", role: .destructive) { library.delete(t.id) }
            }
    }
}

/// The single entry point for new material: a file, a link or a call recording.
struct AddMenu: View {
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 6) {
            Button {
                library.selectedID = nil
                library.showDownloader = false
                library.showRecorder = false
            } label: {
                Label("Добавить", systemImage: "plus")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.small + 2, style: .continuous).fill(Theme.accent))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Новая расшифровка")

            Menu {
                Button("Открыть файлы…", systemImage: "doc.badge.plus") { FilePicker.pick { library.add($0) } }
                Button("Скачать по ссылке…", systemImage: "link") { library.selectedID = nil; library.showDownloader = true }
                Button("Записать созвон", systemImage: "record.circle") { library.selectedID = nil; library.showRecorder = true }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.small + 2, style: .continuous).fill(Theme.accent))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Файл, ссылка или запись созвона")
        }
    }
}

struct TranscriptRow: View {
    let t: Transcript

    private var subtitle: String {
        switch t.status {
        case .queued: return "В очереди"
        case .preparing: return "Подготовка звука…"
        case .transcribing: return "Расшифровка · \(Int(t.progress * 100))%"
        case .diarizing: return "Спикеры…"
        case .failed: return "Ошибка"
        case .cancelled: return "Отменено"
        case .done:
            if t.analysisProgress != nil { return "ИИ разбирает…" }
            let time = t.createdAt.formatted(date: .omitted, time: .shortened)
            let date = Calendar.current.isDateInToday(t.createdAt) || Calendar.current.isDateInYesterday(t.createdAt)
                ? time : t.createdAt.formatted(.dateTime.day().month(.abbreviated))
            return t.duration.map { "\(date) · \(Format.time($0))" } ?? date
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            KindTile(kind: t.kind)
                .opacity(t.status == .done ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(t.title).font(.body.weight(.medium)).lineLimit(1)
                    if t.isFavorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow) }
                }
                HStack(spacing: 4) {
                    Text(subtitle)
                    if t.analysis != nil, t.status == .done {
                        Image(systemName: "sparkles").font(.caption2).foregroundStyle(Theme.accent)
                    }
                }
                .font(.caption)
                .foregroundStyle(t.status == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            switch t.status {
            case .transcribing:
                ProgressRing(progress: t.progress).frame(width: 16, height: 16)
            case .preparing, .diarizing:
                ProgressView().controlSize(.mini)
            case .queued:
                Image(systemName: "clock").foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            default:
                if t.analysisProgress != nil { ProgressView().controlSize(.mini) }
            }
        }
        .padding(.vertical, 3)
    }
}
