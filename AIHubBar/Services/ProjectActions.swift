import AppKit

/// "Open in …" actions for a project folder.
@MainActor
enum ProjectActions {
    static func openInTerminal(_ path: String) {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            AppLog.error("Terminal.app not found")
            return
        }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            if let error { AppLog.error("Open in Terminal failed: \(error.localizedDescription)") }
        }
    }

    static func openInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        // A folder that is an app or another package would be started, not opened: an agent can work in one. Shown instead.
        if NSWorkspace.shared.isFilePackage(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        NSWorkspace.shared.open(url)
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
