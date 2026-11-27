import Carbon
import Foundation

/// Automatically switches the macOS keyboard input source to ASCII (ABC / U.S.) when focusing
/// mirrored Android windows, and restores the previous CJK input source when returning to Mac apps.
/// Uses Carbon's public `TISSelectInputSource` API (no macOS Accessibility permission required).
public enum MacInputSourceService {
    private static let preferredAsciiIDs = [
        "com.apple.keylayout.ABC",
        "com.apple.keylayout.US",
        "com.apple.keylayout.USExtended",
        "com.apple.keylayout.British"
    ]

    /// Pure helper for unit tests: identifies standard ASCII keyboard layout IDs.
    public static func isAsciiLayoutID(_ id: String) -> Bool {
        let lower = id.lowercased()
        if lower.hasPrefix("com.apple.keylayout.") {
            // Exclude non-Latin Apple layouts if any; ABC / US / British / Australian / Canadian are ASCII
            return lower.contains(".abc")
                || lower.hasSuffix(".us")
                || lower.contains(".usextended")
                || lower.contains(".british")
                || lower.contains(".australian")
                || lower.contains(".canadian")
                || lower.contains(".colemak")
                || lower.contains(".dvorak")
        }
        return false
    }

    public static func currentInputSourceID() -> String? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return nil
        }
        return inputSourceID(of: current)
    }

    /// Switches to an ASCII keyboard layout if the current input source is not ASCII-capable.
    /// Returns the previously active input source ID so callers can restore it later, or `nil` if no switch was needed.
    @discardableResult
    public static func switchToAsciiIfNeeded() -> String? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let currentID = inputSourceID(of: current) else {
            return nil
        }

        if isAsciiLayoutSource(current, id: currentID) {
            return nil
        }

        for targetID in preferredAsciiIDs {
            if selectInputSource(byID: targetID) {
                return currentID
            }
        }

        // Fallback: pick the first selectable ASCII-capable keyboard layout
        let filter = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as Any,
            kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as Any,
            kTISPropertyInputSourceIsASCIICapable as String: true,
            kTISPropertyInputSourceIsSelectCapable as String: true
        ] as CFDictionary

        if let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
           let first = list.first {
            if TISSelectInputSource(first) == noErr {
                return currentID
            }
        }

        return nil
    }

    @discardableResult
    public static func restoreInputSource(id: String) -> Bool {
        selectInputSource(byID: id)
    }

    @discardableResult
    public static func selectInputSource(byID id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
              let target = list.first else {
            return false
        }
        return TISSelectInputSource(target) == noErr
    }

    private static func inputSourceID(of source: TISInputSource) -> String? {
        guard let rawPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(rawPtr).takeUnretainedValue() as String
    }

    private static func isAsciiLayoutSource(_ source: TISInputSource, id: String) -> Bool {
        if isAsciiLayoutID(id) {
            return true
        }
        guard let typePtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceType),
              let asciiPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else {
            return false
        }
        let typeStr = Unmanaged<CFString>.fromOpaque(typePtr).takeUnretainedValue() as String
        let isAscii = Unmanaged<CFBoolean>.fromOpaque(asciiPtr).takeUnretainedValue() == kCFBooleanTrue
        return typeStr == (kTISTypeKeyboardLayout as String) && isAscii
    }
}
