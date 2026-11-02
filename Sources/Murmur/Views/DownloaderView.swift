import SwiftUI

struct DownloaderView: View {
    @Environment(Library.self) private var library
    @State private var store = DownloadStore.shared
    @State private var tools = Tools.shared

    @State private var link = ""
    @State private var info: MediaInfo?
    @State private var loading = false
    @State private var error: String?
    @State private var clipboardLink: String?

    @AppStorage("dl.kind") private var kind: DownloadKind = .video
    @AppStorage("dl.height") private var maxHeight = 0
    @AppStorage("dl.audioFormat") private var audioFormat: AudioFormat = .m4a
    @AppStorage("dl.subtitles") private var subtitles = false
    @AppStorage("dl.transcribe") private var transcribe = false
    @State private var wholePlaylist = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Скачать по ссылке")
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("YouTube, VK Видео, Rutube, TikTok, Instagram, X, SoundCloud и ещё 1000+ сайтов")
                        .foregroundStyle(.secondary)
                }

                if !tools.ytdlpInstalled {
                    installCard
                } else {
                    linkField
                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    }
                    if let info { preview(info) }
                }

                if !store.jobs.isEmpty { downloads }
                footer
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("")
        .onAppear(perform: checkClipboard)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in checkClipboard() }
    }

    // MARK: Install

    private var installCard: some View {
        HStack(spacing: 16) {
            Image(systemName: "arrow.down.app.fill")
                .font(.system(size: 36))
                .foregroundStyle(Theme.gradient)
            VStack(alignment: .leading, spacing: 4) {
                Text("Нужен загрузчик yt-dlp").font(.headline)
                Text("Бесплатный open-source движок, ~35 МБ. Скачивается с официального GitHub и проверяется по контрольной сумме.")
                    .font(.callout).foregroundStyle(.secondary)
                if tools.installing { ProgressView(value: tools.installProgress).tint(Theme.accent) }
                if let e = tools.installError { Text(e).font(.callout).foregroundStyle(.orange) }
            }
            Spacer()
            Button("Установить") { Task { await tools.install() } }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.large)
                .disabled(tools.installing)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.background.secondary))
    }

    // MARK: Link

    private var linkField: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                TextField("Вставьте ссылку на видео, плейлист или трек", text: $link)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onSubmit(lookup)
                if !link.isEmpty {
                    Button { link = ""; info = nil; error = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
                Button(action: lookup) {
                    if loading {
                        ProgressView().controlSize(.small).frame(width: 60)
                    } else {
                        Text("Найти").frame(width: 60)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty || loading)
                .keyboardShortcut(.return, modifiers: [])
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.gradient.opacity(0.35)))

            if let clip = clipboardLink, clip != link {
                Button {
                    link = clip
                    lookup()
                } label: {
                    Label("Вставить из буфера: \(clip)", systemImage: "doc.on.clipboard")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .font(.callout)
                }
                .buttonStyle(.link)
            }
        }
    }

    private func checkClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              s.count < 2000, let url = URL(string: s), url.scheme?.hasPrefix("http") == true else {
            clipboardLink = nil
            return
        }
        clipboardLink = s
    }

    private func lookup() {
        let url = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !loading else { return }
        loading = true
        error = nil
        info = nil
        Task {
            do {
                let found = try await Downloader.info(for: url)
                info = found
                wholePlaylist = found.isPlaylist
                if maxHeight > 0, !found.heights.isEmpty, !found.heights.contains(where: { $0 <= maxHeight }) { maxHeight = 0 }
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    // MARK: Preview

    private func preview(_ info: MediaInfo) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                Thumbnail(url: info.thumbnail, isAudio: info.heights.isEmpty)
                    .frame(width: 220, height: 124)
                VStack(alignment: .leading, spacing: 6) {
                    Text(info.title).font(.title3.weight(.semibold)).lineLimit(3)
                    HStack(spacing: 8) {
                        if let u = info.uploader { Chip(icon: "person.crop.circle", text: u) }
                        if let d = info.duration { Chip(icon: "clock", text: Format.time(d)) }
                        if info.isPlaylist { Chip(icon: "list.bullet.rectangle", text: "Плейлист · \(info.entryCount)", tint: Theme.accent) }
                        if let site = info.site { Chip(icon: "globe", text: site) }
                    }
                    .lineLimit(1)
                }
            }

            VStack(spacing: 0) {
                row(icon: "square.stack", title: "Что скачать") {
                    Picker("", selection: $kind) {
                        Text("Видео").tag(DownloadKind.video)
                        Text("Только звук").tag(DownloadKind.audio)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                Divider().padding(.leading, 44)
                if kind == .video {
                    row(icon: "sparkles.tv", title: "Качество") {
                        Picker("", selection: $maxHeight) {
                            Text("Лучшее").tag(0)
                            ForEach([2160, 1440, 1080, 720, 480, 360].filter { h in info.heights.isEmpty || info.heights.contains { $0 >= h } }, id: \.self) {
                                Text(qualityName($0)).tag($0)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                    }
                } else {
                    row(icon: "music.note", title: "Формат") {
                        Picker("", selection: $audioFormat) {
                            Text("M4A — без потерь качества").tag(AudioFormat.m4a)
                            Text("MP3 — для любых плееров").tag(AudioFormat.mp3)
                        }
                        .labelsHidden()
                        .frame(width: 220)
                        .disabled(Tools.ffmpegURL == nil)
                    }
                }
                Divider().padding(.leading, 44)
                row(icon: "captions.bubble", title: "Скачать субтитры", subtitle: "Русские и английские, если есть") {
                    Toggle("", isOn: $subtitles).labelsHidden().toggleStyle(.switch)
                }
                if info.isPlaylist {
                    Divider().padding(.leading, 44)
                    row(icon: "list.bullet", title: "Весь плейлист", subtitle: "\(info.entryCount) шт.") {
                        Toggle("", isOn: $wholePlaylist).labelsHidden().toggleStyle(.switch)
                    }
                }
                Divider().padding(.leading, 44)
                row(icon: "waveform", title: "Сразу расшифровать", subtitle: "После загрузки отправить в Murmur") {
                    Toggle("", isOn: $transcribe).labelsHidden().toggleStyle(.switch)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.secondary))

            Button {
                store.start(info, options: DownloadOptions(kind: kind, maxHeight: maxHeight, audioFormat: audioFormat,
                                                           subtitles: subtitles, wholePlaylist: wholePlaylist, transcribe: transcribe))
                self.info = nil
                link = ""
            } label: {
                Label(kind == .video ? "Скачать видео" : "Скачать звук", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .controlSize(.extraLarge)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.background.tertiary.opacity(0.5)))
    }

    private func qualityName(_ h: Int) -> String {
        switch h {
        case 2160: "4K (2160p)"
        case 1440: "2K (1440p)"
        case 1080: "Full HD (1080p)"
        case 720: "HD (720p)"
        default: "\(h)p"
        }
    }

    private func row<Control: View>(icon: String, title: String, subtitle: String? = nil,
                                    @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(Theme.accent)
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

    // MARK: Downloads

    private var downloads: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Загрузки").font(.title3.weight(.semibold))
                Spacer()
                if store.jobs.contains(where: { !$0.status.isActive }) {
                    Button("Очистить завершённые") { store.clearFinished() }
                        .buttonStyle(.borderless)
                }
            }
            ForEach(store.jobs) { DownloadRow(job: $0) }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Button {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = DownloadStore.folder
                if panel.runModal() == .OK, let url = panel.url {
                    UserDefaults.standard.set(url.path, forKey: Keys.downloadFolder)
                }
            } label: {
                Label(DownloadStore.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "folder")
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            .help("Папка для загрузок — нажмите, чтобы изменить")

            Spacer()
            if Tools.ffmpegURL == nil {
                Label("ffmpeg не найден — максимум 720p, без MP3", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .help("Установите: brew install ffmpeg")
            }
            if let v = tools.ytdlpVersion {
                Text("yt-dlp \(v)").foregroundStyle(.secondary)
                Button(tools.installing ? "Обновляю…" : "Обновить") { Task { await tools.install() } }
                    .buttonStyle(.borderless)
                    .disabled(tools.installing)
                    .help("Сайты часто меняются — если что-то перестало качаться, обновите загрузчик")
            }
        }
        .font(.callout)
    }
}

private struct Thumbnail: View {
    let url: URL?
    let isAudio: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.gradient.opacity(0.25))
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Image(systemName: isAudio ? "music.note" : "play.rectangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct DownloadRow: View {
    let job: DownloadJob
    @Environment(Library.self) private var library

    private var statusText: String {
        switch job.status {
        case .downloading:
            var parts = ["\(Int(job.progress * 100))%"]
            if let s = job.speed { parts.append(s) }
            if let e = job.eta { parts.append("осталось \(e)") }
            if let stage = job.stage { parts.insert(stage, at: 0) }
            return parts.joined(separator: " · ")
        case .processing: return job.stage ?? "Обработка…"
        case .done:
            let kind = job.options.kind == .video ? "Видео" : "Звук \(job.options.audioFormat.rawValue.uppercased())"
            return job.files.count > 1 ? "\(kind) · файлов: \(job.files.count)" : kind
        case .failed: return job.error ?? "Ошибка"
        case .cancelled: return "Отменено"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Thumbnail(url: job.thumbnail, isAudio: job.options.kind == .audio)
                .frame(width: 96, height: 54)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).font(.body.weight(.medium)).lineLimit(1)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(job.status == .failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .monospacedDigit()
                if job.status == .downloading {
                    ProgressView(value: job.progress).tint(Theme.accent)
                } else if job.status == .processing {
                    ProgressView().progressViewStyle(.linear).tint(Theme.accent)
                }
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.secondary))
    }

    @ViewBuilder
    private var actions: some View {
        let store = DownloadStore.shared
        HStack(spacing: 6) {
            switch job.status {
            case .downloading, .processing:
                iconButton("xmark.circle.fill", "Отменить") { store.cancel(job.id) }
            case .done:
                if let first = job.files.first {
                    iconButton("waveform", "Расшифровать") {
                        let urls = job.files.map(URL.init(fileURLWithPath:)).filter { $0.pathExtension.lowercased() != "srt" }
                        library.add(urls, titles: urls.count == 1 ? [job.title] : nil)
                    }
                    iconButton("play.circle", "Открыть") { NSWorkspace.shared.open(URL(fileURLWithPath: first)) }
                    iconButton("folder", "Показать в Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(job.files.map(URL.init(fileURLWithPath:)))
                    }
                }
            case .failed, .cancelled:
                iconButton("arrow.clockwise", "Повторить") { store.retry(job.id) }
            }
            if !job.status.isActive {
                iconButton("trash", "Убрать из списка") { store.remove(job.id) }
            }
        }
    }

    private func iconButton(_ icon: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }
}
