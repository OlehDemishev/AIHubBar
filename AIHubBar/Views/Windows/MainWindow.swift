import AppKit
import SwiftUI

/// Whether the 1.0 main window shows. On in every build since 0.16 (Oleh, 2026-12-01: «включи ВСЕ функции которые уже
/// есть»); kept as a switch in case it has to be hidden again.
enum MainWindowFeature {
    static let isOn = true
}

/// The main window's sections (SPEC-1.0 «What 1.0 is», the mock-ups agreed 2026-11-30).
enum MainSection: String, CaseIterable, Identifiable {
    case sessions, computers, limits, economics, skills, journal

    /// The section shown, kept between launches.
    static let storageKey = "mainWindowSection"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: String(localized: "Сессии и задачи")
        case .computers: String(localized: "Компьютеры")
        case .limits: String(localized: "Лимиты")
        case .economics: String(localized: "Экономика")
        case .skills: String(localized: "Скиллы")
        case .journal: String(localized: "Журнал")
        }
    }

    var symbol: String {
        switch self {
        case .sessions: "rectangle.stack"
        case .computers: "desktopcomputer"
        case .limits: "gauge.with.dots.needle.33percent"
        case .economics: "chart.bar"
        case .skills: "star"
        case .journal: "point.3.connected.trianglepath.dotted"
        }
    }
}

