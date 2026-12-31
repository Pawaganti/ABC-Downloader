import AppKit
import Carbon.HIToolbox

// Register only one key combination. No event tap, key logging or polling.
final class ParseShortcut {
    private var handler: EventHandlerRef?
    private var key: EventHotKeyRef?
    private var action: (() -> Void)?
    private static let signature: OSType = 0x41424344

    @discardableResult
    func set(_ enabled: Bool, action: @escaping () -> Void) -> Bool {
        stop()
        guard enabled else { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let event, let user else { return OSStatus(eventNotHandledErr) }
            var data = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &data) == noErr,
                data.signature == ParseShortcut.signature, data.id == 1 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<ParseShortcut>.fromOpaque(user).takeUnretainedValue()
            owner.action?()
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr,
            RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey),
                EventHotKeyID(signature: Self.signature, id: 1), GetApplicationEventTarget(), 0, &key) == noErr
        else { stop(); return false }
        self.action = action
        return true
    }
    func stop() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
        action = nil
    }
    deinit { stop() }

    static func links(in input: String) -> String {
        let tokens = input.prefix(100000).split(whereSeparator: \.isWhitespace)
        var found = Set<String>()
        return tokens.compactMap { token -> String? in
            let s = String(token)
            guard validWeb(s) != nil || (s.hasPrefix("magnet:?xt=urn:bt") && URL(string: s) != nil),
                found.insert(s).inserted else { return nil }
            return s
        }.prefix(100).joined(separator: "\n")
    }
}
