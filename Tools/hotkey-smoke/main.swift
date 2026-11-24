// Optional Carbon integration check. Registers one rare shortcut only for this process, then releases it.
// Synthesized Carbon events verify dispatch; this does not establish physical invocation from another app.
import AppKit
import Carbon.HIToolbox

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
var checks = 0
func require(_ value: Bool, _ message: String) {
    guard value else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    checks += 1
}
func pump() { let end = Date().addingTimeInterval(0.1); while Date() < end { _ = RunLoop.main.run(mode: .default, before: end) } }
MainActor.assumeIsolated {
    var actions = 0
    let owner = GlobalHotKey { actions += 1 }
    let key = QuickWindowHotKey.custom(try! RecordedHotKey(keyCode: 90,
        modifiers: RecordedHotKey.allowedModifiers, label: "F20"))
    owner.register(key)
    guard owner.status == .registered else {
        print("UNAVAILABLE: Carbon registration: \(owner.status)"); exit(2)
    }
    require(owner.status == .registered, "custom physical shortcut registers")
    var other: EventHotKeyRef?
    let duplicate = RegisterEventHotKey(90, RecordedHotKey.allowedModifiers, EventHotKeyID(signature: 0x5445_5354, id: 7), GetApplicationEventTarget(), 0, &other)
    if let other { UnregisterEventHotKey(other) }
    require(duplicate == OSStatus(eventHotKeyExistsErr), "duplicate key reports system conflict")
    func deliver(signature: OSType = 0x464C_524C, id: UInt32) {
        var event: EventRef?
        require(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), 0, &event) == noErr, "event created")
        var identity = EventHotKeyID(signature: signature, id: id)
        SetEventParameter(event!, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &identity)
        _ = SendEventToEventTarget(event!, GetApplicationEventTarget())
        ReleaseEvent(event!)
    }
    deliver(id: 1); pump()
    require(actions == 1, "current registration invokes action")
    deliver(signature: 0x5445_5354, id: 1); pump()
    require(actions == 1, "foreign registration never invokes action")
    deliver(id: 1)
    owner.register(.off)
    pump()
    require(actions == 1 && owner.status == .off, "queued event cannot fire after unregister")
    owner.register(key)
    require(owner.status == .registered, "unregistered key can be registered again")
    deliver(id: 1); pump()
    require(actions == 1, "old registration event cannot invoke replacement")
    deliver(id: 3); pump()
    require(actions == 2, "replacement registration invokes action")
    owner.unregister()
    require(RegisterEventHotKey(90, RecordedHotKey.allowedModifiers, EventHotKeyID(signature: 0x5445_5354, id: 8), GetApplicationEventTarget(), 0, &other) == noErr, "final cleanup releases system registration")
    if let other { UnregisterEventHotKey(other) }
}
print("HOTKEY OK: \(checks) checks")
