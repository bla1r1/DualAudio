import SwiftUI
import AppKit
import Combine
import CoreAudio

@main
struct DualAudioMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var cancellables: Set<AnyCancellable> = []

    let settings = AppSettings()
    let deviceManager = AudioDeviceManager()
    let engine = DualAudioEngine()

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine.currentLanguage = settings.language
        engine.autoRecoverEnabled = settings.autoRecoverOnDefaultChange

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "headphones", accessibilityDescription: "DualAudio")
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.contentViewController = NSHostingController(
            rootView: ContentView(
                settings: settings,
                deviceManager: deviceManager,
                engine: engine
            )
        )
        self.popover = pop

        engine.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in
                let symbol = running ? "headphones.circle.fill" : "headphones"
                self?.statusItem?.button?.image = NSImage(
                    systemSymbolName: symbol,
                    accessibilityDescription: "DualAudio"
                )
            }
            .store(in: &cancellables)

        if settings.autoStartOnLaunch {
            engine.start(
                slots: deviceManager.slots,
                masterVolume: settings.masterVolume,
                allMuted: settings.isAllMuted
            )
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.stop()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let pop = popover, let button = statusItem?.button else { return }
        if pop.isShown {
            pop.performClose(sender)
        } else {
            deviceManager.refreshDevices()
            pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct ContentView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var deviceManager: AudioDeviceManager
    @ObservedObject var engine: DualAudioEngine
    @State private var showingSettings = false

    private var lang: AppLanguage { settings.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showingSettings {
                SettingsView(
                    settings: settings,
                    deviceManager: deviceManager,
                    engine: engine,
                    onClose: { showingSettings = false }
                )
            } else {
                mainView
            }
        }
        .padding(14)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: settings.language) { _, newLang in
            engine.currentLanguage = newLang
        }
        .onChange(of: settings.autoRecoverOnDefaultChange) { _, newValue in
            engine.autoRecoverEnabled = newValue
        }
    }

    private var mainView: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: engine.isRunning ? "headphones.circle.fill" : "headphones")
                    .font(.title2)
                    .foregroundStyle(engine.isRunning ? .green : .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("DualAudio")
                        .font(.headline)
                    Text(engine.statusText(language: lang))
                        .font(.caption)
                        .foregroundStyle(engine.isRunning ? .green : .secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L10n.settings(lang))

                Button(action: toggleEngine) {
                    Text(engine.isRunning ? L10n.stop(lang) : L10n.start(lang))
                        .fontWeight(.semibold)
                        .frame(minWidth: 72)
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.isRunning ? .red : .accentColor)
            }

            // Live audio level indicator
            if engine.isRunning {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.secondary.opacity(0.2))
                        RoundedRectangle(cornerRadius: 3)
                            .fill(LinearGradient(colors: [.green, .mint], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, geo.size.width * CGFloat(engine.audioLevel)))
                            .animation(.linear(duration: 0.06), value: engine.audioLevel)
                    }
                }
                .frame(height: 6)
            }

            // Master Volume Bar
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L10n.masterVolume(lang))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(settings.isAllMuted ? L10n.muted(lang) : "\(Int(settings.masterVolume * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button {
                        settings.isAllMuted.toggle()
                        syncAllGains()
                    } label: {
                        Image(systemName: settings.isAllMuted ? "speaker.slash.fill" : "speaker.wave.3.fill")
                            .frame(width: 18)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(settings.isAllMuted ? .red : .accentColor)

                    Slider(value: $settings.masterVolume, in: 0.0...1.5)
                        .disabled(settings.isAllMuted)
                        .onChange(of: settings.masterVolume) { _, _ in
                            syncAllGains()
                        }
                }
            }
            .padding(8)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(8)

            // Dynamic list of output devices
            if deviceManager.slots.count <= 4 {
                slotsList
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        slotsList
                            .padding(.trailing, 6)
                    }
                    .frame(height: 330)
                    .onChange(of: deviceManager.slots.count) { _, _ in
                        if let lastID = deviceManager.slots.last?.id {
                            withAnimation {
                                proxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                    }
                }
            }

            // Add output button
            Button {
                deviceManager.addSlot()
                restartIfRunning()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus.circle.fill")
                    Text(L10n.addOutput(lang, count: deviceManager.slots.count))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            // Error / Permission hint
            if let error = engine.errorMessage {
                VStack(alignment: .leading, spacing: 6) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)

                    if engine.needsPermissionHint {
                        Button(L10n.openPrivacySettings(lang)) {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08))
                .cornerRadius(6)
            }

            Divider()

            // Footer actions
            HStack {
                Button {
                    engine.playTestSound(
                        slots: deviceManager.slots,
                        masterVolume: settings.masterVolume,
                        allMuted: settings.isAllMuted
                    )
                } label: {
                    Label(L10n.testAll(lang), systemImage: "waveform")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    deviceManager.refreshDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help(L10n.refreshDevicesHelp(lang))
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button(L10n.quit(lang)) {
                    engine.stop()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private var slotsList: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach($deviceManager.slots) { $slot in
                let idx = (deviceManager.slots.firstIndex(where: { $0.id == slot.id }) ?? 0) + 1
                DeviceSlotRow(
                    index: idx,
                    language: lang,
                    slot: $slot,
                    devices: deviceManager.outputDevices,
                    canRemove: deviceManager.slots.count > 1,
                    onGainChange: {
                        deviceManager.saveSlots()
                        syncAllGains()
                    },
                    onDeviceChange: {
                        deviceManager.saveSlots()
                        restartIfRunning()
                    },
                    onTest: {
                        engine.playTestSound(for: slot, masterVolume: settings.masterVolume)
                    },
                    onRemove: {
                        let idToRemove = slot.id
                        deviceManager.removeSlot(id: idToRemove)
                        restartIfRunning()
                    }
                )
                .id(slot.id)

                if slot.id != deviceManager.slots.last?.id {
                    Divider().opacity(0.5)
                }
            }
        }
    }

    private func toggleEngine() {
        if engine.isRunning {
            engine.stop()
        } else {
            engine.start(
                slots: deviceManager.slots,
                masterVolume: settings.masterVolume,
                allMuted: settings.isAllMuted
            )
        }
    }

    private func restartIfRunning() {
        if engine.isRunning {
            engine.start(
                slots: deviceManager.slots,
                masterVolume: settings.masterVolume,
                allMuted: settings.isAllMuted
            )
        }
    }

    private func syncAllGains() {
        engine.syncGains(
            from: deviceManager.slots,
            masterVolume: settings.masterVolume,
            allMuted: settings.isAllMuted
        )
    }
}

