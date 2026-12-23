import SwiftUI

// A page of Settings in design D (the mock-up D-Settings, chosen 2026-11-30): groups of rows on the section's ground
// — a small grey title in capitals, a card with a hairline edge, rows 46 pt tall with the setting's name on the left
// and its quiet control on the right — in place of the system's grouped form. Colours come from `Design`.

/// A page: its groups one under another, scrolling under the page's title.
struct DesignPage<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                // A wide window does not stretch a switch a hand's width away from its name.
                .frame(maxWidth: 720 * scale, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(QuietButtonStyle())
        // The demo copy's picture of a page's end; nil is the system's own start, the top.
        .defaultScrollAnchor(DemoMode.shownState == "command" ? .bottom : nil)
    }
}

/// A group of rows: its title over the card, what it is for under it.
struct DesignGroup<Content: View>: View {
    var title: LocalizedStringKey?
    var footer: String?
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).sectionCaption().padding(.horizontal, 4).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                // Every row draws the hairline over itself; the first one's goes under the card's edge.
                .padding(.top, -1)
                .clipShape(shape)
                .background(shape.fill(Design.Base.text.color.opacity(0.03)))
                .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.07)))
                // Light catching the card's top edge.
                .overlay(shape.strokeBorder(LinearGradient(colors: [Design.Base.text.color.opacity(0.05), .clear], startPoint: .top, endPoint: .center)))
            if let footer {
                Footnote(text: footer).padding(.horizontal, 4)
            }
        }
    }
}

/// A row of a group: the setting's name, a quiet line under it when there is more to say, its control on the right.
struct DesignRow<Trailing: View>: View {
    let title: Text
    var note: Text?
    @ViewBuilder let trailing: Trailing
    @Environment(\.panelTextScale) private var scale

    init(_ title: LocalizedStringKey, note: Text? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = Text(title)
        self.note = note
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                title
                    .foregroundStyle(Design.Base.text.color)
                if let note {
                    note
                        .scaledFont(size: 12)
                        .foregroundStyle(Design.Base.secondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .designRowFrame()
    }
}

/// A row that is all its own: a few buttons, a message.
struct DesignFreeRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .designRowFrame()
    }
}

private struct DesignRowFrame: ViewModifier {
    @Environment(\.panelTextScale) private var scale

    func body(content: Content) -> some View {
        content
            .scaledFont(size: 13.5)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 46 * scale)
            .overlay(alignment: .top) {
                Rectangle().fill(Design.Base.text.color.opacity(0.06)).frame(height: 1)
            }
    }
}

extension View {
    func designRowFrame() -> some View { modifier(DesignRowFrame()) }
}

/// A row with a switch: the whole name answers for the switch to VoiceOver.
struct DesignSwitchRow: View {
    let title: LocalizedStringKey
    var note: Text?
    @Binding var isOn: Bool

    init(_ title: LocalizedStringKey, note: Text? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.note = note
        _isOn = isOn
    }

    var body: some View {
        DesignRow(title, note: note) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Design.Base.action.color)
        }
    }
}

/// A choice of one out of a few: the chosen value on a quiet ground, the rest in its menu.
struct DesignSelect<Value: Hashable, Options: View>: View {
    let title: LocalizedStringKey
    /// The chosen value in words.
    let value: String
    @Binding var selection: Value
    @ViewBuilder let options: Options
    @Environment(\.panelTextScale) private var scale
    @State private var isHovered = false

    init(_ title: LocalizedStringKey, value: String, selection: Binding<Value>, @ViewBuilder options: () -> Options) {
        self.title = title
        self.value = value
        _selection = selection
        self.options = options()
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { options }
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Text(verbatim: value).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .scaledFont(size: 9, weight: .semibold)
                    .foregroundStyle(Design.Base.secondary.color)
                    .accessibilityHidden(true)
            }
            .scaledFont(size: 13)
            .foregroundStyle(Design.Base.text.color)
            .padding(.horizontal, 10)
            .frame(height: 30 * scale)
            .quietGround(lit: isHovered)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(verbatim: value))
    }
}

/// A button of a settings row: quiet until the pointer is over it, a little smaller while pressed.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @Environment(\.panelTextScale) private var scale
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .scaledFont(size: 13)
                .foregroundStyle(configuration.role == .destructive ? Design.State.error.tint.color : Design.Base.text.color)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 30 * scale)
                .quietGround(lit: isHovered || configuration.isPressed, pressed: configuration.isPressed)
                .opacity(isEnabled ? 1 : 0.45)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }
    }
}

