import AppKit
import Carbon.HIToolbox
import IslandCore

/// Adayı ve sekmeleri klavyeden açan genel kısayollar (varsayılan: ⌃⌥⌘I).
///
/// Carbon `RegisterEventHotKey` hâlâ macOS'un global kısayol için önerilen API'sidir: Erişilebilirlik
/// izni gerektirmez, her tuş vuruşunu dinlemez; sistem yalnızca kayıtlı bileşimlerde bizi çağırır.
@MainActor
@Observable
final class HotKeyService {
    enum Problem: Equatable {
        /// Aynı bileşim OpenIsland'de başka bir işe atanmış.
        case duplicate(ShortcutAction)
        /// macOS'un etkin bir klavye kısayolu.
        case system
        /// Sistem kaydı reddetti (başka bir uygulama bileşimi ayırmış).
        case unavailable
    }

    /// Kaydedilemeyen ya da çakışan kısayollar; Ayarlar'da gösterilir.
    private(set) var problems: [ShortcutAction: Problem] = [:]
    @ObservationIgnored var onPressed: ((ShortcutAction) -> Void)?
    @ObservationIgnored private var registered: [UInt32: (action: ShortcutAction, shortcut: KeyShortcut, ref: EventHotKeyRef)] = [:]
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private var requested: [ShortcutAction: KeyShortcut] = [:]
    @ObservationIgnored private var nextID: UInt32 = 1
    @ObservationIgnored private var suspended = false

    /// Yalnız değişen kayıtlar yenilenir.
    func apply(_ shortcuts: [ShortcutAction: KeyShortcut]) {
        guard shortcuts != requested || (registered.isEmpty && !shortcuts.isEmpty) else { return }
        requested = shortcuts
        if !suspended { reconcile() }
    }

    /// Ayarlar'da yeni bileşim dinlenirken kayıtlar bırakılır; yoksa basılan mevcut kısayol alana ulaşmaz.
    func setSuspended(_ value: Bool) {
        guard suspended != value else { return }
        suspended = value
        value ? unregisterAll() : reconcile()
    }

    func stop() {
        requested = [:]
        unregisterAll()
    }

    private func reconcile() {
        for (id, entry) in registered where requested[entry.action] != entry.shortcut {
            UnregisterEventHotKey(entry.ref)
            registered[id] = nil
        }
        var found: [ShortcutAction: Problem] = [:]
        var owners: [KeyShortcut: ShortcutAction] = [:]
        let system = requested.isEmpty ? [] : Self.systemShortcuts()
        for action in ShortcutAction.all {
            guard let shortcut = requested[action] else { continue }
            if let owner = owners[shortcut] { found[action] = .duplicate(owner); continue }
            owners[shortcut] = action
            if !registered.values.contains(where: { $0.action == action }), !register(action, shortcut) { found[action] = .unavailable }
            else if system.contains(shortcut) { found[action] = .system }
        }
        if registered.isEmpty { removeHandler() }
        if problems != found { problems = found }
    }

    private func register(_ action: ShortcutAction, _ shortcut: KeyShortcut) -> Bool {
        installHandler()
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers.rawValue,
                                         EventHotKeyID(signature: OSType(0x4F49_534C), id: id), // "OISL"
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        registered[id] = (action, shortcut, ref)
        return true
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                    MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr else { return OSStatus(eventNotHandledErr) }
            let id = identifier.id
            let service = Unmanaged<HotKeyService>.fromOpaque(context).takeUnretainedValue()
            // Carbon olayları ana iş parçacığında, uygulama olay döngüsünde gelir.
            MainActor.assumeIsolated {
                if let action = service.registered[id]?.action { service.onPressed?(action) }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func unregisterAll() {
        registered.values.forEach { UnregisterEventHotKey($0.ref) }
        registered.removeAll()
        removeHandler()
    }

    private func removeHandler() {
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    /// macOS'un (Sistem Ayarları › Klavye Kısayolları) etkin kısayolları.
    static func systemShortcuts() -> Set<KeyShortcut> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int, (0..<0xFFFF).contains(code),
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return KeyShortcut(keyCode: UInt32(code), modifiers: .init(rawValue: UInt32(truncatingIfNeeded: modifiers)))
        })
    }
}

extension KeyShortcut {
    @MainActor init?(event: NSEvent) {
        var modifiers: Modifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        guard isAllowed else { return nil }
    }

    /// "⌃⌥⌘I": harf, etkin klavye düzeninden okunur (Türkçe Q'da da doğru görünür).
    @MainActor var displayText: String {
        modifiers.symbols + (Self.specialKeyName(keyCode) ?? Self.character(for: keyCode) ?? "Tuş \(keyCode)")
    }

    @MainActor private static func character(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text.uppercased(with: Locale(identifier: "tr_TR"))
    }
}

/// Adadan açılan sistem arayüzleri (Quick Look, dosya seçici, AirDrop sayfası, bağlantı iletişim kutusu)
/// görünürken adanın kapanmasını geçici olarak engelleyen sayaç.
@MainActor
final class IslandHold {
    var onChange: ((Bool) -> Void)?
    private var count = 0

    var isHeld: Bool { count > 0 }

    func begin() {
        count += 1
        if count == 1 { onChange?(true) }
    }

    func end() {
        guard count > 0 else { return }
        count -= 1
        if count == 0 { onChange?(false) }
    }

    /// Senkron modal çalıştırmalar için (NSOpenPanel, NSAlert).
    func during<T>(_ work: () -> T) -> T {
        begin()
        defer { end() }
        return work()
    }
}
