import AppKit
import Foundation

/// Android KeyEvent actions matching `<android/input.h>`.
public enum AndroidKeyEventAction: UInt8, Sendable {
    case down = 0
    case up = 1
}

/// Android MotionEvent actions matching `<android/input.h>`.
public enum AndroidMotionEventAction: UInt8, Sendable {
    case down = 0
    case up = 1
    case move = 2
    case cancel = 3
    case hoverMove = 7
    case scroll = 8
    case buttonPress = 11
    case buttonRelease = 12
}

/// Android MotionEvent button flags matching `<android/input.h>`.
public struct AndroidMotionButtons: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let none = AndroidMotionButtons([])
    public static let primary = AndroidMotionButtons(rawValue: 1 << 0)
    public static let secondary = AndroidMotionButtons(rawValue: 1 << 1)
    public static let tertiary = AndroidMotionButtons(rawValue: 1 << 2)
}

/// Android MetaState flags matching `<android/input.h>`.
public struct AndroidMetaState: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let none = AndroidMetaState([])
    public static let shiftOn = AndroidMetaState(rawValue: 0x01)
    public static let altOn = AndroidMetaState(rawValue: 0x02)
    public static let ctrlOn = AndroidMetaState(rawValue: 0x1000)
    public static let metaOn = AndroidMetaState(rawValue: 0x10000)

    public static func from(_ flags: NSEvent.ModifierFlags) -> AndroidMetaState {
        var result: AndroidMetaState = []
        if flags.contains(.shift) { result.insert(.shiftOn) }
        if flags.contains(.option) { result.insert(.altOn) }
        if flags.contains(.control) { result.insert(.ctrlOn) }
        if flags.contains(.command) { result.insert(.ctrlOn) }
        return result
    }
}

/// Subset of Android KeyCodes used for navigation, shortcuts, media, and keyboard mapping.
public enum AndroidKeyCode: UInt32, Sendable {
    case home = 3
    case back = 4
    case dpadUp = 19
    case dpadDown = 20
    case dpadLeft = 21
    case dpadRight = 22
    case dpadCenter = 23
    case volumeUp = 24
    case volumeDown = 25
    case power = 26
    case a = 29
    case c = 31
    case v = 50
    case x = 52
    case z = 54
    case tab = 61
    case space = 62
    case enter = 66
    case del = 67
    case mediaPlayPause = 85
    case mediaNext = 87
    case mediaPrevious = 88
    case pageUp = 92
    case pageDown = 93
    case escape = 111
    case forwardDel = 112
    case moveHome = 122
    case moveEnd = 123
    case volumeMute = 164
    case appSwitch = 187
    case sleep = 223
    case wakeup = 224
    case cut = 277
    case copy = 278
    case paste = 279

    /// Maps a macOS NSEvent virtual keyCode (`NSEvent.keyCode`) to an Android keycode when it represents
    /// a non-printable navigation, editing, or function key.
    public static func fromMacVirtualKey(_ keyCode: UInt16) -> AndroidKeyCode? {
        switch keyCode {
        case 36, 76: return .enter       // Return / Keypad Enter
        case 48: return .tab             // Tab
        case 51: return .del             // Backspace
        case 117: return .forwardDel     // Forward Delete
        case 53: return .escape          // Escape
        case 123: return .dpadLeft       // Left Arrow
        case 124: return .dpadRight      // Right Arrow
        case 125: return .dpadDown       // Down Arrow
        case 126: return .dpadUp         // Up Arrow
        case 115: return .moveHome       // Home
        case 119: return .moveEnd        // End
        case 116: return .pageUp         // Page Up
        case 121: return .pageDown       // Page Down
        case 49: return .space           // Space (fallback when modifiers held)
        default: return nil
        }
    }
}
