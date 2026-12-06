import AppKit
import ApplicationServices

/// Reads the Dock's and the desktop's icons through Accessibility (docs/specs/SPEC-companion-life.md §6): each icon's
/// frame, and whose it is — the app's bundle, the folder. Only with the permission AI Hub Bar already has for
/// «Раскладка»; it never asks by itself, and reads nothing else of the Dock or Finder. Once before an action, never at rest.
@MainActor
enum CompanionIconReader {
    /// The demo copy has no permission of its own (`scripts/demo.sh companion --moment icons`): it gets pretend icons
    /// along the Dock's strip instead, for the look of the hops.
    static var pretends = false

    static var isTrusted: Bool { pretends || AXIsProcessTrusted() }

    /// Asks macOS for the permission: its own window, with the way to System Settings.
    static func ask() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// The Dock's icons in their order; empty without the permission.
    static func dock() -> [CompanionIcon] {
        if pretends, !AXIsProcessTrusted() { return pretended() }
        guard isTrusted, let app = element(of: "com.apple.dock"), let main = NSScreen.screens.first else { return [] }
        let lists: [AXUIElement] = value(app, kAXChildrenAttribute) ?? []
        guard let list = lists.first(where: { (value($0, kAXRoleAttribute) as String?) == kAXListRole }) else { return [] }
        let items: [AXUIElement] = value(list, kAXChildrenAttribute) ?? []
        return items.prefix(120).compactMap { item in
            guard let frame = frame(item), frame.width > 8, frame.height > 8 else { return nil }
            let subrole: String = value(item, kAXSubroleAttribute) ?? ""
            let url: URL? = value(item, kAXURLAttribute)
            let kind: CompanionIcon.Kind = switch subrole {
            case "AXApplicationDockItem": .app
            case "AXFolderDockItem": .folder
            case "AXSeparatorDockItem": .other
            default: .other
            }
            guard subrole != "AXSeparatorDockItem" else { return nil }
            return CompanionIcon(frame: CompanionIcons.flipped(frame, mainHeight: main.frame.height), kind: kind, url: url,
                                 bundleID: kind == .app ? url.flatMap { Bundle(url: $0)?.bundleIdentifier } : nil,
                                 isRunning: value(item, "AXIsApplicationRunning") ?? false)
        }
    }

    /// The desktop's icons; empty without the permission or while Finder shows none.
    static func desktop() -> [CompanionIcon] {
        guard AXIsProcessTrusted(), let app = element(of: "com.apple.finder"), let main = NSScreen.screens.first else { return [] }
        let children: [AXUIElement] = value(app, kAXChildrenAttribute) ?? []
        // The desktop is Finder's scroll area that is not in a window; its icons are images in one group.
        var icons: [CompanionIcon] = []
        for area in children where (value(area, kAXRoleAttribute) as String?) == kAXScrollAreaRole {
            let groups: [AXUIElement] = value(area, kAXChildrenAttribute) ?? []
            for group in groups.prefix(4) {
                let items: [AXUIElement] = value(group, kAXChildrenAttribute) ?? []
                for item in items.prefix(300) where (value(item, kAXRoleAttribute) as String?) == kAXImageRole {
                    guard let frame = frame(item), let url: URL = value(item, kAXURLAttribute) else { continue }
                    icons.append(CompanionIcon(frame: CompanionIcons.flipped(frame, mainHeight: main.frame.height),
                                               kind: url.hasDirectoryPath ? .folder : .other, url: url))
                }
            }
        }
        return icons
    }

    /// Eight squares in the middle of the strip the Dock takes from the main screen; none while the Dock hides.
    private static func pretended() -> [CompanionIcon] {
        guard let screen = NSScreen.screens.first else { return [] }
        let frame = screen.frame, visible = screen.visibleFrame
        let left = visible.minX - frame.minX, right = frame.maxX - visible.maxX, bottom = visible.minY - frame.minY
        let count = 8
        if bottom > 30 {
            let size = bottom - 12
            return (0..<count).map { index in
                CompanionIcon(frame: CGRect(x: frame.midX + (CGFloat(index) - CGFloat(count) / 2) * (size + 6), y: frame.minY + 4, width: size, height: size), kind: .app)
            }
        }
        guard max(left, right) > 30 else { return [] }
        let size = max(left, right) - 12, x = left > right ? frame.minX + 6 : frame.maxX - 6 - size
        return (0..<count).map { index in
            CompanionIcon(frame: CGRect(x: x, y: visible.midY + (CGFloat(count) / 2 - CGFloat(index) - 1) * (size + 6), width: size, height: size), kind: .app)
        }
    }

    private static func element(of bundleID: String) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // An app that does not answer must not hold Lumen's walk: a quarter of a second, then no icons.
        AXUIElementSetMessagingTimeout(element, 0.25)
        return element
    }

    private static func value<T>(_ element: AXUIElement, _ name: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result as? T
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        // swiftlint:disable force_cast
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        // swiftlint:enable force_cast
        return CGRect(origin: point, size: extent)
    }
}
