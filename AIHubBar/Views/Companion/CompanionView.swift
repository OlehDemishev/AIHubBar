import SwiftUI

/// The companion's window (SPEC-companion §2, §4): Lumen at its place and its bubble above it (below near the top
/// of the screen). Click — the bubble; double-click — «Быстрый запрос»; drag — move it; right-click — its menu.
struct CompanionView: View {
    let controller: CompanionController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if controller.showsBubble {
                    CompanionBubble(controller: controller)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.measured($0) }
                        .offset(bubbleOffset(in: geometry.size))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: controller.bubbleBelow ? .top : .bottom)))
                }
                character
                    .offset(x: controller.characterOrigin.x, y: controller.characterOrigin.y)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.15), value: controller.showsBubble)
        }
    }

    private func bubbleOffset(in window: CGSize) -> CGSize {
        let size = controller.bubbleSize
        let middle = controller.characterOrigin.x + controller.side / 2
        let x = min(max(middle - size.width / 2, 0), max(window.width - size.width, 0))
        let y = controller.bubbleBelow
            ? controller.characterOrigin.y + controller.side + CompanionController.gap
            : controller.characterOrigin.y - CompanionController.gap - size.height
        return CGSize(width: x, height: y)
    }

    private var character: some View {
        LumenView(mood: controller.mood, animating: controller.isVisible && !reduceMotion && !controller.isDragging)
            .frame(width: controller.side, height: controller.side)
            .contentShape(Circle().scale(0.8))
            .onTapGesture(count: 2) { controller.openQuickPrompt() }
            .onTapGesture { controller.toggle() }
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { _ in controller.dragChanged() }
                .onEnded { _ in controller.dragEnded() })
            .contextMenu {
                Button("Спрятать на час", systemImage: "clock") { controller.hideForAnHour() }
                Button("Спрятать", systemImage: "eye.slash") { controller.hide() }
                Picker("Размер", selection: Binding(get: { controller.size }, set: { controller.setSize($0) })) {
                    ForEach(CompanionSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Divider()
                Button("Настройки компаньона…", systemImage: "gearshape") { controller.openSettings() }
            }
            .help(controller.accessibilityText)
            .accessibilityElement()
            .accessibilityLabel(controller.accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { controller.toggle() }
    }
}

/// The bubble: the current event with its buttons, or — opened by a click with nothing happening — the sessions and
/// the limit (SPEC-companion §4). Glass on the design's ground, as the panel.
struct CompanionBubble: View {
    let controller: CompanionController
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let event = controller.bubbleEvent {
                header(event.title, state: event.kind == .request || event.kind == .waiting ? .waiting : controller.mood.state)
                if !event.body.isEmpty {
                    Text(event.body)
                        .font(.system(size: 13))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons(for: event)
            } else {
                header(controller.mood.title, state: controller.mood.state)
                let lines = controller.sessionLines() + controller.summary()
                if lines.isEmpty {
                    Text("Тихо: сессий нет")
                        .font(.system(size: 13))
                } else {
                    ForEach(Array(lines.prefix(4).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 13))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: CompanionController.bubbleRoom.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Design.Base.separator.color, lineWidth: 1)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 14, y: 6)
        .fixedSize()
    }

    private func header(_ title: String, state: Design.State) -> some View {
        HStack(spacing: 7) {
            Circle().fill(state.tint.color).frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Design.Base.secondary.color)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func buttons(for event: NotchEvent) -> some View {
        let isRequest = if case .approval = event.target { true } else { false }
        let opens = if case .none = event.target { false } else { true }
        if isRequest || opens {
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                if opens { Button("Открыть") { controller.openTarget(of: event) } }
                if isRequest {
                    Button("Отклонить") { controller.answer(event, allow: false) }
                        .disabled(!controller.armed)
                    Button("Разрешить") { controller.answer(event, allow: true) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!controller.armed)
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
    }
}
