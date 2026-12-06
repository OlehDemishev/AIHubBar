import AppKit

/// What «Ретро» shows on its screen when it «switches channels» (docs/specs/SPEC-companion-life.md §4.З): for a moment
/// the face gives way to the event's sign — a tick, an exclamation mark, a question mark — or to the limit's
/// percentage, drawn in big pixels. Plain values, tested; the picture is made once per sign.
enum FigureSign {
    /// The screen in pixels.
    static let size = (width: 17, height: 11)
    /// How long a sign stays.
    static let duration: TimeInterval = 2.4

    /// The signs' pixels, 3 wide and 5 tall, rows from the top.
    private static let glyphs: [Character: [String]] = [
        "0": ["###", "#.#", "#.#", "#.#", "###"],
        "1": [".#.", "##.", ".#.", ".#.", "###"],
        "2": ["###", "..#", "###", "#..", "###"],
        "3": ["###", "..#", "###", "..#", "###"],
        "4": ["#.#", "#.#", "###", "..#", "..#"],
        "5": ["###", "#..", "###", "..#", "###"],
        "6": ["###", "#..", "###", "#.#", "###"],
        "7": ["###", "..#", ".#.", ".#.", ".#."],
        "8": ["###", "#.#", "###", "#.#", "###"],
        "9": ["###", "#.#", "###", "..#", "###"],
        "%": ["#.#", "..#", ".#.", "#..", "#.#"],
        "!": [".#.", ".#.", ".#.", "...", ".#."],
        "?": ["###", "..#", ".#.", "...", ".#."],
        // A tick, wider than a letter.
        "✓": ["......#", ".....#.", "#...#..", ".#.#...", "..#...."],
    ]

    /// The text a sign can be made of: what has no pixels of its own is left out.
    static func shown(_ text: String) -> String { String(text.filter { glyphs[$0] != nil }) }

    /// The lit pixels of `text`, centred on the screen: `size.height` rows of `size.width`, from the top.
    static func pixels(for text: String) -> [[Bool]] {
        let letters = shown(text).compactMap { glyphs[$0] }
        var rows = Array(repeating: [Bool](), count: 5)
        for (index, letter) in letters.enumerated() {
            for row in 0..<5 {
                if index > 0 { rows[row].append(false) }
                rows[row] += letter[row].map { $0 == "#" }
            }
        }
        let width = min(rows[0].count, size.width)
        let left = (size.width - width) / 2, top = (size.height - 5) / 2
        var screen = Array(repeating: Array(repeating: false, count: size.width), count: size.height)
        for row in 0..<5 {
            for column in 0..<width { screen[top + row][left + column] = rows[row][column] }
        }
        return screen
    }

    /// The limit's share as a sign: «87%».
    static func percent(_ value: Double) -> String { "\(Int(min(max(value, 0), 100).rounded()))%" }

    /// The sign as a picture for the screen: lit pixels in `color` on the screen's dark.
    @MainActor
    static func image(for text: String, color: NSColor) -> NSImage {
        let pixels = pixels(for: text)
        let scale = 4
        let image = NSImage(size: NSSize(width: size.width * scale, height: size.height * scale))
        image.lockFocus()
        NSColor(red: 0.063, green: 0.082, blue: 0.098, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale).fill()
        color.setFill()
        for (row, line) in pixels.enumerated() {
            for (column, lit) in line.enumerated() where lit {
                NSRect(x: column * scale, y: (size.height - 1 - row) * scale, width: scale, height: scale).fill()
            }
        }
        image.unlockFocus()
        return image
    }
}

/// The sign on its screen and since when.
struct FigureSignState: Equatable, Sendable {
    var text: String
    var started: Date

    /// 0…1: how much of the screen the sign has — in within a fifth of a second, out over the last third.
    func amount(at time: Date) -> Double {
        let t = time.timeIntervalSince(started)
        guard t >= 0, t < FigureSign.duration else { return 0 }
        return FigureAction.smooth(min(t / 0.2, 1)) * FigureAction.smooth(min((FigureSign.duration - t) / 0.3, 1))
    }

    func isOver(at time: Date) -> Bool { time.timeIntervalSince(started) >= FigureSign.duration }
}
