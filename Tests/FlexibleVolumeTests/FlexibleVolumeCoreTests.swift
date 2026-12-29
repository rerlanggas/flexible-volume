import CoreAudio
import FlexibleVolumeCore
import Foundation
import Testing

struct GainCurveTests {
    @Test func `unity and endpoints map accurately`() {
        #expect(GainCurve.linearGain(forVolume: 0.0) == 0.0)
        #expect(abs(GainCurve.linearGain(forVolume: 1.0) - 1.0) < 0.0001)
        #expect(abs(GainCurve.linearGain(forVolume: 2.0) - 2.5) < 0.0001)
        #expect(GainCurve.linearGain(forVolume: -0.5) == 0.0)
        #expect(abs(GainCurve.linearGain(forVolume: 5.0) - 2.5) < 0.0001)
    }

    @Test func `gain curve is strictly monotonic`() {
        var previous: Float = -1.0
        for step in 0...200 {
            let volume = Float(step) / 100.0
            let gain = GainCurve.linearGain(forVolume: volume)
            #expect(gain > previous)
            previous = gain
        }
    }

    @Test func `soft clip is transparent below threshold and bounded above`() {
        #expect(GainCurve.softClip(0.5) == 0.5)
        #expect(GainCurve.softClip(-0.8) == -0.8)
        #expect(GainCurve.softClip(1.5) < 1.0)
        #expect(GainCurve.softClip(1.5) > 0.85)
        #expect(GainCurve.softClip(10.0) <= 1.0)
        #expect(abs(GainCurve.softClip(-2.0) + GainCurve.softClip(2.0)) < 0.0001)
    }
}

struct AppVolumeSettingTests {
    @Test func `requiresAudioTap only when volume, mute, or routing differs from default`() {
        #expect(!AppVolumeSetting.unity.requiresAudioTap)
        #expect(AppVolumeSetting(volume: 0.5, isMuted: false).requiresAudioTap)
        #expect(AppVolumeSetting(volume: 1.4, isMuted: false).requiresAudioTap)
        #expect(AppVolumeSetting(volume: 1.0, isMuted: true).requiresAudioTap)
        #expect(AppVolumeSetting(volume: 1.0, isMuted: false, preferredDeviceUID: "AirPods-UID").requiresAudioTap)
    }
}

struct ProcessAppResolverTests {
    @Test(arguments: [
        (
            "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/130.0/Helpers/Google Chrome Helper (Audio).app/Contents/MacOS/Google Chrome Helper (Audio)",
            "/Applications/Google Chrome.app"
        ),
        (
            "/Applications/Spotify.app/Contents/Frameworks/Spotify Helper.app/Contents/MacOS/Spotify Helper",
            "/Applications/Spotify.app"
        ),
        (
            "/Applications/Discord.app/Contents/Frameworks/Discord Helper (Renderer).app/Contents/MacOS/Discord Helper (Renderer)",
            "/Applications/Discord.app"
        ),
        (
            "/usr/local/bin/mpv",
            nil
        )
    ])
    func `extracts outermost app bundle path`(executablePath: String, expected: String?) {
        #expect(ProcessAppResolver.extractOutermostAppBundlePath(from: executablePath) == expected)
    }

    @Test func `matches helper bundle IDs to running parent apps`() {
        let running: Set<String> = [
            "com.google.Chrome",
            "com.spotify.client",
            "com.apple.Safari",
            "org.mozilla.firefox",
            "com.hnc.Discord"
        ]

        #expect(ProcessAppResolver.matchParentBundleID(for: "com.google.Chrome.helper.audio", runningRegularBundleIDs: running) == "com.google.Chrome")
        #expect(ProcessAppResolver.matchParentBundleID(for: "com.spotify.client.helper", runningRegularBundleIDs: running) == "com.spotify.client")
        #expect(ProcessAppResolver.matchParentBundleID(for: "com.apple.WebKit.GPU", runningRegularBundleIDs: running) == "com.apple.Safari")
        #expect(ProcessAppResolver.matchParentBundleID(for: "org.mozilla.plugincontainer", runningRegularBundleIDs: running) == "org.mozilla.firefox")
        #expect(ProcessAppResolver.matchParentBundleID(for: "com.hnc.Discord.helper.Renderer", runningRegularBundleIDs: running) == "com.hnc.Discord")
        #expect(ProcessAppResolver.matchParentBundleID(for: "com.unknown.app", runningRegularBundleIDs: running) == nil)
    }
}

