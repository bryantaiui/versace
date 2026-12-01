import Carbon
import Foundation

/// Stable IDs for the global shortcuts Versace registers (Sound only).
enum HotkeyID {
    static let soundCycleOutput: UInt32 = 1
    static let soundMicMute: UInt32 = 2
}

/// The ONE Carbon event handler for all global hotkeys. Carbon hotkeys need no Accessibility / Input Monitoring
/// permission, never see ordinary keystrokes, and cost nothing while idle.
///
/// Why central: a handler per feature would each get every hotkey press. This one only acts on Versace's own signature
/// and routes by ID; anything else is passed on (`eventNotHandledErr`).
final class HotkeyCenter {
    static let shared = HotkeyCenter()
    static let signature: OSType = 0x56525343        // 'VRSC'

    private var handlerRef: EventHandlerRef?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]

    var registeredIDs: Set<UInt32> { Set(actions.keys) }

    /// Register (or replace) a hotkey. Returns false if macOS refused it (e.g. another app owns that combination).
    @discardableResult
    func register(id: UInt32, keyCode: Int, modifiers: UInt32, action: @escaping () -> Void) -> Bool {
        unregister(id: id)
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(UInt32(keyCode), modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        actions[id] = action
        return true
    }

    func unregister(id: UInt32) {
        if let r = refs.removeValue(forKey: id) { UnregisterEventHotKey(r) }
        actions.removeValue(forKey: id)
    }

    func unregister(ids: [UInt32]) { ids.forEach { unregister(id: $0) } }

    /// Route a press to its action (called by the Carbon handler; also used by tests).
    func fire(id: UInt32) { actions[id]?() }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hk = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard st == noErr, hk.signature == HotkeyCenter.signature else { return OSStatus(eventNotHandledErr) }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { center.fire(id: hk.id) }
            return noErr
        }, 1, &spec, me, &handlerRef)
    }
}