struct DeviceSlotRow: View {
    let index: Int
    let language: AppLanguage
    @Binding var slot: OutputSlot
    let devices: [AudioOutputDevice]
    let canRemove: Bool
    let onGainChange: () -> Void
    let onDeviceChange: () -> Void
    let onTest: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.outputLabel(language, index: index))
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(slot.isMuted ? L10n.muted(language) : "\(Int(slot.volume * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button(action: onTest) {
                    Image(systemName: "waveform")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.testDeviceHelp(language))

                if canRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.removeOutputHelp(language))
                }
            }

            Picker("", selection: $slot.deviceID) {
                ForEach(devices) { dev in
                    Text(dev.displayName(language: language)).tag(dev.id)
                }
            }
            .labelsHidden()
            .onChange(of: slot.deviceID) { _, _ in
                onDeviceChange()
            }

            HStack(spacing: 8) {
                Button {
                    slot.isMuted.toggle()
                    onGainChange()
                } label: {
                    Image(systemName: slot.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.plain)
                .foregroundStyle(slot.isMuted ? .red : .secondary)

                Slider(value: $slot.volume, in: 0.0...1.5)
                    .disabled(slot.isMuted)
                    .onChange(of: slot.volume) { _, _ in
                        onGainChange()
                    }
            }
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var deviceManager: AudioDeviceManager
    @ObservedObject var engine: DualAudioEngine
    let onClose: () -> Void

    private var lang: AppLanguage { settings.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top bar
            HStack {
                Button(action: onClose) {
                    Label(L10n.back(lang), systemImage: "chevron.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Text(L10n.settings(lang))
                    .font(.headline)

                Spacer()
                Color.clear.frame(width: 56, height: 1)
            }

            Divider()

            // Language section
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.language(lang))
                    .font(.subheadline.weight(.semibold))
                Picker("", selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Divider()

            // Behavior section
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.behavior(lang))
                    .font(.subheadline.weight(.semibold))

                Toggle(L10n.launchAtLogin(lang), isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.setLaunchAtLogin($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                if let loginErr = settings.launchAtLoginError {
                    Text(loginErr)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

                Toggle(L10n.autoStart(lang), isOn: $settings.autoStartOnLaunch)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Toggle(L10n.autoRecover(lang), isOn: $settings.autoRecoverOnDefaultChange)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Text(L10n.autoRecoverHint(lang))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Quick Actions section
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.quickActions(lang))
                    .font(.subheadline.weight(.semibold))

                Button {
                    settings.masterVolume = 1.0
                    settings.isAllMuted = false
                    deviceManager.resetVolumes()
                    engine.syncGains(
                        from: deviceManager.slots,
                        masterVolume: settings.masterVolume,
                        allMuted: settings.isAllMuted
                    )
                } label: {
                    Label(L10n.resetVolumes(lang), systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(L10n.openSoundSettings(lang), systemImage: "speaker.wave.2")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label(L10n.openAudioPrivacy(lang), systemImage: "lock.shield")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Divider()

            HStack {
                Text("DualAudio v1.0")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("CoreAudio Process Tap")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