/// «Пульт»: an app window of its own — in the Dock and ⌘Tab while it is open — with the sections in a sidebar. The
/// menu bar panel stays the quick look.
struct MainWindow: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SessionStore.self) private var sessions
    @Environment(UsageStore.self) private var usage
    @Environment(HubLimitsStore.self) private var hub
    @Environment(MobilePhones.self) private var phones
    @Environment(MobileLinks.self) private var links
    /// A section's name, or `computer:<id>` / `phone:<pairing>` for a row under «Компьютеры» (each its own, so only
    /// the row clicked is highlighted; they all show «Компьютеры»).
    @AppStorage(MainSection.storageKey) private var selected = MainSection.sessions.rawValue
    @Environment(\.panelTextScale) private var scale
    @State private var columns = NavigationSplitViewVisibility.all

    private var current: MainSection {
        MainSection(rawValue: selected) ?? (selected.contains(":") ? .computers : .sessions)
    }

    private var selection: Binding<String?> {
        Binding(get: { selected }, set: { selected = $0 ?? MainSection.sessions.rawValue })
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                .navigationSplitViewColumnWidth(min: 210 * scale, ideal: 248 * scale, max: 300 * scale)
        } detail: {
            // The section's own bar is the top of the window (variant D): no title strip above it. With the sidebar
            // hidden the window's buttons sit over the detail, so the bar goes back under them.
            // The column's own width, not the section's: a section wider than its column would otherwise measure
            // itself and keep its side pane wide (`sidePaneFrame`).
            GeometryReader { proxy in
                detail(current)
                    .environment(\.sidePaneRowWidth, proxy.size.width)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea(.container, edges: columns == .detailOnly ? [] : .top)
        }
        .modifier(NoWindowToolbar())
        // The sidebar's least width at this «Масштаб интерфейса» and room for a section's two panes at their least
        // widths, so a large scale makes the window wider instead of cutting its content off.
        .frame(minWidth: max(860, (210 + Design.mainPaneMin) * scale + Design.sidePaneMin + 1), minHeight: 560)
        .background(Design.Base.window.color)
        .background {
            // ⌘1–⌘6: the sections, from anywhere in the window.
            ForEach(Array(MainSection.allCases.enumerated()), id: \.element) { index, item in
                Button("") { selected = item.rawValue }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .hidden()
            }
        }
        .onAppear {
            // An app of its own while the window is open: the Dock, ⌘Tab, its menus.
            DockPresence.windowOpen = true
            NSApp.activate()
        }
        .onDisappear { DockPresence.windowOpen = false }
    }

    private var sidebar: some View {
        List(selection: selection) {
            Section {
                ForEach(MainSection.allCases) { item in
                    Label {
                        HStack {
                            Text(item.title).scaledFont(.body)
                            Spacer()
                            if item == .sessions, sessions.waitingCount > 0 {
                                Text(verbatim: "\(sessions.waitingCount)")
                                    .scaledFont(.caption, weight: .semibold)
                                    .foregroundStyle(Design.State.waiting.chipText.color)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(Design.State.waiting.chip.color))
                                    .accessibilityLabel(String(localized: "ждут вас: \(sessions.waitingCount)"))
                            } else if let index = MainSection.allCases.firstIndex(of: item) {
                                KeyCap(key: "⌘\(index + 1)")
                            }
                        }
                    } icon: {
                        Image(systemName: item.symbol).scaledFont(.body)
                    }
                    .tag(item.rawValue)
                }
            }
            Section {
                computerRow(name: ThisMac.name, note: String(localized: "этот"), color: Design.computer(0))
                    .tag("computer:self")
                ForEach(settings.remoteMachines.filter(\.isOn)) { machine in
                    computerRow(
                        name: machine.title, note: nil,
                        color: Design.computer(MachineColor.index(for: machine.id, in: settings.remoteMachines) + 1))
                        .tag("computer:\(machine.id)")
                }
                if MobileFeature.isOn {
                    ForEach(links.links) { link in
                        Label {
                            HStack {
                                Text(verbatim: link.name).scaledFont(.body).lineLimit(1)
                                Spacer()
                                let waiting = sessions.approvals.values.filter { $0.machineID == Mobile.linkMachineID(link.computer) }.count
                                if waiting > 0 {
                                    Text(verbatim: "\(waiting)")
                                        .scaledFont(.caption, weight: .semibold)
                                        .foregroundStyle(Design.State.waiting.chipText.color)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(Design.State.waiting.chip.color))
                                        .accessibilityLabel(String(localized: "ждут вас: \(waiting)"))
                                } else {
                                    Text("через интернет").scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                                }
                            }
                        } icon: {
                            Circle()
                                .fill(Design.computer(MachineColor.index(for: Mobile.linkMachineID(link.computer), in: settings.remoteMachines) + 1))
                                .opacity(link.online ? 1 : 0.45)
                                .frame(width: 8 * scale, height: 8 * scale)
                        }
                        .tag("link:\(link.id)")
                    }
                    ForEach(phones.listed, id: \.pairing) { phone in
                        Label {
                            HStack {
                                Text(verbatim: phone.phone.name).scaledFont(.body)
                                Spacer()
                                Text(phone.isComputer ? String(localized: "видит этот Mac") : String(localized: "телефон"))
                                    .scaledFont(.caption).foregroundStyle(Design.Base.secondary.color)
                            }
                        } icon: {
                            Image(systemName: phone.isComputer ? "desktopcomputer" : "iphone")
                                .scaledFont(.body).foregroundStyle(Design.Base.secondary.color)
                        }
                        .tag("phone:\(phone.pairing)")
                    }
                }
            } header: {
                Text("Компьютеры").scaledFont(.subheadline, weight: .semibold)
            }
        }
        .listStyle(.sidebar)
        // The system sidebar keeps macOS's own row size; rows grow with «Масштаб интерфейса» through their fonts.
        .environment(\.defaultMinListRowHeight, 28 * scale)
        .safeAreaInset(edge: .bottom) { limitsCard.padding(10) }
    }

    private func computerRow(name: String, note: String?, color: Color) -> some View {
        Label {
            HStack {
                Text(verbatim: name).scaledFont(.body).lineLimit(1)
                Spacer()
                if let note { Text(verbatim: note).scaledFont(.caption).foregroundStyle(Design.Base.secondary.color) }
            }
        } icon: {
            Circle().fill(color).frame(width: 8 * scale, height: 8 * scale)
        }
    }

    /// The main service's limit (Claude's session while it leads) at the foot of the sidebar (variant D): its percent in the limit colour, the bar, the reset
    /// and the week. A click opens «Лимиты».
    @ViewBuilder private var limitsCard: some View {
        if let main = MainService.current(usage: usage, hub: hub, settings: settings), main.hubSource != nil, let first = main.rings.first {
            limitCard(title: Text(verbatim: main.title), percent: first.percent ?? 0,
                      detail: [first.title, UsageText.resetText(first.resetsAt, now: .now)])
        } else if let snapshot = usage.snapshot, let session = snapshot.session {
            limitCard(title: Text("Сессия Claude"), percent: session.utilization,
                      detail: [UsageText.resetText(session.resetsAt, now: .now),
                               snapshot.week.map { String(localized: "неделя \(Int($0.utilization.rounded())) %") }])
        }
    }

    private func limitCard(title: Text, percent: Double, detail: [String?]) -> some View {
        Button { selected = MainSection.limits.rawValue } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    title.sectionCaption()
                    Spacer()
                    Text(verbatim: "\(Int(percent.rounded())) %")
                        .scaledFont(size: 13, weight: .semibold).monospacedDigit()
                        .foregroundStyle(percent > 50 ? Design.limit(percent).color : Design.Base.text.color)
                }
                ThinBar(fraction: percent / 100)
                Text(verbatim: detail.compactMap { $0 }.joined(separator: " · "))
                    .scaledFont(size: 11.5)
                    .foregroundStyle(Design.Base.secondary.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func detail(_ section: MainSection) -> some View {
        switch section {
        case .computers:
            MainComputersView()
        case .economics:
            EconomicsWindow(embedded: true)
        case .limits:
            MainLimitsView()
        case .sessions:
            MainSessionsView()
        case .skills: MainSkillsView()
        case .journal: MainJournalView()
        }
    }
}
