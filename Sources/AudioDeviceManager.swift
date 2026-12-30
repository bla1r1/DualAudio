import Foundation
import CoreAudio

struct AudioOutputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let transportType: UInt32
    let sampleRate: Double
    let outputChannels: Int

    func transportLabel(language: AppLanguage) -> String {
        switch transportType {
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeBuiltIn: return L10n.transportBuiltIn(language)
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "Bluetooth"
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI: return "HDMI / DP"
        case kAudioDeviceTransportTypeAggregate: return "Aggregate"
        case kAudioDeviceTransportTypeVirtual: return "Virtual"
        default: return "Audio"
        }
    }

    func displayName(language: AppLanguage) -> String {
        "\(name) (\(transportLabel(language: language)))"
    }
}

struct OutputSlot: Identifiable, Equatable {
    let id: UUID
    var deviceID: AudioDeviceID
    var volume: Float
    var isMuted: Bool

    init(id: UUID = UUID(), deviceID: AudioDeviceID, volume: Float = 1.0, isMuted: Bool = false) {
        self.id = id
        self.deviceID = deviceID
        self.volume = volume
        self.isMuted = isMuted
    }
}

private struct PersistedSlot: Codable {
    let deviceUID: String
    let volume: Float
    let isMuted: Bool
}

@MainActor
final class AudioDeviceManager: ObservableObject {
    private static let savedSlotsKey = "dualaudio.savedSlots"

    @Published var outputDevices: [AudioOutputDevice] = []
    @Published var slots: [OutputSlot] = []

    private var listenerBlock: AudioObjectPropertyListenerBlock?

    init() {
        refreshDevices()
        restoreOrSetupInitialSlots()
        startListening()
    }

    deinit {
        if let block = listenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                block
            )
        }
    }

    func saveSlots() {
        let uidByID = Dictionary(uniqueKeysWithValues: outputDevices.map { ($0.id, $0.uid) })
        let persisted = slots.compactMap { slot -> PersistedSlot? in
            guard let uid = uidByID[slot.deviceID] else { return nil }
            return PersistedSlot(deviceUID: uid, volume: slot.volume, isMuted: slot.isMuted)
        }
        if let data = try? JSONEncoder().encode(persisted) {
            UserDefaults.standard.set(data, forKey: Self.savedSlotsKey)
        }
    }

    private func restoreOrSetupInitialSlots() {
        if let data = UserDefaults.standard.data(forKey: Self.savedSlotsKey),
           let persisted = try? JSONDecoder().decode([PersistedSlot].self, from: data),
           !persisted.isEmpty {
            let idByUID = Dictionary(uniqueKeysWithValues: outputDevices.map { ($0.uid, $0.id) })
            let restored = persisted.compactMap { item -> OutputSlot? in
                guard let devID = idByUID[item.deviceUID] else { return nil }
                return OutputSlot(deviceID: devID, volume: item.volume, isMuted: item.isMuted)
            }
            if !restored.isEmpty {
                slots = restored
                return
            }
        }
        setupInitialSlots()
    }

    private func setupInitialSlots() {
        let devices = outputDevices
        guard !devices.isEmpty else { return }

        var chosen: [AudioDeviceID] = []

        if let aux = devices.first(where: { $0.name.localizedCaseInsensitiveContains("Headphones") }) {
            chosen.append(aux.id)
        } else if let builtIn = devices.first(where: { $0.transportType == kAudioDeviceTransportTypeBuiltIn }) {
            chosen.append(builtIn.id)
        }

        if let usb = devices.first(where: { $0.transportType == kAudioDeviceTransportTypeUSB && !chosen.contains($0.id) }) {
            chosen.append(usb.id)
        }

        if chosen.count < 2, let bt = devices.first(where: {
            ($0.transportType == kAudioDeviceTransportTypeBluetooth || $0.transportType == kAudioDeviceTransportTypeBluetoothLE)
            && !chosen.contains($0.id)
        }) {
            chosen.append(bt.id)
        }
        if chosen.count < 2, let other = devices.first(where: { !chosen.contains($0.id) }) {
            chosen.append(other.id)
        }

        if chosen.isEmpty, let first = devices.first {
            chosen.append(first.id)
        }

        slots = chosen.map { OutputSlot(deviceID: $0) }
    }

    func addSlot() {
        let usedIDs = Set(slots.map(\.deviceID))
        let nextDevice = outputDevices.first(where: { !usedIDs.contains($0.id) }) ?? outputDevices.first
        slots.append(OutputSlot(deviceID: nextDevice?.id ?? 0))
        saveSlots()
    }

    func removeSlot(id: UUID) {
        guard slots.count > 1 else { return }
        slots.removeAll { $0.id == id }
        saveSlots()
    }

    func resetVolumes() {
        for i in slots.indices {
            slots[i].volume = 1.0
            slots[i].isMuted = false
        }
        saveSlots()
    }

    private func startListening() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }
        listenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }

    func refreshDevices() {
        let devices = Self.enumerateOutputDevices()
        self.outputDevices = devices

        let validIDs = Set(devices.map(\.id))
        for i in slots.indices {
            if !validIDs.contains(slots[i].deviceID) {
                let usedIDs = Set(slots.map(\.deviceID))
                let replacement = devices.first(where: { !usedIDs.contains($0.id) }) ?? devices.first
                slots[i].deviceID = replacement?.id ?? 0
            }
        }
    }

    static func enumerateOutputDevices() -> [AudioOutputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else { return [] }

        var result: [AudioOutputDevice] = []
        for id in deviceIDs {
            let outChannels = getOutputChannelCount(deviceID: id)
            guard outChannels > 0 else { continue }

            let name = getStringProperty(deviceID: id, selector: kAudioObjectPropertyName) ?? "Audio Device \(id)"
            let uid = getStringProperty(deviceID: id, selector: kAudioDevicePropertyDeviceUID) ?? "\(id)"

            if uid.hasPrefix("com.dualaudio.tap.") || name.contains("DualAudioTapAggregate") {
                continue
            }

            let transport = getUInt32Property(deviceID: id, selector: kAudioDevicePropertyTransportType) ?? 0
            let sampleRate = getDoubleProperty(deviceID: id, selector: kAudioDevicePropertyNominalSampleRate) ?? 48000.0

            result.append(AudioOutputDevice(
                id: id,
                uid: uid,
                name: name,
                transportType: transport,
                sampleRate: sampleRate,
                outputChannels: outChannels
            ))
        }

        return result.sorted { a, b in
            let aPriority = priority(for: a)
            let bPriority = priority(for: b)
            if aPriority != bPriority { return aPriority < bPriority }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private static func priority(for device: AudioOutputDevice) -> Int {
        if device.name.localizedCaseInsensitiveContains("Headphones") { return 0 }
        switch device.transportType {
        case kAudioDeviceTransportTypeUSB: return 1
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return 2
        case kAudioDeviceTransportTypeBuiltIn: return 3
        case kAudioDeviceTransportTypeAggregate: return 9
        default: return 5
        }
    }

    private static func getOutputChannelCount(deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawPtr.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, rawPtr) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPtr.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func getStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    private static func getUInt32Property(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private static func getDoubleProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Double = 0
        var size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }
}
