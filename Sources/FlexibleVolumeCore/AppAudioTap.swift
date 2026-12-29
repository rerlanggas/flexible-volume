import CoreAudio
import Foundation
import os

/// Manages a single application's CoreAudio Process Tap + private Aggregate Device + IOProc.
/// Captures all CoreAudio process objects belonging to an app group, mutes their direct path
/// to hardware while tapped (`CATapMuteBehavior.mutedWhenTapped`), scales the audio in real time,
/// and plays it out to the chosen hardware output device.
public final class AppAudioTap {
    private static let logger = Logger(subsystem: "com.flexiblevolume.app", category: "AppAudioTap")

    public let appID: String
    public let appName: String

    public private(set) var processObjectIDs: [AudioObjectID]
    public private(set) var targetOutputDeviceUID: String
    public private(set) var isActive: Bool = false

    private let dspState: TapDSPState
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var tapDescription: CATapDescription?
    private var aggregateDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?

    public init(
        appID: String,
        appName: String,
        processObjectIDs: [AudioObjectID],
        outputDeviceUID: String,
        initialSetting: AppVolumeSetting
    ) {
        self.appID = appID
        self.appName = appName
        self.processObjectIDs = processObjectIDs
        self.targetOutputDeviceUID = outputDeviceUID
        self.dspState = TapDSPState(
            initialLinearGain: GainCurve.linearGain(forVolume: initialSetting.volume),
            isMuted: initialSetting.isMuted
        )
    }

    deinit {
        stop()
    }

    public var currentMeterLevel: Float {
        isActive ? dspState.meterLevel : 0.0
    }

    public func updateGain(volume: Float, isMuted: Bool) {
        dspState.setTargetGain(GainCurve.linearGain(forVolume: volume))
        dspState.setMuted(isMuted)
    }

    public func start() throws {
        guard !isActive else { return }
        guard !processObjectIDs.isEmpty else { return }

        do {
            try createTapAndAggregate()
            isActive = true
            Self.logger.info("Started audio tap for \(self.appName, privacy: .public) (\(self.processObjectIDs.count) processes) -> \(self.targetOutputDeviceUID, privacy: .public)")
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        isActive = false

        if aggregateDeviceID != kAudioObjectUnknown {
            if let procID = ioProcID {
                _ = AudioDeviceStop(aggregateDeviceID, procID)
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
                ioProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioDeviceID(kAudioObjectUnknown)
        }

        if tapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        tapDescription = nil
    }

    /// Dynamically updates the set of tapped process object IDs when an app spawns or closes
    /// audio helper processes (for example, a new Google Meet tab in Chrome).
    public func updateProcesses(_ newProcessObjectIDs: [AudioObjectID]) throws {
        let sortedNew = newProcessObjectIDs.sorted()
        guard sortedNew != processObjectIDs.sorted() else { return }
        processObjectIDs = sortedNew

        guard isActive else { return }
        guard !sortedNew.isEmpty else {
            stop()
            return
        }

        if tapID != kAudioObjectUnknown, let description = tapDescription {
            description.processes = sortedNew
            var address = CoreAudioHAL.makeAddress(kAudioTapPropertyDescription)
            var unmanaged = Unmanaged.passUnretained(description)
            let size = UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size)
            let status = withUnsafePointer(to: &unmanaged) { pointer in
                AudioObjectSetPropertyData(tapID, &address, 0, nil, size, pointer)
            }
            if status == noErr {
                Self.logger.info("Updated tap processes in-place for \(self.appName, privacy: .public): \(sortedNew.count)")
                return
            }
            Self.logger.notice("In-place tap update returned \(status) for \(self.appName, privacy: .public); rebuilding tap")
        }

        stop()
        try start()
    }

    /// Rebuilds the aggregate device to route tapped audio to a newly selected hardware output device.
    public func updateOutputDevice(uid newDeviceUID: String) throws {
        guard newDeviceUID != targetOutputDeviceUID else { return }
        targetOutputDeviceUID = newDeviceUID
        guard isActive else { return }
        stop()
        try start()
    }

    // MARK: - CoreAudio Setup

    private func createTapAndAggregate() throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = UUID()
        description.name = "FlexibleVolume-\(appName)"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var createdTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            Self.logger.error("AudioHardwareCreateProcessTap failed for \(self.appName, privacy: .public): OSStatus \(tapStatus)")
            throw AudioControlError.tapCreationFailed(tapStatus)
        }
        self.tapID = createdTapID
        self.tapDescription = description

        let tapUID = CoreAudioHAL.getCFStringProperty(
            objectID: createdTapID,
            selector: kAudioTapPropertyUID
        ) ?? description.uuid.uuidString

        let aggregateUID = "\(CoreAudioHAL.privateAggregateUIDPrefix)\(UUID().uuidString)"
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "FlexibleVolume (\(appName))",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: targetOutputDeviceUID,
            kAudioAggregateDeviceClockDeviceKey: targetOutputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: NSNumber(value: 1),
            kAudioAggregateDeviceIsStackedKey: NSNumber(value: 0),
            kAudioAggregateDeviceTapAutoStartKey: NSNumber(value: 1),
            kAudioAggregateDeviceSubDeviceListKey: [
                [
                    kAudioSubDeviceUIDKey: targetOutputDeviceUID
                ]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: NSNumber(value: 1)
                ]
            ]
        ]

        var createdAggregateID = AudioDeviceID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &createdAggregateID
        )
        guard aggStatus == noErr, createdAggregateID != kAudioObjectUnknown else {
            Self.logger.error("AudioHardwareCreateAggregateDevice failed for \(self.appName, privacy: .public): OSStatus \(aggStatus)")
            throw AudioControlError.aggregateCreationFailed(aggStatus)
        }
        self.aggregateDeviceID = createdAggregateID

        if let outFormat = CoreAudioHAL.streamFormat(for: createdAggregateID, scope: kAudioDevicePropertyScopeOutput),
           outFormat.mSampleRate > 0 {
            dspState.setSampleRate(outFormat.mSampleRate)
        } else if let tapFormat = CoreAudioHAL.tapFormat(for: createdTapID),
                  tapFormat.mSampleRate > 0 {
            dspState.setSampleRate(tapFormat.mSampleRate)
        }

        let state = self.dspState
        var createdProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(
            &createdProcID,
            createdAggregateID,
            nil
        ) { _, inInputData, _, outOutputData, _ in
            state.process(inputBufferList: inInputData, outputBufferList: outOutputData)
        }

        guard procStatus == noErr, let validProcID = createdProcID else {
            throw AudioControlError.osStatus(operation: "AudioDeviceCreateIOProcIDWithBlock", status: procStatus)
        }
        self.ioProcID = validProcID

        let startStatus = AudioDeviceStart(createdAggregateID, validProcID)
        guard startStatus == noErr else {
            throw AudioControlError.osStatus(operation: "AudioDeviceStart", status: startStatus)
        }
    }
}
