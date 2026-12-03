import Foundation

// One click for a computer added over SSH (protocol README «Without the six digits», `ssh`; SPEC-computers-relay
// decision 1). The other computer's AI Hub Bar runs the helper here over SSH with its restricted key; the helper's
// `pair-code`, only through the gate, leaves a request in this folder and waits for its answer beside it — the way
// the MCP server asks the app (`LinkTaskFiles`). The folder is in the person's own Application Support (0700), so only
// a process of this user can write there: the same check a local socket's caller id would make.

nonisolated enum PairCodeFiles {
    static let directory = SessionFiles.supportDirectory.appending(path: "pair-codes", directoryHint: .isDirectory)
    /// The helper waits 20 s (`PAIR_WAIT`); an older request is nobody's any more.
    static let freshSeconds: TimeInterval = 20

    struct Request: Codable, Equatable, Sendable {
        var id: String
        /// The computer asking: the code is approved for it alone.
        var computer: String
        var name: String
        /// The helper's flag: the call came through the gate of AI Hub Bar's key.
        var gate: Bool
        /// `SSH_CONNECTION` there: «client-address client-port server-address server-port».
        var ssh: String
        var created: Double

        /// The SSH client's address, for «Журнал»; nil when the helper had none.
        var from: String? {
            ssh.split(separator: " ").first.map(String.init)
        }
    }

    struct Answer: Codable, Equatable, Sendable {
        var code: String?
        var error: String?
    }

    static func requests(in directory: URL = directory, now: Date = .now) -> [Request] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.lastPathComponent.hasSuffix(".request.json") }
            .compactMap { try? JSONDecoder().decode(Request.self, from: Data(contentsOf: $0)) }
            .filter { ApprovalFiles.isValidID($0.id) && abs(now.timeIntervalSince1970 - $0.created) < freshSeconds }
            .sorted { $0.created < $1.created }
    }

    /// Why a request is not answered with a code; nil when it may have one.
    static func refusal(_ request: Request, thisComputer: String) -> String? {
        guard request.gate, !request.ssh.isEmpty else { return "gate only" }
        guard Mobile.isComputerID(request.computer), !Mobile.sameComputer(request.computer, thisComputer) else {
            return "bad computer"
        }
        let name = request.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, request.name.utf8.count <= 128, !request.name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 })
        else { return "bad name" }
        return nil
    }

    static func answer(_ id: String, _ answer: Answer, in directory: URL = directory) {
        guard ApprovalFiles.isValidID(id), let data = try? JSONEncoder().encode(answer) else { return }
        let url = directory.appending(path: "\(id).answer.json")
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
