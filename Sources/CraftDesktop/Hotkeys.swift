import Carbon.HIToolbox

final class Hotkeys {
    private var handler: EventHandlerRef?
    private var references: [EventHotKeyRef] = []
    private let invoke: (UInt32) -> Void

    init(_ invoke: @escaping (UInt32) -> Void) {
        self.invoke = invoke
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var value = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &value)
            guard status == noErr, value.signature == 0x43434654 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<Hotkeys>.fromOpaque(context).takeUnretainedValue().invoke(value.id)
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ key: Int, id: UInt32) -> Bool {
        guard handler != nil else { return false }
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        let identifier = EventHotKeyID(signature: 0x43434654, id: id)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key), modifiers, identifier, GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references.append(reference)
        return true
    }

    deinit {
        for reference in references { UnregisterEventHotKey(reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
