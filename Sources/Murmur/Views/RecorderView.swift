import SwiftUI

struct RecorderView: View {
    @State private var recorder = CallRecorder.shared
    @State private var pulse = false

    private var recording: Bool { recorder.state == .recording }

    var body: some View {
        ScrollView {
            VStack(spacing: 26) {
                VStack(spacing: 6) {
                    Text("Запись созвона").font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("Zoom, Telegram, WhatsApp, Meet, FaceTime, Discord — что угодно. После звонка сразу будет текст, спикеры и сводка.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
                }

                recordButton

                if recording || recorder.state == .finishing {
                    HStack(spacing: 28) {
                        meter("Вы", level: recorder.micLevel, icon: "mic.fill", on: recorder.recordMic)
                        meter("Собеседники", level: recorder.systemLevel, icon: "speaker.wave.2.fill", on: recorder.recordSystem)
                    }
                    .frame(maxWidth: 520)
                }

                if case .failed(let message) = recorder.state {
                    VStack(spacing: 8) {
                        Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                        HStack {
                            Button("Открыть настройки конфиденциальности") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                            }
                            Button("Понятно") { recorder.reset() }
                        }
                    }
                    .frame(maxWidth: 560)
                }

                settings.disabled(recording || recorder.state == .finishing)

                VStack(alignment: .leading, spacing: 8) {
                    Label("Работает и с мессенджерами, которые запрещают запись экрана: Murmur записывает только звук, на уровне системы.",
                          systemImage: "lock.shield")
                    Label("Ваш голос и собеседники пишутся на разные дорожки — в расшифровке точно видно, где «Я».",
                          systemImage: "person.2.wave.2")
                    Label("Предупредите собеседников о записи — во многих странах это требование закона.",
                          systemImage: "hand.raised")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 560, alignment: .leading)
            }
            .padding(40)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("")
        .onAppear { recorder.refreshApps() }
    }

    private var recordButton: some View {
        VStack(spacing: 14) {
            Button {
                Task { recording ? await recorder.stop() : await recorder.start() }
            } label: {
                ZStack {
                    Circle().fill(Color.red.opacity(recording ? 0.18 : 0.12))
                        .frame(width: 150, height: 150)
                        .scaleEffect(recording && pulse ? 1.12 : 1)
                    Circle().fill(Color.red)
                        .frame(width: 104, height: 104)
                        .shadow(color: .red.opacity(0.5), radius: recording ? 22 : 10)
                    if recorder.state == .finishing {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        RoundedRectangle(cornerRadius: recording ? 8 : 40)
                            .fill(.white)
                            .frame(width: recording ? 36 : 0, height: recording ? 36 : 0)
                        if !recording {
                            Image(systemName: "record.circle").font(.system(size: 40, weight: .medium)).foregroundStyle(.white)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(recorder.state == .finishing || (!recorder.recordMic && !recorder.recordSystem))
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .accessibilityLabel(recording ? "Остановить запись" : "Начать запись")
            .animation(.easeInOut(duration: 1).repeatForever(autoreverses: true), value: pulse)
            .onChange(of: recording) { _, r in pulse = r }

            Text(recording ? Format.time(recorder.elapsed, alwaysHours: recorder.elapsed >= 3600)
                 : recorder.state == .finishing ? "Сохраняю и отправляю на расшифровку…" : "Нажмите, чтобы начать · ⌘⇧R")
                .font(recording ? .system(size: 28, weight: .semibold, design: .monospaced) : .callout)
                .foregroundStyle(recording ? .primary : .secondary)
        }
    }

    private func meter(_ title: String, level: Float, icon: String, on: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(on ? .primary : .tertiary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(Theme.gradient).frame(width: geo.size.width * CGFloat(on ? min(1, level) : 0))
                        .animation(.linear(duration: 0.1), value: level)
                }
            }
            .frame(height: 8)
        }
        .frame(maxWidth: .infinity)
    }

    private var settings: some View {
        VStack(spacing: 0) {
            row(icon: "mic", title: "Мой микрофон") {
                Toggle("", isOn: $recorder.recordMic).labelsHidden().toggleStyle(.switch)
            }
            Divider().padding(.leading, 44)
            row(icon: "speaker.wave.2", title: "Звук собеседников", subtitle: "Что играет на Маке") {
                Toggle("", isOn: $recorder.recordSystem).labelsHidden().toggleStyle(.switch)
            }
            if recorder.recordSystem {
                Divider().padding(.leading, 44)
                row(icon: "app.badge", title: "Откуда брать звук", subtitle: "Можно записать только одно приложение") {
                    HStack(spacing: 6) {
                        Picker("", selection: $recorder.selectedApp) {
                            Text("Весь звук Мака").tag(String?.none)
                            ForEach(recorder.apps) { app in
                                Text(app.isPlaying ? "\(app.name) · звучит" : app.name).tag(Optional(app.id))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 220)
                        Button { recorder.refreshApps() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Обновить список приложений")
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.background.secondary))
        .frame(maxWidth: 560)
    }

    private func row<C: View>(icon: String, title: String, subtitle: String? = nil, @ViewBuilder control: () -> C) -> some View {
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
}
