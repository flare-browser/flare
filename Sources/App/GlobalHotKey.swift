import AppKit
import Carbon.HIToolbox

/// One system-wide shortcut registered with the Carbon hot-key service, which works while other apps are active
/// and needs no Accessibility permission. Registering again replaces the previous shortcut.
@MainActor
final class GlobalHotKey {
    enum Status: Equatable {
        case off
        case registered
        /// Another app (or macOS) already owns the combination, or registration failed for another reason.
        case unavailable(String)
    }

    private(set) var status = Status.off
    private var reference: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var generation: UInt32 = 0
    private let action: () -> Void
    private static let signature: OSType = 0x464C_524C // "FLRL"

    init(action: @escaping () -> Void) { self.action = action }

    func register(_ key: QuickWindowHotKey) {
        unregister()
        generation &+= 1
        guard let (keyCode, modifiers) = key.registration else { status = .off; return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                      id.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
                let deliveredID = id.id
                DispatchQueue.main.async { [weak owner] in MainActor.assumeIsolated {
                    guard let owner, owner.reference != nil, owner.generation == deliveredID else { return }
                    owner.action()
                } }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard installed == noErr else { status = .unavailable("Flare couldn’t listen for shortcuts (error \(installed))."); return }
        }
        let id = EventHotKeyID(signature: Self.signature, id: generation)
        let result = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &reference)
        switch result {
        case noErr: status = .registered
        case OSStatus(eventHotKeyExistsErr): status = .unavailable("\(key.title) is already used by another app or by macOS. Choose another shortcut.")
        default: status = .unavailable("\(key.title) couldn’t be registered (error \(result)).")
        }
    }

    func unregister() {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        status = .off
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