struct TapDSPTests {
    @Test func `interleaved stereo scales smoothly and mutes cleanly`() {
        let frames = 256
        let channels = 2
        var input = Array(repeating: Float(0.5), count: frames * channels)
        var output = Array(repeating: Float(0.0), count: frames * channels)

        let dsp = TapDSPState(initialLinearGain: 0.5, isMuted: false, sampleRate: 48_000)

        input.withUnsafeMutableBytes { inRaw in
            output.withUnsafeMutableBytes { outRaw in
                var inList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(inRaw.count),
                        mData: inRaw.baseAddress
                    )
                )
                var outList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(outRaw.count),
                        mData: outRaw.baseAddress
                    )
                )
                dsp.process(inputBufferList: &inList, outputBufferList: &outList)
            }
        }

        // Initial gain is already 0.5 so 0.5 * 0.5 == 0.25
        #expect(abs(output[0] - 0.25) < 0.001)
        #expect(abs(output[output.count - 1] - 0.25) < 0.001)
        #expect(dsp.meterLevel > 0.05)

        // Mute directly and verify output drains to 0
        let mutedDSP = TapDSPState(initialLinearGain: 1.0, isMuted: true, sampleRate: 48_000)
        input.withUnsafeMutableBytes { inRaw in
            output.withUnsafeMutableBytes { outRaw in
                var inList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(inRaw.count),
                        mData: inRaw.baseAddress
                    )
                )
                var outList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(outRaw.count),
                        mData: outRaw.baseAddress
                    )
                )
                mutedDSP.process(inputBufferList: &inList, outputBufferList: &outList)
            }
        }

        #expect(output.allSatisfy { $0 == 0.0 })
    }

    @Test func `boost applies soft clipping and keeps output within valid range`() {
        let frames = 128
        let channels = 2
        var input = Array(repeating: Float(0.8), count: frames * channels)
        var output = Array(repeating: Float(0.0), count: frames * channels)

        let dsp = TapDSPState(initialLinearGain: 2.5, isMuted: false, sampleRate: 48_000)

        input.withUnsafeMutableBytes { inRaw in
            output.withUnsafeMutableBytes { outRaw in
                var inList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(inRaw.count),
                        mData: inRaw.baseAddress
                    )
                )
                var outList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(outRaw.count),
                        mData: outRaw.baseAddress
                    )
                )
                dsp.process(inputBufferList: &inList, outputBufferList: &outList)
            }
        }

        // 0.8 * 2.5 = 2.0 before soft clip; after soft clip must stay > 0.85 and <= 1.0
        #expect(output.allSatisfy { $0 > 0.85 && $0 <= 1.0 })
    }

    @Test func `stereo tap routes cleanly into 4-channel interleaved hardware output`() {
        let frames = 64
        var input = Array(repeating: Float(0.4), count: frames * 2)
        var output = Array(repeating: Float(99.0), count: frames * 4)

        let dsp = TapDSPState(initialLinearGain: 1.0, isMuted: false, sampleRate: 48_000)

        input.withUnsafeMutableBytes { inRaw in
            output.withUnsafeMutableBytes { outRaw in
                var inList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2,
                        mDataByteSize: UInt32(inRaw.count),
                        mData: inRaw.baseAddress
                    )
                )
                var outList = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 4,
                        mDataByteSize: UInt32(outRaw.count),
                        mData: outRaw.baseAddress
                    )
                )
                dsp.process(inputBufferList: &inList, outputBufferList: &outList)
            }
        }

        for frame in 0..<frames {
            #expect(abs(output[frame * 4 + 0] - 0.4) < 0.001)
            #expect(abs(output[frame * 4 + 1] - 0.4) < 0.001)
            #expect(output[frame * 4 + 2] == 0.0)
            #expect(output[frame * 4 + 3] == 0.0)
        }
    }
}

