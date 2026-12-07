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

    /// The text a sign can be made of: what has no pixels of its own is left out. A picture's code stays whole.
    static func shown(_ text: String) -> String { picture(text) != nil ? text : String(text.filter { glyphs[$0] != nil }) }

    /// The signs that are pictures (§12, stage 10), as codes: how full a session's context is — «c87» — and how far
    /// through its time a background task is — «t45»; and how many requests wait — «3?».
    static func context(_ share: Double) -> String { "c\(hundredth(share))" }
    static func task(_ share: Double) -> String { "t\(hundredth(share))" }
    static func requests(_ count: Int) -> String { "\(min(max(count, 0), 9))?" }

    private static func hundredth(_ share: Double) -> Int { Int((min(max(share, 0), 1) * 100).rounded()) }

    /// A picture's code taken apart: which picture and its share, 0…1.
    static func picture(_ text: String) -> (kind: Character, share: Double)? {
        guard let kind = text.first, kind == "c" || kind == "t", let value = Int(text.dropFirst()), (0...100).contains(value) else { return nil }
        return (kind, Double(value) / 100)
    }

    /// The context as a vessel filled to its share: a frame with a nub, as a battery, and bars inside.
    private static func vessel(_ share: Double) -> [[Bool]] {
        var screen = Array(repeating: Array(repeating: false, count: size.width), count: size.height)
        for column in 2...13 {
            screen[2][column] = true
            screen[8][column] = true
        }
        for row in 2...8 {
            screen[row][2] = true
            screen[row][13] = true
        }
        for row in 4...6 { screen[row][14] = true }
        let bars = share > 0 ? max(1, Int((share * 8).rounded())) : 0
        for column in 0..<bars {
            for row in 4...6 { screen[row][4 + column] = true }
        }
        return screen
    }

    /// The task's way: its share in figures over a bar filled that far, a thin track for the rest.
    private static func way(_ share: Double) -> [[Bool]] {
        var screen = letters("\(hundredth(share))%", top: 1)
        let filled = Int((share * 15).rounded())
        for column in 0..<15 {
            screen[9][1 + column] = true
            if column < filled { screen[8][1 + column] = true }
        }
        return screen
    }

    /// The lit pixels of `text`, centred on the screen: `size.height` rows of `size.width`, from the top.
    static func pixels(for text: String) -> [[Bool]] {
        if let picture = picture(text) { return picture.kind == "c" ? vessel(picture.share) : way(picture.share) }
        return letters(text, top: (size.height - 5) / 2)
    }

    /// `text` in the signs' own letters, centred across the screen, its top row at `top`.
    private static func letters(_ text: String, top: Int) -> [[Bool]] {
        let letters = text.compactMap { glyphs[$0] }
        var rows = Array(repeating: [Bool](), count: 5)
        for (index, letter) in letters.enumerated() {
            for row in 0..<5 {
                if index > 0 { rows[row].append(false) }
                rows[row] += letter[row].map { $0 == "#" }
            }
        }
        let width = min(rows[0].count, size.width)
        let left = (size.width - width) / 2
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
