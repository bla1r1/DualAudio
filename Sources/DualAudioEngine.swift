import Foundation
import CoreAudio
import AudioToolbox

/// Manages an independent AUHAL output unit bound to a specific CoreAudio device.
final class OutputUnitRunner: @unchecked Sendable {
    private var audioUnit: AudioUnit?
    let ringBuffer: StereoRingBuffer
    let gainAtomic = LockedFloat(1.0)
    let testToneRemainingFrames = LockedInt(0)
    private var testTonePhase: Double = 0.0
    private let sampleRate: Double
    let deviceID: AudioDeviceID

    init(deviceID: AudioDeviceID, sampleRate: Double, isBluetooth: Bool = false) {
        self.deviceID = deviceID
        self.sampleRate = sampleRate
        self.ringBuffer = StereoRingBuffer(sampleRate: sampleRate, isBluetooth: isBluetooth)
    }

    func start() throws {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw NSError(domain: "DualAudio", code: -1, userInfo: [NSLocalizedDescriptionKey: "System AUHAL component not found"])
        }

        var unit: AudioUnit?
        var status = AudioComponentInstanceNew(comp, &unit)
        guard status == noErr, let unit else {
            throw NSError(domain: "DualAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to create AudioUnit (\(status))"])
        }
        self.audioUnit = unit

        var devID = deviceID
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &devID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            cleanup()
            throw NSError(domain: "DualAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to bind output device (\(status))"])
        }

        var streamFormat = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &streamFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        guard status == noErr else {
            cleanup()
            throw NSError(domain: "DualAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to set stream format (\(status))"])
        }

        var callbackStruct = AURenderCallbackStruct(
            inputProc: OutputUnitRunner.renderCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard status == noErr else {
            cleanup()
            throw NSError(domain: "DualAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to attach render callback (\(status))"])
        }

        status = AudioUnitInitialize(unit)
        guard status == noErr else {
            cleanup()
            throw NSError(domain: "DualAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to initialize AudioUnit (\(status))"])
        }

        status = AudioOutputUnitStart(unit)
        guard status == noErr else {
            cleanup()
            throw NSError(domain: "DualAudio", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Failed to start audio output (\(status))"])
        }
    }

    func triggerTestTone(durationSeconds: Double = 0.45) {
        testToneRemainingFrames.value = Int(sampleRate * durationSeconds)
    }

    func stop() {
        cleanup()
    }

    private func cleanup() {
        if let unit = audioUnit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            audioUnit = nil
        }
    }

    deinit {
        cleanup()
    }

    private static let renderCallback: AURenderCallback = { (
        inRefCon,
        _,
        _,
        _,
        inNumberFrames,
        ioData
    ) -> OSStatus in
        guard let ioData else { return noErr }
        let runner = Unmanaged<OutputUnitRunner>.fromOpaque(inRefCon).takeUnretainedValue()
        let buffers = UnsafeMutableAudioBufferListPointer(ioData)
        guard let mData = buffers[0].mData else { return noErr }

        let outPtr = mData.assumingMemoryBound(to: Float.self)
        let frames = Int(inNumberFrames)
        let gain = runner.gainAtomic.value

        runner.ringBuffer.readInterleaved(into: outPtr, frameCount: frames, gain: gain)

        let toneLeft = runner.testToneRemainingFrames.value
        if toneLeft > 0 {
            let count = min(frames, toneLeft)
            let freq = 523.25 // C5 chime
            let phaseStep = 2.0 * Double.pi * freq / runner.sampleRate
            let amp = Float(0.22) * max(0.15, gain)
            for i in 0..<count {
                let env = Float(min(1.0, Double(toneLeft - i) / (runner.sampleRate * 0.05)))
                let sample = Float(sin(runner.testTonePhase)) * amp * env
                outPtr[i * 2] += sample
                outPtr[i * 2 + 1] += sample
                runner.testTonePhase += phaseStep
                if runner.testTonePhase > 2.0 * Double.pi {
                    runner.testTonePhase -= 2.0 * Double.pi
                }
            }
            runner.testToneRemainingFrames.value = toneLeft - count
        }

        return noErr
    }
}

