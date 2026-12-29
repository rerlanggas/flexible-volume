import CoreAudio
import Foundation

/// Represents a physical or virtual macOS audio output device.
public struct OutputDevice: Identifiable, Hashable, Sendable {
    public let id: AudioDeviceID
    public let uid: String
    public let name: String
    public let transportType: UInt32
    public let isDefault: Bool
    public let supportsVolumeControl: Bool

    public init(
        id: AudioDeviceID,
        uid: String,
        name: String,
        transportType: UInt32,
        isDefault: Bool,
        supportsVolumeControl: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.isDefault = isDefault
        self.supportsVolumeControl = supportsVolumeControl
    }

    public var symbolName: String {
        switch transportType {
        case kAudioDeviceTransportTypeBuiltIn:
            let lowered = name.lowercased()
            if lowered.contains("headphone") || lowered.contains("external") {
                return "headphones"
            }
            return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            let lowered = name.lowercased()
            if lowered.contains("airpods max") {
                return "airpodsmax"
            } else if lowered.contains("airpods pro") {
                return "airpodspro"
            } else if lowered.contains("airpods") {
                return "airpods"
            }
            return "headphones"
        case kAudioDeviceTransportTypeUSB:
            return "cable.connector"
        case kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeHDMI:
            return "display"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplayaudio"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            return "waveform.circle"
        default:
            return "hifispeaker"
        }
    }
}

/// Raw CoreAudio process object returned from the HAL.
public struct AudioProcessInfo: Hashable, Sendable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let isRunning: Bool
    public let isRunningOutput: Bool

    public init(
        objectID: AudioObjectID,
        pid: pid_t,
        bundleIdentifier: String?,
        isRunning: Bool,
        isRunningOutput: Bool
    ) {
        self.objectID = objectID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.isRunning = isRunning
        self.isRunningOutput = isRunningOutput
    }
}

/// A logical user-facing application grouping one or more CoreAudio process objects
/// (for example, Google Chrome + Google Chrome Helper (Audio)).
public struct AudioAppGroup: Identifiable, Hashable, Sendable {
    /// Stable identifier (typically parent bundle ID, or fallback path/pid key).
    public let id: String
    public let name: String
    public let bundleIdentifier: String?
    public let appBundleURL: URL?
    public let rootPID: pid_t
    public let processObjectIDs: [AudioObjectID]
    public let pids: [pid_t]
    public let isPlayingAudio: Bool

    public init(
        id: String,
        name: String,
        bundleIdentifier: String?,
        appBundleURL: URL?,
        rootPID: pid_t,
        processObjectIDs: [AudioObjectID],
        pids: [pid_t],
        isPlayingAudio: Bool
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.appBundleURL = appBundleURL
        self.rootPID = rootPID
        self.processObjectIDs = processObjectIDs
        self.pids = pids
        self.isPlayingAudio = isPlayingAudio
    }
}

/// Persisted per-app volume and routing preference.
public struct AppVolumeSetting: Codable, Hashable, Sendable {
    /// Logical slider volume in `0.0...2.0` (`1.0` = 100% unity gain).
    public var volume: Float
    public var isMuted: Bool
    /// Optional output device UID override. `nil` follows the system default output device.
    public var preferredDeviceUID: String?

    public static let unity = AppVolumeSetting(volume: 1.0, isMuted: false, preferredDeviceUID: nil)

    public init(volume: Float = 1.0, isMuted: Bool = false, preferredDeviceUID: String? = nil) {
        self.volume = Self.clampVolume(volume)
        self.isMuted = isMuted
        self.preferredDeviceUID = preferredDeviceUID
    }

    public static func clampVolume(_ value: Float) -> Float {
        min(max(value, 0.0), 2.0)
    }

    /// True when this app requires an active Process Tap to modify audio gain, mute, or routing.
    public var requiresAudioTap: Bool {
        isMuted || abs(volume - 1.0) > 0.004 || preferredDeviceUID != nil
    }
}

/// Perceptual volume mapping and soft-clipping helpers shared between UI and DSP.
public enum GainCurve {
    /// Maps UI slider volume (`0.0...2.0`, where `1.0` is 100% unity) to linear amplitude gain.
    /// - `0.0...1.0` uses a perceptual power curve (`v^1.8`) so mid-slider feels balanced to human ears.
    /// - `1.0...2.0` applies clean boost up to `2.5x` (~+8 dB), paired with soft-clipping in DSP.
    public static func linearGain(forVolume volume: Float) -> Float {
        let clamped = AppVolumeSetting.clampVolume(volume)
        if clamped <= 0.0001 {
            return 0.0
        }
        if clamped <= 1.0 {
            return powf(clamped, 1.8)
        }
        // Boost range 1.0...2.0 -> linear gain 1.0...2.5
        return 1.0 + (clamped - 1.0) * 1.5
    }

    /// Soft-knee limiter applied only when boosting above unity to prevent harsh digital clipping.
    @inline(__always)
    public static func softClip(_ sample: Float) -> Float {
        let threshold: Float = 0.85
        let magnitude = abs(sample)
        if magnitude <= threshold {
            return sample
        }
        let excess = (magnitude - threshold) / (1.0 - threshold)
        let compressed = threshold + (1.0 - threshold) * tanhf(excess)
        return sample >= 0 ? compressed : -compressed
    }
}

public enum AudioControlError: Error, LocalizedError, Sendable {
    case osStatus(operation: String, status: OSStatus)
    case noDefaultOutputDevice
    case targetDeviceNotFound(String)
    case permissionDenied
    case tapCreationFailed(OSStatus)
    case aggregateCreationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case let .osStatus(operation, status):
            return "\(operation) failed (OSStatus \(status))"
        case .noDefaultOutputDevice:
            return "No active audio output device found."
        case let .targetDeviceNotFound(uid):
            return "Audio output device '\(uid)' is not connected."
        case .permissionDenied:
            return "System Audio Recording permission is required to control per-app volume."
        case let .tapCreationFailed(status):
            return "Failed to create CoreAudio Process Tap (OSStatus \(status)). Check System Audio Recording permission."
        case let .aggregateCreationFailed(status):
            return "Failed to create private Aggregate Audio Device (OSStatus \(status))."
        }
    }
}
