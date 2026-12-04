import Foundation

/// The answers to the files of a session (protocol README «Files of a session»), as the hub sends them.
extension Mobile {
    static func sessionDiff(session: String, changes: [SessionFolderFiles.Change]) -> JSONOut {
        let files = changes.prefix(SessionFolderFiles.diffFiles).map { change -> JSONOut in
            var fields: [(String, JSONOut)] = [("path", .string(change.path)), ("status", .string(change.status.rawValue))]
            if let from = change.from { fields.append(("from", .string(from))) }
            if let added = change.added, let removed = change.removed {
                fields.append(("added", .integer(Int64(added))))
                fields.append(("removed", .integer(Int64(removed))))
            } else {
                fields.append(("binary", .bool(true)))
            }
            return .object(fields)
        }
        return .object([("session", .string(session)), ("files", .array(Array(files))),
                        ("more", .bool(changes.count > SessionFolderFiles.diffFiles))])
    }

    static func sessionDiff(session: String, path: String, diff: String, cut: Bool) -> JSONOut {
        .object([("session", .string(session)), ("path", .string(path)), ("diff", .string(diff)), ("cut", .bool(cut))])
    }

    static func filesList(session: String, path: String, entries: [SessionFolderFiles.Entry], more: Bool) -> JSONOut {
        let items = entries.map { entry -> JSONOut in
            var fields: [(String, JSONOut)] = [("name", .string(entry.name)), ("kind", .string(entry.kind.rawValue))]
            if let size = entry.size { fields.append(("size", .integer(size))) }
            if let modified = entry.modified { fields.append(("modified", seconds(modified))) }
            return .object(fields)
        }
        return .object([("session", .string(session)), ("path", .string(path)), ("entries", .array(items)), ("more", .bool(more))])
    }

    static func filesRead(session: String, path: String, page: SessionFolderFiles.Page) -> JSONOut {
        var fields: [(String, JSONOut)] = [
            ("session", .string(session)), ("path", .string(path)), ("size", .integer(Int64(page.size))),
            ("version", .string(page.version)), ("offset", .integer(Int64(page.offset))),
        ]
        if let text = page.text { fields.append(("text", .string(text))) } else { fields.append(("binary", .bool(true))) }
        fields.append(("more", .bool(page.more)))
        fields.append(("editable", .bool(page.editable)))
        return .object(fields)
    }

    static func filesWritten(session: String, path: String, version: String) -> JSONOut {
        .object([("session", .string(session)), ("path", .string(path)), ("version", .string(version))])
    }
}