/// CoreAudio Process Tap -> N independent AUHAL outputs engine (macOS 14.2+).
/// Automatically recovers when macOS switches Default Output Device (e.g., AirPods auto-switching).
@MainActor
final class DualAudioEngine: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var activeCount: Int = 0
    @Published var activeSampleRate: Int = 48000
    @Published var isReconnecting: Bool = false
    @Published var errorMessage: String? = nil
    @Published var needsPermissionHint: Bool = false
    @Published var audioLevel: Float = 0.0

    var autoRecoverEnabled: Bool = true
    var currentLanguage: AppLanguage = .en

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var tapIOProcID: AudioDeviceIOProcID?
    private var activeRunners: [UUID: OutputUnitRunner] = [:]
    private var lastSlots: [OutputSlot] = []
    private var lastMasterVolume: Float = 1.0
    private var lastAllMuted: Bool = false

    private let peakAtomic = LockedFloat(0.0)
    private var meterTimer: Timer?

    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var pendingRestartTask: Task<Void, Never>?

    init() {
        installDefaultOutputListener()
    }

    deinit {
        if let block = defaultOutputListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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

    func statusText(language: AppLanguage) -> String {
        if isReconnecting {
            return L10n.reconnecting(language)
        }
        if isRunning {
            return L10n.activeStatus(language, count: activeCount, sampleRate: activeSampleRate)
        }
        if errorMessage != nil {
            return L10n.errorTitle(language)
        }
        return L10n.off(language)
    }

    private func installDefaultOutputListener() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.isRunning, self.autoRecoverEnabled, !self.lastSlots.isEmpty else { return }
                self.scheduleAutoRecovery()
            }
        }
        defaultOutputListener = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            block
        )
    }

    private func scheduleAutoRecovery() {
        isReconnecting = true
        pendingRestartTask?.cancel()
        let slotsToRestore = lastSlots
        let masterVol = lastMasterVolume
        let allMuted = lastAllMuted
        pendingRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.start(slots: slotsToRestore, masterVolume: masterVol, allMuted: allMuted)
        }
    }

    func syncGains(from slots: [OutputSlot], masterVolume: Float, allMuted: Bool) {
        lastSlots = slots
        lastMasterVolume = masterVolume
        lastAllMuted = allMuted
        for slot in slots {
            if let runner = activeRunners[slot.id] {
                runner.gainAtomic.value = (allMuted || slot.isMuted) ? 0.0 : (slot.volume * masterVolume)
            }
        }
    }

    func start(slots: [OutputSlot], masterVolume: Float = 1.0, allMuted: Bool = false) {
        pendingRestartTask?.cancel()
        pendingRestartTask = nil
        stopInternal(keepLastSlots: true)
        lastSlots = slots
        lastMasterVolume = masterVolume
        lastAllMuted = allMuted
        errorMessage = nil
        needsPermissionHint = false
        isReconnecting = false

        var uniqueSlots: [OutputSlot] = []
        var seenDeviceIDs: Set<AudioDeviceID> = []
        for slot in slots where slot.deviceID != 0 {
            if seenDeviceIDs.insert(slot.deviceID).inserted {
                uniqueSlots.append(slot)
            }
        }

        guard !uniqueSlots.isEmpty else {
            errorMessage = L10n.selectAtLeastOne(currentLanguage)
            return
        }

        do {
            let initialRate: Double = 48000.0
            var (runners, failedNames) = startRunners(slots: uniqueSlots, sampleRate: initialRate, masterVolume: masterVolume, allMuted: allMuted)

            guard !runners.isEmpty else {
                throw NSError(
                    domain: "DualAudio",
                    code: -3,
                    userInfo: [NSLocalizedDescriptionKey: L10n.failedStartAll(currentLanguage, names: failedNames.joined(separator: ", "))]
                )
            }
            self.activeRunners = runners

            var excludedProcesses: [AudioObjectID] = []
            if let myProcID = Self.currentProcessAudioObjectID() {
                excludedProcesses.append(myProcID)
            }

            let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
            tapDesc.name = "DualAudio System Tap"
            let tapUUID = UUID()
            tapDesc.uuid = tapUUID
            tapDesc.isPrivate = true
            tapDesc.muteBehavior = .mutedWhenTapped

            var newTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
            let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
            guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
                needsPermissionHint = true
                throw NSError(
                    domain: "DualAudio",
                    code: Int(tapStatus),
                    userInfo: [NSLocalizedDescriptionKey: L10n.permissionDenied(currentLanguage, code: Int(tapStatus))]
                )
            }
            self.tapID = newTapID

            let tapFormat = Self.getTapFormat(tapID: newTapID)
            let tapSampleRate = tapFormat?.mSampleRate ?? 48000.0
            let isNonInterleaved = ((tapFormat?.mFormatFlags ?? 0) & kAudioFormatFlagIsNonInterleaved) != 0

            if abs(tapSampleRate - initialRate) > 1.0 {
                for r in runners.values { r.stop() }
                (runners, failedNames) = startRunners(slots: uniqueSlots, sampleRate: tapSampleRate, masterVolume: masterVolume, allMuted: allMuted)
                guard !runners.isEmpty else {
                    throw NSError(
                        domain: "DualAudio",
                        code: -4,
                        userInfo: [NSLocalizedDescriptionKey: L10n.failedStartAll(currentLanguage, names: failedNames.joined(separator: ", "))]
                    )
                }
                self.activeRunners = runners
            }

            let aggUID = "com.dualaudio.tap.\(UUID().uuidString)"
            let aggDict: [String: Any] = [
                kAudioAggregateDeviceNameKey: "DualAudioTapAggregate",
                kAudioAggregateDeviceUIDKey: aggUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapUIDKey: tapUUID.uuidString,
                        kAudioSubTapDriftCompensationKey: true
                    ]
                ]
            ]

            var newAggID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
            let aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &newAggID)
            guard aggStatus == noErr, newAggID != AudioObjectID(kAudioObjectUnknown) else {
                throw NSError(domain: "DualAudio", code: Int(aggStatus), userInfo: [NSLocalizedDescriptionKey: "Failed to create capture aggregate device (\(aggStatus))"])
            }
            self.aggregateDeviceID = newAggID

            let ringBuffers: [StereoRingBuffer] = uniqueSlots.compactMap { runners[$0.id]?.ringBuffer }
            let peakRef = self.peakAtomic

            var procID: AudioDeviceIOProcID?
            let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, newAggID, nil) { _, inInputData, _, _, _ in
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
                guard !buffers.isEmpty else { return }

                var peak: Float = 0.0

                if isNonInterleaved && buffers.count >= 2,
                   let leftData = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                   let rightData = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                    let frames = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                    guard frames > 0 else { return }
                    for rb in ringBuffers {
                        rb.writeNonInterleaved(left: leftData, right: rightData, frameCount: frames)
                    }

                    let step = max(1, frames / 32)
                    var i = 0
                    while i < frames {
                        let a = max(abs(leftData[i]), abs(rightData[i]))
                        if a > peak { peak = a }
                        i += step
                    }
                } else if let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                    let channels = max(1, Int(buffers[0].mNumberChannels))
                    let totalSamples = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                    let frames = totalSamples / channels
                    guard frames > 0 else { return }

                    if channels == 2 {
                        for rb in ringBuffers {
                            rb.writeInterleaved(data, frameCount: frames)
                        }
                    } else if channels == 1 {
                        for rb in ringBuffers {
                            rb.writeNonInterleaved(left: data, right: data, frameCount: frames)
                        }
                    }

                    let step = max(1, totalSamples / 64)
                    var i = 0
                    while i < totalSamples {
                        let a = abs(data[i])
                        if a > peak { peak = a }
                        i += step
                    }
                }

                if peak > peakRef.value {
                    peakRef.value = peak
                }
            }

            guard ioStatus == noErr, let procID else {
                throw NSError(domain: "DualAudio", code: Int(ioStatus), userInfo: [NSLocalizedDescriptionKey: "Failed to create audio IOProc (\(ioStatus))"])
            }
            self.tapIOProcID = procID

            let startStatus = AudioDeviceStart(newAggID, procID)
            guard startStatus == noErr else {
                needsPermissionHint = true
                throw NSError(domain: "DualAudio", code: Int(startStatus), userInfo: [NSLocalizedDescriptionKey: L10n.permissionDenied(currentLanguage, code: Int(startStatus))])
            }

            isRunning = true
            activeCount = runners.count
            activeSampleRate = Int(tapSampleRate)
            if !failedNames.isEmpty {
                errorMessage = L10n.partialFailure(currentLanguage, names: failedNames.joined(separator: ", "))
            }
            startMeterTimer()
        } catch {
            stopInternal(keepLastSlots: false)
            errorMessage = error.localizedDescription
        }
    }

    private func startRunners(
        slots: [OutputSlot],
        sampleRate: Double,
        masterVolume: Float,
        allMuted: Bool
    ) -> ([UUID: OutputUnitRunner], [String]) {
        var runners: [UUID: OutputUnitRunner] = [:]
        var failedNames: [String] = []
        for slot in slots {
            let isBT = Self.isBluetoothDevice(slot.deviceID)
            let runner = OutputUnitRunner(deviceID: slot.deviceID, sampleRate: sampleRate, isBluetooth: isBT)
            runner.gainAtomic.value = (allMuted || slot.isMuted) ? 0.0 : (slot.volume * masterVolume)
            do {
                try runner.start()
                runners[slot.id] = runner
            } catch {
                failedNames.append(Self.deviceName(slot.deviceID))
            }
        }
        return (runners, failedNames)
    }

    func playTestSound(for slot: OutputSlot, masterVolume: Float = 1.0) {
        if isRunning, let runner = activeRunners[slot.id] {
            runner.triggerTestTone()
            return
        }
        playTestSound(slots: [slot], masterVolume: masterVolume, allMuted: false)
    }

    func playTestSound(slots: [OutputSlot], masterVolume: Float = 1.0, allMuted: Bool = false) {
        if isRunning {
            for runner in activeRunners.values {
                runner.triggerTestTone()
            }
            return
        }

        errorMessage = nil
        var uniqueSlots: [OutputSlot] = []
        var seen: Set<AudioDeviceID> = []
        for slot in slots where slot.deviceID != 0 {
            if seen.insert(slot.deviceID).inserted {
                uniqueSlots.append(slot)
            }
        }

        guard !uniqueSlots.isEmpty else {
            errorMessage = L10n.selectAtLeastOne(currentLanguage)
            return
        }

        var tempRunners: [OutputUnitRunner] = []
        var failedNames: [String] = []
        for slot in uniqueSlots {
            let runner = OutputUnitRunner(deviceID: slot.deviceID, sampleRate: 48000.0, isBluetooth: Self.isBluetoothDevice(slot.deviceID))
            runner.gainAtomic.value = (allMuted || slot.isMuted) ? 0.0 : (slot.volume * masterVolume)
            do {
                try runner.start()
                runner.triggerTestTone(durationSeconds: 0.45)
                tempRunners.append(runner)
            } catch {
                failedNames.append(Self.deviceName(slot.deviceID))
            }
        }
        if !failedNames.isEmpty {
            errorMessage = L10n.testPartialFailure(currentLanguage, names: failedNames.joined(separator: ", "))
        }
        let runnersToStop = tempRunners
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            for r in runnersToStop { r.stop() }
        }
    }

    func stop() {
        pendingRestartTask?.cancel()
        pendingRestartTask = nil
        stopInternal(keepLastSlots: false)
    }

    private func stopInternal(keepLastSlots: Bool) {
        meterTimer?.invalidate()
        meterTimer = nil
        audioLevel = 0.0
        peakAtomic.value = 0.0
        isReconnecting = false

        if aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) {
            if let procID = tapIOProcID {
                AudioDeviceStop(aggregateDeviceID, procID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
                tapIOProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        for runner in activeRunners.values {
            runner.stop()
        }
        activeRunners.removeAll()

        if !keepLastSlots {
            lastSlots = []
        }

        isRunning = false
        activeCount = 0
    }

    private func startMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let current = self.peakAtomic.value
                self.peakAtomic.value = current * 0.65
                self.audioLevel = min(1.0, current * 1.4)
            }
        }
    }

    private static func isBluetoothDevice(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return false
        }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func deviceName(_ deviceID: AudioDeviceID) -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return "Device \(deviceID)"
        }
        return value as String
    }

    private static func currentProcessAudioObjectID() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = getpid()
        var procID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &pid,
            &size,
            &procID
        )
        guard status == noErr, procID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return procID
    }

    private static func getTapFormat(tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format) == noErr else {
            return nil
        }
        return format
    }
}
