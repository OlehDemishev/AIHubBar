import SwiftUI

// What a computer offers both on its card in «Компьютеры» and on its page in the main window.

/// «Новая сессия»: a project there, and the agent when the computer has both.
struct NewRemoteSessionMenu: View {
    let machine: RemoteMachine
    let projects: [RemoteSnapshot.Project]
    let agents: RemoteSnapshot.Agents

    var body: some View {
        Menu("Новая сессия") {
            ForEach(projects, id: \.path) { project in
                if agents.claude && agents.codex {
                    Menu {
                        Button { SessionActions.startRemotely(on: machine, folder: project.path, agent: "claude") } label: { Text(verbatim: "Claude Code") }
                        Button { SessionActions.startRemotely(on: machine, folder: project.path, agent: "codex") } label: { Text(verbatim: "Codex") }
                    } label: { Text(verbatim: project.name) }
                } else {
                    Button { SessionActions.startRemotely(on: machine, folder: project.path, agent: agents.claude ? "claude" : "codex") } label: {
                        Text(verbatim: project.name)
                    }
                }
            }
        }
        .fixedSize()
        .disabled(!(agents.claude || agents.codex) || projects.isEmpty)
        .help(String(localized: "Терминал откроет ssh в выбранной папке и запустит агента там"))
    }
}

/// «Перенести проект»: this Mac's projects the computer does not have yet. The owner shows `note` and the spinner.
struct BringProjectMenu: View {
    let machine: RemoteMachine
    let there: [RemoteSnapshot.Project]
    @Binding var bringing: String?
    @Binding var note: (text: String, failed: Bool)?
    @Environment(RemoteMachines.self) private var remote
    @Environment(ProjectStore.self) private var store

    var body: some View {
        let missing = store.projects.filter { local in !there.contains { $0.name == local.name } }
        Menu("Перенести проект") {
            ForEach(missing) { project in
                Button { bring(project) } label: { Text(verbatim: project.name) }
            }
        }
        .fixedSize()
        .disabled(missing.isEmpty || bringing != nil)
        .help(String(localized: "Проект с этого Mac — с GitHub, а если там нет доступа, отсюда со всеми ветками, в папку Projects там"))
    }

    private func bring(_ project: Project) {
        bringing = project.path
        note = (String(localized: "Переношу «\(project.name)»…"), false)
        Task {
            switch await remote.transfer(machineID: machine.id, project: project.path) {
            case let .success(folder): note = (String(localized: "«\(project.name)» перенесён: \(PathText.tilde(folder))."), false)
            case let .failure(error): note = (error.message, true)
            }
            bringing = nil
        }
    }
}

/// A menu's items: the colours a computer can take, the picked one ticked.
struct MachineColorItems: View {
    let machine: RemoteMachine
    @Environment(AppSettings.self) private var settings

    var body: some View {
        ForEach(MachineColor.palette.indices, id: \.self) { index in
            Button {
                if let at = settings.remoteMachines.firstIndex(where: { $0.id == machine.id }) { settings.remoteMachines[at].color = index }
            } label: {
                if MachineColor.index(for: machine.id, in: settings.remoteMachines) == index {
                    Label(MachineColor.names[index], systemImage: "checkmark")
                } else {
                    Text(MachineColor.names[index])
                }
            }
        }
    }
}
