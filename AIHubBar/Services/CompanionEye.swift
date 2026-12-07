import AppKit
import CoreGraphics
import ScreenCaptureKit

/// Takes the one picture a question asked for (docs/specs/SPEC-companion-acts.md §7): the frontmost window, or the
/// whole screen without the windows that are never taken. Nothing is kept: the bytes go back to the caller only.
enum CompanionEye {
    /// macOS's Screen Recording permission, without asking.
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows macOS's own request once; later it only opens nothing — the person goes to System Settings.
    static func request() { _ = CGRequestScreenCaptureAccess() }

    /// The windows on the screen, front to back.
    static func windows() -> [CompanionSight.Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            let bounds = (info[kCGWindowBounds as String] as? [String: Any]).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) } ?? .zero
            return CompanionSight.Window(id: id, pid: pid, app: info[kCGWindowOwnerName as String] as? String ?? "",
                                         bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                                         title: info[kCGWindowName as String] as? String,
                                         layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                                         sharing: (info[kCGWindowSharingState as String] as? NSNumber)?.intValue ?? 1,
                                         size: bounds.size)
        }
    }

    /// The picture: of the frontmost window, or of the main screen when `whole`.
    static func take(whole: Bool) async -> Result<CompanionSight.Picture, CompanionSight.Problem> {
        guard allowed else {
            request()
            return .failure(.noPermission)
        }
        let own = ProcessInfo.processInfo.processIdentifier
        let listed = windows()
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return .failure(.failed) }
        let filter: SCContentFilter
        let size: CGSize
        var app: String?
        let area: CGRect
        if whole {
            let main = CGMainDisplayID()
            guard let display = content.displays.first(where: { $0.displayID == main }) ?? content.displays.first else { return .failure(.nothing) }
            let hidden = Set(CompanionSight.hidden(listed, own: own))
            // A window the list did not name is left out too when it is the app's own.
            let out = content.windows.filter { hidden.contains($0.windowID) || $0.owningApplication?.processID == own }
            filter = SCContentFilter(display: display, excludingWindows: out)
            size = CGSize(width: display.width, height: display.height)
            area = display.frame
        } else {
            guard let front = CompanionSight.front(listed, own: own) else { return .failure(.nothing) }
            if let problem = CompanionSight.refused(front) { return .failure(problem) }
            guard let window = content.windows.first(where: { $0.windowID == front.id }) else { return .failure(.nothing) }
            filter = SCContentFilter(desktopIndependentWindow: window)
            size = window.frame.size
            area = window.frame
            app = front.app
        }
        let scale = CGFloat(filter.pointPixelScale)
        let fit = CompanionSight.fit(CGSize(width: size.width * scale, height: size.height * scale))
        let configuration = SCStreamConfiguration()
        configuration.width = Int(fit.width)
        configuration.height = Int(fit.height)
        configuration.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
            return .failure(.failed)
        }
        return .success(CompanionSight.Picture(jpeg: jpeg, app: app, area: area))
    }
}
