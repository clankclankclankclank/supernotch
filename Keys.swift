import Carbon

final class HotKeys {
  private var refs = [Int: EventHotKeyRef]()
  private var handler: EventHandlerRef?
  var action: (Int) -> Void = { _ in }
  init() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, ptr in
        guard let ptr else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x4746_5A31
        else { return OSStatus(eventNotHandledErr) }
        Unmanaged<HotKeys>.fromOpaque(ptr).takeUnretainedValue().action(Int(id.id))
        return noErr
      }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
  }
  func bind(_ id: Int, _ code: Int?, _ mods: Int = optionKey) -> Bool {
    var ref: EventHotKeyRef?
    if let code {
      guard handler != nil,
        RegisterEventHotKey(
          UInt32(code), UInt32(mods), EventHotKeyID(signature: 0x4746_5A31, id: UInt32(id)),
          GetApplicationEventTarget(), 0, &ref) == noErr
      else { return false }
    }
    if let old = refs[id] { UnregisterEventHotKey(old) }
    refs[id] = ref
    return true
  }
  deinit {
    for ref in refs.values { UnregisterEventHotKey(ref) }
    if let handler { RemoveEventHandler(handler) }
  }
}
