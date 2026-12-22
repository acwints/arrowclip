import Carbon.HIToolbox
import Foundation

/// System-wide shortcuts through Carbon's `RegisterEventHotKey`, which needs no Accessibility or
/// Input Monitoring permission. A registered shortcut is consumed: other apps do not receive it.
@MainActor
final class Hotkeys {
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var handler: EventHandlerRef?
    private static let signature: OSType = 0x43484C4B // "CHLK"

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let hotkeys = Unmanaged<Hotkeys>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { hotkeys.actions[id.id]?() }
            return noErr
        }, 1, &spec, me, &handler)
    }

    /// `keyCode` is a virtual key code (`kVK_ANSI_A`), `modifiers` Carbon flags (`optionKey | shiftKey`).
    func register(id: UInt32, keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Log.write("hotkey \(id): registration failed (\(status))")
            return
        }
        refs[id] = ref
        actions[id] = action
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        actions[id] = nil
    }
}
