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

/// The answers read back by a Mac that looks at another one's session (the controller's side).
extension Mobile {
    static func changes(_ message: Message) -> (changes: [SessionFolderFiles.Change], more: Bool)? {
        guard message.t == .sessionDiff, let items = message.b["files"]?.array else { return nil }
        let changes = items.compactMap { item -> SessionFolderFiles.Change? in
            guard let file = item.object, let path = file["path"]?.string,
                  let status = file["status"]?.string.flatMap(SessionFolderFiles.Change.Status.init(rawValue:)) else { return nil }
            return SessionFolderFiles.Change(path: path, status: status, from: file["from"]?.string,
                                             added: file["added"]?.safeInteger.map(Int.init), removed: file["removed"]?.safeInteger.map(Int.init))
        }
        return (changes, message.b["more"]?.bool ?? false)
    }

    static func diff(_ message: Message) -> (text: String, cut: Bool)? {
        guard message.t == .sessionDiff, let text = message.b["diff"]?.string else { return nil }
        return (text, message.b["cut"]?.bool ?? false)
    }

    static func entries(_ message: Message) -> (entries: [SessionFolderFiles.Entry], more: Bool)? {
        guard message.t == .filesList, let items = message.b["entries"]?.array else { return nil }
        let entries = items.compactMap { item -> SessionFolderFiles.Entry? in
            guard let entry = item.object, let name = entry["name"]?.string,
                  let kind = entry["kind"]?.string.flatMap(SessionFolderFiles.Entry.Kind.init(rawValue:)) else { return nil }
            return SessionFolderFiles.Entry(name: name, kind: kind, size: entry["size"]?.safeInteger,
                                            modified: entry["modified"]?.safeInteger.map { Date(timeIntervalSince1970: TimeInterval($0)) })
        }
        return (entries, message.b["more"]?.bool ?? false)
    }

    static func page(_ message: Message) -> SessionFolderFiles.Page? {
        guard message.t == .filesRead, let version = message.b["version"]?.string, let size = message.b["size"]?.safeInteger else { return nil }
        return SessionFolderFiles.Page(size: Int(size), version: version, offset: Int(message.b["offset"]?.safeInteger ?? 0),
                                       text: message.b["text"]?.string, more: message.b["more"]?.bool ?? false,
                                       editable: message.b["editable"]?.bool ?? false)
    }

    static func written(_ message: Message) -> String? {
        message.t == .filesWrite ? message.b["version"]?.string : nil
    }

    /// The refusal a `reply` carries, as the hub's code.
    static func refusal(_ message: Message) -> SessionFolderFiles.Refusal? {
        guard message.t == .reply else { return nil }
        return message.b["error"]?.object?["code"]?.string.flatMap(SessionFolderFiles.Refusal.init(rawValue:)) ?? .failed
    }
}