private extension View {
    /// The ground of a quiet control: a shade over the card, an edge, lighter under the pointer.
    func quietGround(lit: Bool, pressed: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return background(shape.fill(Design.Base.text.color.opacity(pressed ? 0.13 : lit ? 0.09 : 0.05)))
            .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.09)))
            .contentShape(shape)
            .animation(.easeOut(duration: 0.15), value: lit)
    }
}

/// What a chip that is on or off says (an element of the menu bar, a module's place): its name, with a check mark
/// in front while on. The page's label style hides symbols, so the mark is drawn here.
struct DesignChipLabel: View {
    let title: String
    let isOn: Bool

    var body: some View {
        HStack(spacing: 5) {
            if isOn {
                Image(systemName: "checkmark").scaledFont(size: 10, weight: .bold).accessibilityHidden(true)
            }
            Text(verbatim: title)
        }
        .scaledFont(size: 13, weight: isOn ? .medium : .regular)
    }
}

extension View {
    /// The ground of such a chip: quiet, darker with a firmer edge while on. No accent colour: what is on is said by
    /// the mark and the shade, as a chosen row in the assistant.
    func designChip(on: Bool) -> some View {
        foregroundStyle(Design.Base.text.color)
            .background(Capsule().fill(Design.Base.text.color.opacity(on ? 0.13 : 0.04)))
            .overlay(Capsule().strokeBorder(Design.Base.text.color.opacity(on ? 0.26 : 0.09)))
            .contentShape(Capsule())
    }
}

/// A state in words with its dot, on the right of a row: «включены».
struct DesignStatus: View {
    let text: String
    let state: Design.State
    @Environment(\.panelTextScale) private var scale

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(state.tint.color).frame(width: 7 * scale, height: 7 * scale).accessibilityHidden(true)
            Text(verbatim: text).scaledFont(size: 13, weight: .semibold).foregroundStyle(state.chipText.color)
        }
    }
}

// MARK: - The system's `Form` drawn in D

/// A `Form` of Settings drawn as a D page: every `Section` a `DesignGroup`-like card with its header in small
/// capitals and its footer under it, every row 46 pt tall with a hairline over it. The pages keep their `Section`s,
/// `Toggle`s and `Picker`s. Taking a form apart needs macOS 15; on macOS 14 the form stays the system's grouped one.
@available(macOS 15.0, *)
struct DesignFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        DesignPage {
            ForEach(sections: configuration.content) { section in
                let shape = RoundedRectangle(cornerRadius: Design.Radius.large, style: .continuous)
                VStack(alignment: .leading, spacing: 8) {
                    if !section.header.isEmpty {
                        HStack(spacing: 8) { section.header }
                            .sectionCaption()
                            .padding(.horizontal, 4)
                            .accessibilityAddTraits(.isHeader)
                    }
                    if !section.content.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(section.content) { row in
                                row.frame(maxWidth: .infinity, alignment: .leading).designRowFrame()
                            }
                        }
                        .padding(.top, -1)
                        .clipShape(shape)
                        .background(shape.fill(Design.Base.text.color.opacity(0.03)))
                        .overlay(shape.strokeBorder(Design.Base.text.color.opacity(0.07)).allowsHitTesting(false))
                        .overlay(shape.strokeBorder(LinearGradient(colors: [Design.Base.text.color.opacity(0.05), .clear], startPoint: .top, endPoint: .center)).allowsHitTesting(false))
                    }
                    if !section.footer.isEmpty {
                        VStack(alignment: .leading, spacing: 4) { section.footer }
                            .scaledFont(size: 11.5)
                            .foregroundStyle(Design.Base.secondary.color)
                            .padding(.horizontal, 4)
                    }
                }
            }
        }
        .toggleStyle(DesignRowToggleStyle())
        .labeledContentStyle(DesignLabeledContentStyle())
        .labelStyle(.titleOnly)
    }
}

/// A switch in a row: its name on the left — anything after the first line a quiet note — the switch on the right.
@available(macOS 15.0, *)
struct DesignRowToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            Group(subviews: configuration.label) { lines in
                VStack(alignment: .leading, spacing: 3) {
                    lines.first
                    ForEach(lines.dropFirst()) { note in
                        note.scaledFont(size: 12).foregroundStyle(Design.Base.secondary.color).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            // A spacer, not a frame: in a row shared with fields the name keeps its own width.
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Design.Base.action.color)
        }
    }
}

/// A named value or control in a row: the name on the left, the rest on the right.
struct DesignLabeledContentStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

extension View {
    /// A Settings form: D's groups and rows, the system's grouped form before macOS 15.
    @ViewBuilder func settingsFormStyle() -> some View {
        if #available(macOS 15.0, *) {
            formStyle(DesignFormStyle())
        } else {
            formStyle(.grouped)
        }
    }
}
