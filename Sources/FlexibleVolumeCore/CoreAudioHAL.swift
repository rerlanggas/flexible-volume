import AudioToolbox
import CoreAudio
import Foundation

/// Low-level, thread-safe CoreAudio HAL property helpers.
public enum CoreAudioHAL {
    /// Prefix used for our private aggregate devices so we never list them as user output devices.
    public static let privateAggregateUIDPrefix = "com.flexiblevolume.aggregate."

    // MARK: - Generic Property Accessors

    public static func makeAddress(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    public static func hasProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        var address = makeAddress(selector, scope: scope, element: element)
        return AudioObjectHasProperty(objectID, &address)
    }

    public static func isPropertySettable(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        var address = makeAddress(selector, scope: scope, element: element)
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(objectID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    public static func getPropertyData<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        initialValue: T
    ) throws -> T {
        var address = makeAddress(selector, scope: scope, element: element)
        var value = initialValue
        var dataSize = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, pointer)
        }
        guard status == noErr else {
            throw AudioControlError.osStatus(operation: "AudioObjectGetPropertyData(\(selector))", status: status)
        }
        return value
    }

    public static func setPropertyData<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        value: T
    ) throws {
        var address = makeAddress(selector, scope: scope, element: element)
        var mutableValue = value
        let dataSize = UInt32(MemoryLayout<T>.size)
        let status = withUnsafePointer(to: &mutableValue) { pointer in
            AudioObjectSetPropertyData(objectID, &address, 0, nil, dataSize, pointer)
        }
        guard status == noErr else {
            throw AudioControlError.osStatus(operation: "AudioObjectSetPropertyData(\(selector))", status: status)
        }
    }

    public static func getPropertyArray<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        defaultElement: T
    ) throws -> [T] {
        var address = makeAddress(selector, scope: scope, element: element)
        var dataSize: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &dataSize)
        guard status == noErr else {
            throw AudioControlError.osStatus(operation: "AudioObjectGetPropertyDataSize(\(selector))", status: status)
        }
        let count = Int(dataSize) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }

        var array = Array(repeating: defaultElement, count: count)
        status = array.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, baseAddress)
        }
        guard status == noErr else {
            throw AudioControlError.osStatus(operation: "AudioObjectGetPropertyDataArray(\(selector))", status: status)
        }
        return array
    }

    public static func getCFStringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> String? {
        var address = makeAddress(selector, scope: scope, element: element)
        var unmanagedString: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedString) { pointer in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, pointer)
        }
        guard status == noErr, let cfString = unmanagedString?.takeRetainedValue() else {
            return nil
        }
        return cfString as String
    }

    // MARK: - Output Devices

    public static func defaultOutputDeviceID() -> AudioDeviceID? {
        guard let deviceID = try? getPropertyData(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: AudioDeviceID(kAudioObjectUnknown)
        ), deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    public static func setDefaultOutputDevice(_ deviceID: AudioDeviceID) throws {
        try setPropertyData(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            value: deviceID
        )
    }

    public static func deviceUID(for deviceID: AudioDeviceID) -> String? {
        getCFStringProperty(objectID: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    public static func deviceName(for deviceID: AudioDeviceID) -> String? {
        getCFStringProperty(objectID: deviceID, selector: kAudioObjectPropertyName)
    }

    public static func deviceTransportType(for deviceID: AudioDeviceID) -> UInt32 {
        (try? getPropertyData(
            objectID: deviceID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: UInt32(kAudioDeviceTransportTypeUnknown)
        )) ?? kAudioDeviceTransportTypeUnknown
    }

    public static func outputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var address = makeAddress(
            kAudioDevicePropertyStreamConfiguration,
            scope: kAudioDevicePropertyScopeOutput
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else {
            return 0
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }

        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawBuffer) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawBuffer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    public static func listOutputDevices() -> [OutputDevice] {
        guard let deviceIDs = try? getPropertyArray(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDevices,
            defaultElement: AudioDeviceID(kAudioObjectUnknown)
        ) else {
            return []
        }

        let currentDefault = defaultOutputDeviceID()
        var results: [OutputDevice] = []
        results.reserveCapacity(deviceIDs.count)

        for deviceID in deviceIDs {
            guard outputChannelCount(for: deviceID) > 0,
                  let uid = deviceUID(for: deviceID),
                  !uid.hasPrefix(privateAggregateUIDPrefix),
                  let name = deviceName(for: deviceID) else {
                continue
            }
            let transport = deviceTransportType(for: deviceID)
            let supportsVolume = canSetOutputVolume(for: deviceID)
            results.append(
                OutputDevice(
                    id: deviceID,
                    uid: uid,
                    name: name,
                    transportType: transport,
                    isDefault: deviceID == currentDefault,
                    supportsVolumeControl: supportsVolume
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        listOutputDevices().first { $0.uid == uid }?.id
    }

    // MARK: - Master Device Volume & Mute

    public static func canSetOutputVolume(for deviceID: AudioDeviceID) -> Bool {
        if hasProperty(
            objectID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput
        ), isPropertySettable(
            objectID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput
        ) {
            return true
        }
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            if hasProperty(
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioDevicePropertyScopeOutput,
                element: element
            ), isPropertySettable(
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioDevicePropertyScopeOutput,
                element: element
            ) {
                return true
            }
        }
        return false
    }

    public static func outputVolume(for deviceID: AudioDeviceID) -> Float {
        if let virtualVolume = try? getPropertyData(
            objectID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput,
            initialValue: Float32(1.0)
        ) {
            return min(max(virtualVolume, 0.0), 1.0)
        }

        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            if let scalar = try? getPropertyData(
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioDevicePropertyScopeOutput,
                element: element,
                initialValue: Float32(1.0)
            ) {
                return min(max(scalar, 0.0), 1.0)
            }
        }
        return 1.0
    }

    public static func setOutputVolume(_ volume: Float, for deviceID: AudioDeviceID) {
        let clamped = Float32(min(max(volume, 0.0), 1.0))

        if hasProperty(
            objectID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput
        ), isPropertySettable(
            objectID: deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioDevicePropertyScopeOutput
        ) {
            try? setPropertyData(
                objectID: deviceID,
                selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                scope: kAudioDevicePropertyScopeOutput,
                value: clamped
            )
            return
        }

        if isPropertySettable(
            objectID: deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioDevicePropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            try? setPropertyData(
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioDevicePropertyScopeOutput,
                element: kAudioObjectPropertyElementMain,
                value: clamped
            )
            return
        }

        for channel: AudioObjectPropertyElement in [1, 2] {
            if isPropertySettable(
                objectID: deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioDevicePropertyScopeOutput,
                element: channel
            ) {
                try? setPropertyData(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyVolumeScalar,
                    scope: kAudioDevicePropertyScopeOutput,
                    element: channel,
                    value: clamped
                )
            }
        }
    }

    public static func isOutputMuted(for deviceID: AudioDeviceID) -> Bool {
        for element: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1] {
            if let muted = try? getPropertyData(
                objectID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeOutput,
                element: element,
                initialValue: UInt32(0)
            ) {
                return muted != 0
            }
        }
        return false
    }

    public static func setOutputMuted(_ muted: Bool, for deviceID: AudioDeviceID) {
        let value: UInt32 = muted ? 1 : 0
        if isPropertySettable(
            objectID: deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioDevicePropertyScopeOutput,
            element: kAudioObjectPropertyElementMain
        ) {
            try? setPropertyData(
                objectID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeOutput,
                element: kAudioObjectPropertyElementMain,
                value: value
            )
            return
        }
        for channel: AudioObjectPropertyElement in [1, 2] {
            if isPropertySettable(
                objectID: deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioDevicePropertyScopeOutput,
                element: channel
            ) {
                try? setPropertyData(
                    objectID: deviceID,
                    selector: kAudioDevicePropertyMute,
                    scope: kAudioDevicePropertyScopeOutput,
                    element: channel,
                    value: value
                )
            }
        }
    }

    // MARK: - Process Enumeration

    public static func listAudioProcesses() -> [AudioProcessInfo] {
        guard let objectIDs = try? getPropertyArray(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyProcessObjectList,
            defaultElement: AudioObjectID(kAudioObjectUnknown)
        ) else {
            return []
        }

        var processes: [AudioProcessInfo] = []
        processes.reserveCapacity(objectIDs.count)

        for objectID in objectIDs where objectID != kAudioObjectUnknown {
            guard let pid = try? getPropertyData(
                objectID: objectID,
                selector: kAudioProcessPropertyPID,
                initialValue: pid_t(0)
            ), pid > 0 else {
                continue
            }

            let bundleID = getCFStringProperty(
                objectID: objectID,
                selector: kAudioProcessPropertyBundleID
            )
            let isRunning = ((try? getPropertyData(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunning,
                initialValue: UInt32(0)
            )) ?? 0) != 0
            let isRunningOutput = ((try? getPropertyData(
                objectID: objectID,
                selector: kAudioProcessPropertyIsRunningOutput,
                initialValue: UInt32(0)
            )) ?? 0) != 0

            processes.append(
                AudioProcessInfo(
                    objectID: objectID,
                    pid: pid,
                    bundleIdentifier: bundleID,
                    isRunning: isRunning,
                    isRunningOutput: isRunningOutput
                )
            )
        }

        return processes
    }

    public static func streamFormat(
        for deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> AudioStreamBasicDescription? {
        try? getPropertyData(
            objectID: deviceID,
            selector: kAudioDevicePropertyStreamFormat,
            scope: scope,
            initialValue: AudioStreamBasicDescription()
        )
    }

    public static func tapFormat(for tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        try? getPropertyData(
            objectID: tapID,
            selector: kAudioTapPropertyFormat,
            initialValue: AudioStreamBasicDescription()
        )
    }
}
