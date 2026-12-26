import CoreAudio
import SwiftUI

/// F-069. Pick which device plays sound.
enum AudioOutputAction: ActionFeature {
    struct Device: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
    }

    static var actions: [ActionItem] {
        [.native("audio.output", "Switch Audio Output",
                 "Choose speakers, headphones or a monitor",
                 icon: "hifispeaker.2.fill", color: "#14b8a6",
                 keywords: ["audio output", "speakers", "headphones", "sound device"])]
    }

    static func run(_ id: String, _ context: ActionContext) async {
        let devices = outputDevices()
        guard !devices.isEmpty else { return context.finish(false, "No output devices found.") }
        let current = defaultOutput()
        ActionPanel.show("Audio output") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(devices) { device in
                    Button {
                        _ = setDefaultOutput(device.id)
                        ActionPanel.close()
                    } label: {
                        Label(device.name, systemImage: device.id == current ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(.plain)
                }
            }.frame(width: 280, alignment: .leading)
        }
        context.finish(true, "Choose a device in the panel.")
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func outputDevices() -> [Device] {
        var list = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &list, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0
            else { return nil }
            var nameAddress = address(kAudioObjectPropertyName)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &nameSize, &name) == noErr,
                  let value = name?.takeRetainedValue() else { return nil }
            return Device(id: id, name: value as String)
        }
    }

    static func defaultOutput() -> AudioDeviceID {
        var property = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &id)
        return id
    }

    static func setDefaultOutput(_ device: AudioDeviceID) -> Bool {
        var property = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = device
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }
}
