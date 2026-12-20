import Foundation

/// A small, versioned library of ClipForge-owned rendering recipes. A recipe
/// is copied and checked locally; no external skill code or builder is run.
enum PreparedStudioLook: String, CaseIterable, Sendable {
    case white = "lemo/whiteboard"
    case chalk = "lemo/chalkboard"
    case paper = "lemo/marker-paper"

    private var recipe: [String: String] {
        switch self {
        case .white: ["variant": "white", "background": "#f3f5f3", "panel": "#ffffff", "ink": "#213b52",
                      "accent": "#bd393e", "wash": "#c6dce4", "frame": "#acb6bc", "muted": "#586872"]
        case .chalk: ["variant": "chalk", "background": "#79553c", "panel": "#183a32", "ink": "#f4efde",
                      "accent": "#f2bc6a", "wash": "#385b4e", "frame": "#bc956b", "muted": "#bed0bb"]
        case .paper: ["variant": "paper", "background": "#e6d9c6", "panel": "#fffcf3", "ink": "#1f497f",
                      "accent": "#c63937", "wash": "#e8e0ce", "frame": "#c9bca2", "muted": "#777169"]
        }
    }

    var poster: URL? {
        guard let root = LookCatalog.locateRoot(), let variant = recipe["variant"] else { return nil }
        let url = root.appendingPathComponent("_prepared-board/\(variant).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var name: String {
        switch self {
        case .white: "Whiteboard"
        case .chalk: "Chalkboard"
        case .paper: "Marker on Paper"
        }
    }

    var summary: String {
        switch self {
        case .white: "Clean board diagrams in blue and red marker."
        case .chalk: "Warm chalk illustrations on a green classroom board."
        case .paper: "Bold hand-drawn marker illustrations on warm paper."
        }
    }

    func write(style: Studio.Style, id: String, builtInLooks: URL, folder: URL) throws {
        let fm = FileManager.default
        let source = builtInLooks.appendingPathComponent("_prepared-board")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["index.html", "board.js"] {
            try fm.copyItem(at: source.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        let json = try JSONEncoder().encode(recipe)
        try ("window.boardRecipe = " + String(decoding: json, as: UTF8.self) + ";\n")
            .write(to: folder.appendingPathComponent("recipe.js"), atomically: true, encoding: .utf8)
        let look = Look(id: id, name: style.name, summary: summary, category: style.category, kind: .film, mode: .studio,
                        page: "index.html", templates: nil, defaultFormats: [.landscape16x9, .portrait9x16],
                        shotSeconds: ["landscape": [3, 6], "portrait": [3, 5]],
                        style: nil, captions: .init(style: .clean, position: .low), cutSound: nil, chapterSound: nil,
                        music: "curious",
                        rules: ["Use only facts in the narration. Show one idea at a time. Keep labels short. Choose specific illustrations or diagrams when they fit."],
                        shotFields: ["headline": "A short exact or faithful phrase central to the narration (maximum 100 characters).",
                                     "layout": "idea, number, process, compare, or list. Use process/compare/list only if the narration actually gives distinct items.",
                                     "items": "2 to 4 short labels from the narration for a process, comparison or list.",
                                     "icon": "clock, money, person, book, brain, shield, computer, growth, network, bulb, globe, heart, question, cat, phone.",
                                     "value": "Exact number or unit as spoken; never invent a value."],
                        preparedRenderer: "board-v1")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(look).write(to: folder.appendingPathComponent("look.json"), options: .atomic)
    }
}
