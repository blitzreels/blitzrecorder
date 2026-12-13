import BlitzRecorderDomain
import Foundation

enum DesktopBackground {
    static let aliases = ["obsidian": "graphite", "darkSlate": "slate", "emeraldMesh": "aurora"]
    static let folds = ["tide", "bloom", "linen", "iris"].map { ["id": $0, "label": $0.capitalized] }
    static let catalog = (BackgroundCatalog.presets + folds).enumerated().map { index, item in
        ["id": item["id"]!, "label": item["label"]!, "file": "\(index + 5)"]
    }

    static func code(_ name: String) -> Int? {
        let base = String(name.prefix { $0 != "|" })
        if base.hasPrefix("color:"), base.count == 12, let rgb = UInt32(base.dropFirst(6), radix: 16), rgb <= 0xffffff {
            return -1 - Int(rgb)
        }
        let id = aliases[base] ?? base
        return catalog.firstIndex { $0["id"] == id }.map { $0 + 5 }
    }

    static func resolve(_ selection: String?, fallback: PortableBackgroundStyle) -> Int {
        let value = selection.flatMap(code) ?? code(fallback.rawValue) ?? 5
        return value == 5 ? 0 : value
    }
}