struct AppSettingsStoreTests {
    @Test func `persists non-default app settings and strips unity defaults`() {
        let suiteName = "com.flexiblevolume.tests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let store = AppSettingsStore(suiteName: suiteName)
        let saved: [String: AppVolumeSetting] = [
            "com.spotify.client": AppVolumeSetting(volume: 0.35, isMuted: false),
            "com.google.Chrome": AppVolumeSetting(volume: 1.25, isMuted: false),
            "com.apple.Music": .unity
        ]

        store.save(saved)
        let loaded = store.load()

        #expect(loaded.count == 2)
        #expect(loaded["com.spotify.client"]?.volume == 0.35)
        #expect(loaded["com.google.Chrome"]?.volume == 1.25)
        #expect(loaded["com.apple.Music"] == nil)
    }
}

struct BrowserTabTests {
    @Test func `matches reported Chromium bundle ID to exact app or single Chromium fallback`() {
        let chrome = AudioAppGroup(
            id: "com.google.Chrome",
            name: "Google Chrome",
            bundleIdentifier: "com.google.Chrome",
            appBundleURL: nil,
            rootPID: 100,
            processObjectIDs: [10],
            pids: [100],
            isPlayingAudio: true
        )
        let arc = AudioAppGroup(
            id: "company.thebrowser.Browser",
            name: "Arc",
            bundleIdentifier: "company.thebrowser.Browser",
            appBundleURL: nil,
            rootPID: 200,
            processObjectIDs: [20],
            pids: [200],
            isPlayingAudio: true
        )
        let spotify = AudioAppGroup(
            id: "com.spotify.client",
            name: "Spotify",
            bundleIdentifier: "com.spotify.client",
            appBundleURL: nil,
            rootPID: 300,
            processObjectIDs: [30],
            pids: [300],
            isPlayingAudio: true
        )

        #expect(SupportedBrowserRegistry.matchAppGroupID(forReportedBundleID: "com.google.Chrome", availableApps: [chrome, spotify]) == "com.google.Chrome")
        // Arc masquerading as Chrome attaches unambiguously when only Arc is running
        #expect(SupportedBrowserRegistry.matchAppGroupID(forReportedBundleID: "com.google.Chrome", availableApps: [arc, spotify]) == "company.thebrowser.Browser")
        // Non-browser apps never match
        #expect(SupportedBrowserRegistry.matchAppGroupID(forReportedBundleID: "com.google.Chrome", availableApps: [spotify]) == nil)
    }

    @Test func `encodes and decodes browser bridge messages cleanly`() throws {
        let inboundJSON = """
        {
          "type": "tabs_update",
          "browserId": "chrome",
          "browserName": "Google Chrome",
          "browserBundleId": "com.google.Chrome",
          "tabs": [
            {
              "tabId": 42,
              "windowId": 1,
              "title": "Meet - Daily Standup",
              "url": "https://meet.google.com/abc-defg-hij",
              "domain": "meet.google.com",
              "audible": true,
              "isMediaSite": true,
              "volume": 1.2,
              "isMuted": false
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(BrowserBridgeInboundMessage.self, from: Data(inboundJSON.utf8))
        #expect(decoded.type == "tabs_update")
        #expect(decoded.tabs?.count == 1)
        #expect(decoded.tabs?.first?.tabId == 42)
        #expect(decoded.tabs?.first?.audible == true)

        let outbound = BrowserBridgeOutboundMessage.setTabVolume(tabId: 42, volume: 0.3, isMuted: false)
        let encoded = try JSONEncoder().encode(outbound)
        let roundTripped = try JSONDecoder().decode(BrowserBridgeOutboundMessage.self, from: encoded)
        #expect(roundTripped.type == "set_tab_volume")
        #expect(roundTripped.tabId == 42)
        #expect(roundTripped.volume == 0.3)
        #expect(roundTripped.isMuted == false)
    }

    @Test func `tab volume setting clamps range and detects modification`() {
        #expect(!BrowserTabVolumeSetting.unity.isModified)
        #expect(BrowserTabVolumeSetting(volume: 0.25, isMuted: false).isModified)
        #expect(BrowserTabVolumeSetting(volume: 1.0, isMuted: true).isModified)
        #expect(BrowserTabVolumeSetting(volume: 5.0, isMuted: false).volume == 2.0)
        #expect(BrowserTabVolumeSetting(volume: -1.0, isMuted: false).volume == 0.0)
    }
}
