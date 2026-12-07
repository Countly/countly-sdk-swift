#!/usr/bin/env python3
"""Writes the feature screens of the launch benchmark app, so it is about the size of an app customers ship."""
# Each screen is what an app's feature screen usually holds: a Codable model decoded from JSON, a view model that
# formats, filters and sums it, and a view controller with a table, a header and a button laid out in code. They make
# the module AppScreens, whose public Catalog the app opens from its first screen; the benchmark never opens it, so only
# the first screen runs at launch, as in an app, while the linker keeps every screen, as it keeps an app's. The sources
# are split over FILES files so they compile in parallel, and are the same for the same arguments.
#
# usage: screens.py COUNT FILES OUTPUT_DIR

import os
import sys

SCREEN = '''
/// One row of screen {n}'s list, as its server sends it.
struct Item{n}: Codable, Hashable {{
    let id: String
    let title: String
    let subtitle: String
    let price: Double
    let quantity: Int
    let tags: [String]
    let updatedAt: Date
    let isFavorite: Bool
}}

/// What screen {n} shows: its items, and the text and totals made from them.
final class Screen{n}ViewModel {{
    private(set) var items: [Item{n}] = []

    /// Replaces the items with those decoded from `data`, newest first.
    func load(_ data: Data) throws {{
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        items = try decoder.decode([Item{n}].self, from: data).sorted {{ $0.updatedAt > $1.updatedAt }}
    }}

    /// The items as JSON.
    func encoded() throws -> Data {{
        try JSONEncoder().encode(items)
    }}

    /// The title of the row at `index`.
    func title(at index: Int) -> String {{
        let item = items[index]
        return item.isFavorite ? "\\(item.title) ★ x\\(item.quantity)" : "\\(item.title) x\\(item.quantity)"
    }}

    /// The subtitle of the row at `index`.
    func detail(at index: Int) -> String {{
        let item = items[index]
        return "\\(item.subtitle) · \\(String(format: "%.2f", item.price)) · \\(item.tags.joined(separator: ", "))"
    }}

    /// The price of every item times its quantity.
    func total() -> Double {{
        items.reduce(0) {{ $0 + $1.price * Double($1.quantity) }}
    }}

    /// The items carrying `tag`.
    func filtered(by tag: String) -> [Item{n}] {{
        items.filter {{ $0.tags.contains(tag) }}
    }}

    /// Marks the item at `index` as a favorite, or no longer one.
    func toggleFavorite(at index: Int) {{
        let item = items[index]
        items[index] = Item{n}(id: item.id, title: item.title, subtitle: item.subtitle, price: item.price,
                              quantity: item.quantity, tags: item.tags, updatedAt: Date(), isFavorite: !item.isFavorite)
    }}
}}

/// Screen {n}: a header with a total, a refresh button and the list of items.
final class Screen{n}ViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {{
    private let viewModel = Screen{n}ViewModel()
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let header = UILabel()
    private let button = UIButton(type: .system)

    /// Lays the screen out and loads its items.
    override func viewDidLoad() {{
        super.viewDidLoad()
        title = "Screen {n}"
        view.backgroundColor = .systemBackground
        header.font = .preferredFont(forTextStyle: .headline)
        header.numberOfLines = 0
        button.setTitle("Refresh", for: .normal)
        button.addTarget(self, action: #selector(refresh), for: .touchUpInside)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        for subview in [header, button, tableView] as [UIView] {{
            subview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(subview)
        }}
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            header.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -8),
            button.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            button.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        refresh()
    }}

    /// Loads the items again and shows them.
    @objc private func refresh() {{
        let sample = (0..<20).map {{ row in
            Item{n}(id: "{n}-\\(row)", title: "Item \\(row)", subtitle: "Screen {n}", price: Double(row) * 1.5,
                   quantity: row % 4 + 1, tags: row % 2 == 0 ? ["even", "sale"] : ["odd"], updatedAt: Date(),
                   isFavorite: row % 5 == 0)
        }}
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(sample) {{
            try? viewModel.load(data)
        }}
        header.text = "\\(viewModel.items.count) items, total \\(String(format: "%.2f", viewModel.total()))"
        tableView.reloadData()
    }}

    /// One row per item.
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {{
        viewModel.items.count
    }}

    /// A cell with the item's title and subtitle.
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {{
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = viewModel.title(at: indexPath.row)
        content.secondaryText = viewModel.detail(at: indexPath.row)
        cell.contentConfiguration = content
        return cell
    }}

    /// Marks the tapped item as a favorite, or no longer one.
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {{
        viewModel.toggleFavorite(at: indexPath.row)
        tableView.reloadRows(at: [indexPath], with: .automatic)
    }}
}}
'''


def main():
    """Writes COUNT screens over FILES files, and the catalog that reaches them, to OUTPUT_DIR."""
    if len(sys.argv) != 4:
        sys.exit("usage: screens.py COUNT FILES OUTPUT_DIR")
    count, files, output = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
    os.makedirs(output, exist_ok=True)
    for part in range(files):
        screens = "".join(SCREEN.format(n=n) for n in range(part, count, files))
        with open(os.path.join(output, f"Screens{part}.swift"), "w", encoding="utf-8") as fh:
            fh.write("import UIKit\n" + screens)
    cases = "\n".join(f"        case {n}: return Screen{n}ViewController()" for n in range(count))
    with open(os.path.join(output, "Catalog.swift"), "w", encoding="utf-8") as fh:
        fh.write(f"""import UIKit

/// Every feature screen of the app.
public enum Catalog {{
    /// How many screens there are.
    public static let count = {count}

    /// The screen at `index`.
    public static func screen(_ index: Int) -> UIViewController {{
        switch index {{
{cases}
        default: return UIViewController()
        }}
    }}
}}
""")
    return 0


if __name__ == "__main__":
    sys.exit(main())
