import AppKit
import SwiftUI

/// Whether the 1.0 main window shows in this build. Hidden in releases until its sections are done (SPEC-1.0); a Debug
/// build, or `defaults write com.demishev.claudepult mainWindow -bool YES`, shows it.
enum MainWindowFeature {
    static var isOn: Bool {
        #if DEBUG
        true
        #else
        UserDefaults.standard.bool(forKey: "mainWindow")
        #endif
    }
}

/// The main window's sections (SPEC-1.0 «What 1.0 is», the mock-ups agreed 2026-11-30).
enum MainSection: String, CaseIterable, Identifiable {
    case sessions, computers, limits, economics, skills

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: String(localized: "Сессии и задачи")
        case .computers: String(localized: "Компьютеры")
        case .limits: String(localized: "Лимиты")
        case .economics: String(localized: "Экономика")
        case .skills: String(localized: "Скиллы")
        }
    }

    var symbol: String {
        switch self {
        case .sessions: "rectangle.stack"
        case .computers: "desktopcomputer"
        case .limits: "gauge.with.dots.needle.33percent"
        case .economics: "chart.bar"
        case .skills: "star"
        }
    }
}

/// «Пульт»: an app window of its own — in the Dock and ⌘Tab while it is open — with the sections in a sidebar. The
/// menu bar panel stays the quick look.
struct MainWindow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SessionStore.self) private var sessions
    @Environment(UsageStore.self) private var usage
    @Environment(MobilePhones.self) private var phones
    /// A section's name, or `computer:<id>` / `phone:<pairing>` for a row under «Компьютеры» (each its own, so only
    /// the row clicked is highlighted; they all show «Компьютеры»).
    @AppStorage("mainWindowSection") private var selected = MainSection.sessions.rawValue

    private var current: MainSection {
        MainSection(rawValue: selected) ?? (selected.contains(":") ? .computers : .sessions)
    }

    private var selection: Binding<String?> {
        Binding(get: { selected }, set: { selected = $0 ?? MainSection.sessions.rawValue })
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 280)
        } detail: {
            detail(current)
        }
        .frame(minWidth: 860, minHeight: 560)
        .onAppear {
            // An app of its own while the window is open: the Dock, ⌘Tab, its menus.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }

    private var sidebar: some View {
        List(selection: selection) {
            Section {
                ForEach(MainSection.allCases) { item in
                    Label {
                        HStack {
                            Text(item.title)
                            Spacer()
                            if item == .sessions, sessions.waitingCount > 0 {
                                Text(verbatim: "\(sessions.waitingCount)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Design.State.waiting.tint.color))
                                    .accessibilityLabel(String(localized: "ждут вас: \(sessions.waitingCount)"))
                            }
                        }
                    } icon: {
                        Image(systemName: item.symbol)
                    }
                    .tag(item.rawValue)
                }
            }
            Section("Компьютеры") {
                computerRow(name: Host.current().localizedName ?? "Mac", note: String(localized: "этот"), color: Design.computer(0))
                    .tag("computer:self")
                ForEach(settings.remoteMachines.filter(\.isOn)) { machine in
                    computerRow(
                        name: machine.title, note: nil,
                        color: Design.computer(MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1))
                        .tag("computer:\(machine.id)")
                }
                if MobileFeature.isOn {
                    ForEach(phones.phones, id: \.pairing) { phone in
                        Label {
                            HStack {
                                Text(verbatim: phone.phone.name)
                                Spacer()
                                Text("телефон").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "iphone").foregroundStyle(.secondary)
                        }
                        .tag("phone:\(phone.pairing)")
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { limitsCard.padding(10) }
    }

    private func computerRow(name: String, note: String?, color: Color) -> some View {
        Label {
            HStack {
                Text(verbatim: name).lineLimit(1)
                Spacer()
                if let note { Text(verbatim: note).font(.caption).foregroundStyle(.secondary) }
            }
        } icon: {
            Circle().fill(color).frame(width: 8, height: 8)
        }
    }

    /// Claude's session and week, as in the mock-up: a click opens «Лимиты».
    @ViewBuilder private var limitsCard: some View {
        if let snapshot = usage.snapshot, snapshot.session != nil || snapshot.week != nil {
            Button { selected = MainSection.limits.rawValue } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "Claude").font(.caption).foregroundStyle(.secondary)
                    if let window = snapshot.session { limitLine(String(localized: "Сессия"), window.utilization) }
                    if let window = snapshot.week { limitLine(String(localized: "Неделя"), window.utilization) }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Design.Radius.medium).fill(Design.Base.card.color))
                .overlay(RoundedRectangle(cornerRadius: Design.Radius.medium).strokeBorder(Design.Base.separator.color))
            }
            .buttonStyle(.plain)
        }
    }

    private func limitLine(_ title: String, _ percent: Double) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(verbatim: title).font(.caption)
                Spacer()
                Text(verbatim: "\(Int(percent.rounded())) %").font(.caption.weight(.semibold))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Design.Base.separator.color)
                    Capsule().fill(Design.limit(percent).color)
                        .frame(width: proxy.size.width * min(max(percent, 0), 100) / 100)
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func detail(_ section: MainSection) -> some View {
        switch section {
        case .computers:
            ComputersWindow()
        case .economics:
            EconomicsWindow(embedded: true)
        case .limits:
            ScrollView {
                LimitsView()
                    .frame(maxWidth: 560)
                    .padding(20)
                    .frame(maxWidth: .infinity)
            }
            .navigationTitle(section.title)
        case .sessions:
            MainSessionsView()
        case .skills:
            ContentUnavailableView {
                Label(section.title, systemImage: section.symbol)
            } description: {
                Text("Этот раздел по новому макету появится в одной из следующих сборок. Пока он в панели в строке меню.")
            }
            .navigationTitle(section.title)
        }
    }
}
