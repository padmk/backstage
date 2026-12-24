// An app in the background that opens a dialog asks for the user's attention, and its icon hops in the Dock until the dialog
// is closed. When an agent had it opened, nobody needs to come. macOS keeps the request as a value of the app, which another
// process may take back (macOS 27.3.1): the Dock then only ends the hop it is in. Making the app believe that it is active
// prevents nothing, and shows a hidden one.

import CoreFoundation
import Darwin

enum Attention {
  private typealias MakeNumber = @convention(c) (CFAllocator?, pid_t) -> Unmanaged<CFTypeRef>?
  private typealias CopyItem = @convention(c) (Int32, CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
  private typealias SetItem = @convention(c) (Int32, CFTypeRef, CFString, CFTypeRef, UnsafeMutableRawPointer?) -> OSStatus

  private static let makeNumber = lookUp("_LSASNCreateWithPid", as: MakeNumber.self, in: dlopen(nil, RTLD_NOW))
  private static let copyItem = lookUp("_LSCopyApplicationInformationItem", as: CopyItem.self, in: dlopen(nil, RTLD_NOW))
  private static let setItem = lookUp("_LSSetApplicationInformationItem", as: SetItem.self, in: dlopen(nil, RTLD_NOW))
  private static let currentSession: Int32 = -2
  private static var key: CFString { "LSWantsAttention" as CFString }

  static var isReachable: Bool { makeNumber != nil && copyItem != nil && setItem != nil }

  static func isAsked(by pid: pid_t) -> Bool {
    guard let copyItem, let number = makeNumber?(nil, pid)?.takeRetainedValue() else { return false }
    return copyItem(currentSession, number, key)?.takeRetainedValue() as? Bool == true
  }

  static func takeBack(from pid: pid_t) {
    guard let setItem, let number = makeNumber?(nil, pid)?.takeRetainedValue() else { return }
    _ = setItem(currentSession, number, key, kCFBooleanFalse, nil)
  }
}
