import Foundation
import ServiceManagement
import XPC

/// "Fix Mac keys": for an F99 stuck in Windows mode (Fn + W pressed by
/// accident, and Fn + E doesn't bring it back). In Windows mode the keyboard
/// sends Win where a Mac expects ⌥ and Alt where it expects ⌘, and brightness
/// keys macOS ignores. This asks macOS to remap the F99's keys, for the F99
/// only, the same way `hidutil` does:
///
/// - Win and Alt swap, on both sides, so ⌘ sits next to the space bar.
/// - Brightness down / up (consumer usages 0x70 / 0x6F) become F14 / F15,
///   which macOS uses for display brightness.
///
/// macOS forgets the remap when the keyboard is unplugged, so a small
/// background helper (this app run with `--mac-keys`, started by launchd when
/// the F99's USB device appears) puts it back, even while the app is closed.
enum MacKeys {
    static let agentPlist = "local.f99mood.mackeys.plist"
    static let helperFlag = "--mac-keys"

    /// (from, to) HID usages, as `hidutil` writes them: page << 32 | usage.
    static let mapping: [(UInt64, UInt64)] = [
        (0x7_0000_00E3, 0x7_0000_00E2), // left Win -> left Alt (⌥)
        (0x7_0000_00E2, 0x7_0000_00E3), // left Alt -> left Win (⌘)
        (0x7_0000_00E7, 0x7_0000_00E6), // right Win -> right Alt
        (0x7_0000_00E6, 0x7_0000_00E7), // right Alt -> right Win
        (0xC_0000_0070, 0x7_0000_0069), // brightness down -> F14
        (0xC_0000_006F, 0x7_0000_006A), // brightness up -> F15
    ]

    /// The `hidutil property --set` argument that turns the fix on or off.
    static func hidutilValue(_ on: Bool) -> String {
        let entries = on ? mapping.map { from, to in
            String(format: "{\"HIDKeyboardModifierMappingSrc\":0x%llX,\"HIDKeyboardModifierMappingDst\":0x%llX}", from, to)
        } : []
        return "{\"UserKeyMapping\":[" + entries.joined(separator: ",") + "]}"
    }

    static var matching: String {
        String(format: "{\"VendorID\":0x%x,\"ProductID\":0x%x}", F99.vendorID, F99.productID)
    }

    /// Remap (or stop remapping) the F99's keys now. Only the wired F99 is
    /// touched; other keyboards keep their keys. Returns false if `hidutil`
    /// failed.
    @discardableResult
    static func apply(_ on: Bool) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        p.arguments = ["property", "--matching", matching, "--set", hidutilValue(on)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    // MARK: The background helper

    static var agent: SMAppService { SMAppService.agent(plistName: agentPlist) }

    /// The user still has to allow the helper under Login Items.
    static var needsApproval: Bool { agent.status == .requiresApproval }

    /// Register or remove the helper. Returns an error message if macOS refused.
    static func setHelper(_ on: Bool) -> String? {
        do {
            if on {
                // Waiting for approval is already registered; registering
                // again would only ask again.
                if agent.status != .enabled && agent.status != .requiresApproval { try agent.register() }
            } else if agent.status != .notRegistered {
                try agent.unregister()
            }
            return nil
        } catch {
            return "macOS didn't allow the helper that keeps the fix after you replug the keyboard: \(error.localizedDescription)"
        }
    }

    /// `F99Mood --mac-keys`, run by launchd when the F99 is plugged in.
    static func runHelper() -> Never {
        // Take launchd's "device appeared" event; a job that leaves it
        // unread is started again and again while the keyboard is plugged in.
        xpc_set_event_stream_handler("com.apple.iokit.matching", DispatchQueue.main) { _ in }
        // The keyboard's key interfaces show up a moment after the USB
        // device itself, so apply once they should be there, and once more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { apply(true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { apply(true); exit(0) }
        dispatchMain()
    }
}
