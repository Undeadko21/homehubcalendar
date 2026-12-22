import Carbon
import Foundation

extension Notification.Name {
    static let homeHubQuickEvent = Notification.Name("HomeHubQuickEvent")
}

/// Carbon регистрирует только это сочетание без доступа к остальной клавиатуре.
@MainActor
final class QuickHotKey: ObservableObject {
    static let shared = QuickHotKey()
    private var handler: EventHandlerRef?
    private var key: EventHotKeyRef?
    @Published private(set) var unavailable = false
    @Published var enabled = UserDefaults.standard.object(forKey: "quickHotKey") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "quickHotKey")
            register()
        }
    }

    func register() {
        unavailable = false
        if let key { UnregisterEventHotKey(key); self.key = nil }
        guard enabled else { return }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard result == noErr, id.signature == 0x48484351, id.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .homeHubQuickEvent, object: nil)
                }
                return noErr
            }, 1, &spec, nil, &handler)
            guard status == noErr else { unavailable = true; return }
        }
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(cmdKey | optionKey),
                                         EventHotKeyID(signature: 0x48484351, id: 1),
                                         GetApplicationEventTarget(), 0, &key)
        unavailable = status != noErr
    }
}
