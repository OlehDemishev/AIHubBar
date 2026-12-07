import SwiftUI

/// Output of `cleanup.py` (dry run or real run) in its own window.
struct CleanupOutputView: View {
    @Environment(CommandStore.self) private var commands

    var body: some View {
        Group {
            if let output = commands.cleanupOutput {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(output.command.title).scaledFont(.headline)
                        Spacer()
                        Text(output.date.formatted(date: .omitted, time: .shortened))
                            .foregroundStyle(Design.Base.secondary.color)
                    }
                    .padding(12)
                    Divider()
                    ScrollView {
                        Text(output.text)
                            .scaledFont(.callout, design: .monospaced)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Text("Очистка ещё не запускалась")
                        .foregroundStyle(Design.Base.secondary.color)
                    Button(CommonCommand.cleanupCheck.title) { commands.run(.cleanupCheck) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 560, minHeight: 360)
    }
}
