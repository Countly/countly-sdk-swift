#!/usr/bin/env python3
"""Writes the features of the launch benchmark app, so it is about the size of a casual app customers ship."""
# Each feature is what a casual app's feature usually holds: Codable models and a status enum, a service that builds
# requests, decodes and caches answers, a view model that filters, sorts, formats and validates, and a list screen, a
# detail screen and a table cell laid out in code. They make the module AppFeatures, whose public Catalog the app opens
# from its first screen; the benchmark never opens it, so only the first screen runs at launch, as in an app, while the
# linker keeps every feature, as it keeps an app's. One file per feature keeps every file small, which the compiler
# needs: its time grows faster than the size of a file. The output is the same for the same count.
#
# usage: features.py COUNT OUTPUT_DIR

import os
import sys

FEATURE = '''import Foundation
import UIKit

/// The states an item of feature {n} goes through.
enum Feature{n}Status: String, Codable, CaseIterable {{
    case draft, pending, active, paused, archived

    /// The label the feature shows for the state.
    var label: String {{
        switch self {{
        case .draft: return "Draft"
        case .pending: return "Pending"
        case .active: return "Active"
        case .paused: return "Paused"
        case .archived: return "Archived"
        }}
    }}
}}

/// One item of feature {n}'s list, as its server sends it.
struct Feature{n}Item: Codable, Hashable, Identifiable {{
    let id: String
    let title: String
    let subtitle: String
    let price: Double
    let quantity: Int
    let tags: [String]
    let status: Feature{n}Status
    let updatedAt: Date
    let isFavorite: Bool
    let imageURL: URL?
}}

/// The full record of one item of feature {n}.
struct Feature{n}Detail: Codable, Hashable {{
    /// One entry of the item's history.
    struct Event: Codable, Hashable {{
        let at: Date
        let kind: String
        let note: String?
    }}

    let item: Feature{n}Item
    let body: String
    let owner: String
    let attributes: [String: String]
    let history: [Event]
}}

/// One page of feature {n}'s list.
struct Feature{n}Page: Codable {{
    let items: [Feature{n}Item]
    let page: Int
    let total: Int
    let next: URL?
}}

/// What can go wrong when feature {n} talks to its server.
enum Feature{n}Error: Error, Equatable {{
    case badStatus(Int)
    case emptyBody
    case invalid(String)
}}

/// Talks to feature {n}'s endpoints and keeps what they answered.
final class Feature{n}Service {{
    private let session: URLSession
    private let base: URL
    private var pages: [Int: Feature{n}Page] = [:]
    private var details: [String: Feature{n}Detail] = [:]
    private let lock = NSLock()

    /// A service for the server at `base`.
    init(base: URL, session: URLSession = .shared) {{
        self.base = base
        self.session = session
    }}

    /// The request for page `page` of the list, filtered by `status` when given.
    func listRequest(page: Int, status: Feature{n}Status?) -> URLRequest {{
        var components = URLComponents(url: base.appendingPathComponent("feature{n}/items"), resolvingAgainstBaseURL: false)!
        var query = [URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "limit", value: "50")]
        if let status {{
            query.append(URLQueryItem(name: "status", value: status.rawValue))
        }}
        components.queryItems = query
        var request = URLRequest(url: components.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        return request
    }}

    /// The request that saves `item`.
    func updateRequest(_ item: Feature{n}Item) throws -> URLRequest {{
        var request = URLRequest(url: base.appendingPathComponent("feature{n}/items/\\(item.id)"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        request.httpBody = try encoder.encode(item)
        return request
    }}

    /// Decodes a page the server answered with `status` and `data`, and keeps it.
    func page(from data: Data?, status: Int, number: Int) throws -> Feature{n}Page {{
        guard (200..<300).contains(status) else {{ throw Feature{n}Error.badStatus(status) }}
        guard let data, !data.isEmpty else {{ throw Feature{n}Error.emptyBody }}
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let page = try decoder.decode(Feature{n}Page.self, from: data)
        lock.lock()
        pages[number] = page
        lock.unlock()
        return page
    }}

    /// Decodes an item's detail the server answered with `data`, and keeps it.
    func detail(from data: Data) throws -> Feature{n}Detail {{
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let detail = try decoder.decode(Feature{n}Detail.self, from: data)
        lock.lock()
        details[detail.item.id] = detail
        lock.unlock()
        return detail
    }}

    /// Every item of the pages kept so far, in page order.
    func cachedItems() -> [Feature{n}Item] {{
        lock.lock()
        defer {{ lock.unlock() }}
        return pages.keys.sorted().flatMap {{ pages[$0]?.items ?? [] }}
    }}

    /// Loads page `page`, trying again up to `attempts` times, and calls `completion` on the main queue.
    func load(page: Int, status: Feature{n}Status?, attempts: Int = 3, completion: @escaping (Result<Feature{n}Page, Error>) -> Void) {{
        session.dataTask(with: listRequest(page: page, status: status)) {{ [weak self] data, response, error in
            guard let self else {{ return }}
            let result: Result<Feature{n}Page, Error>
            if let error {{
                result = .failure(error)
            }} else {{
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                result = Result {{ try self.page(from: data, status: code, number: page) }}
            }}
            if case .failure = result, attempts > 1 {{
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {{
                    self.load(page: page, status: status, attempts: attempts - 1, completion: completion)
                }}
                return
            }}
            DispatchQueue.main.async {{ completion(result) }}
        }}.resume()
    }}
}}

/// What feature {n}'s list shows: its items, the filter and sort the user chose, and the text made from them.
final class Feature{n}ViewModel {{
    /// The order the list is shown in.
    enum Sort: CaseIterable {{
        case newest, title, price
    }}

    private(set) var items: [Feature{n}Item] = []
    var query = ""
    var sort = Sort.newest
    var status: Feature{n}Status?
    private let currency: NumberFormatter = {{
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "EUR"
        return formatter
    }}()
    private let dates: DateFormatter = {{
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }}()

    /// Replaces the items.
    func update(_ items: [Feature{n}Item]) {{
        self.items = items
    }}

    /// The items the filter keeps, in the chosen order.
    var visible: [Feature{n}Item] {{
        let needle = query.lowercased()
        let kept = items.filter {{ item in
            (status == nil || item.status == status) &&
                (needle.isEmpty || item.title.lowercased().contains(needle) || item.tags.contains {{ $0.lowercased().contains(needle) }})
        }}
        switch sort {{
        case .newest: return kept.sorted {{ $0.updatedAt > $1.updatedAt }}
        case .title: return kept.sorted {{ $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }}
        case .price: return kept.sorted {{ $0.price * Double($0.quantity) > $1.price * Double($1.quantity) }}
        }}
    }}

    /// The title of `item`'s row.
    func title(of item: Feature{n}Item) -> String {{
        item.isFavorite ? "\\(item.title) ★" : item.title
    }}

    /// The subtitle of `item`'s row.
    func detail(of item: Feature{n}Item) -> String {{
        let amount = currency.string(from: NSNumber(value: item.price * Double(item.quantity))) ?? "-"
        return "\\(item.status.label) · \\(amount) · \\(dates.string(from: item.updatedAt))"
    }}

    /// What the header says about the visible items.
    func summary() -> String {{
        let shown = visible
        let total = shown.reduce(0) {{ $0 + $1.price * Double($1.quantity) }}
        let favorites = shown.filter(\\.isFavorite).count
        return "\\(shown.count) items, \\(favorites) favorites, \\(currency.string(from: NSNumber(value: total)) ?? "-")"
    }}

    /// Why `title` cannot be saved as an item's title, or nil when it can.
    func validate(title: String) -> Feature{n}Error? {{
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {{ return .invalid("empty") }}
        if trimmed.count > 80 {{ return .invalid("too long") }}
        if trimmed.rangeOfCharacter(from: .controlCharacters) != nil {{ return .invalid("control characters") }}
        return nil
    }}

    /// The items grouped by their state, in the order the states are declared.
    func grouped() -> [(Feature{n}Status, [Feature{n}Item])] {{
        Feature{n}Status.allCases.compactMap {{ state in
            let members = visible.filter {{ $0.status == state }}
            return members.isEmpty ? nil : (state, members)
        }}
    }}
}}

/// A row of feature {n}'s list: a title, a subtitle and a badge.
final class Feature{n}Cell: UITableViewCell {{
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let badge = UILabel()

    /// Lays the row out.
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {{
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        subtitleLabel.font = .preferredFont(forTextStyle: .footnote)
        subtitleLabel.textColor = .secondaryLabel
        badge.font = .preferredFont(forTextStyle: .caption1)
        badge.textAlignment = .center
        badge.layer.cornerRadius = 8
        badge.layer.masksToBounds = true
        let text = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        text.axis = .vertical
        text.spacing = 2
        for subview in [text, badge] as [UIView] {{
            subview.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(subview)
        }}
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            text.topAnchor.constraint(equalTo: contentView.layoutMarginsGuide.topAnchor),
            text.bottomAnchor.constraint(equalTo: contentView.layoutMarginsGuide.bottomAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 8),
            badge.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            badge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 56),
        ])
    }}

    /// Not used: the row is built in code.
    required init?(coder: NSCoder) {{
        nil
    }}

    /// Shows `item` with the text `model` makes for it.
    func show(_ item: Feature{n}Item, with model: Feature{n}ViewModel) {{
        titleLabel.text = model.title(of: item)
        subtitleLabel.text = model.detail(of: item)
        badge.text = item.status.label
        badge.backgroundColor = item.status == .active ? .systemGreen.withAlphaComponent(0.2) : .systemGray5
    }}
}}

/// Feature {n}'s list: a search field, a sort control, a pull to refresh and the items.
final class Feature{n}ListViewController: UITableViewController, UISearchResultsUpdating {{
    private let model = Feature{n}ViewModel()
    private let service = Feature{n}Service(base: URL(string: "https://api.example.com")!)
    private let header = UILabel()
    private let sortControl = UISegmentedControl(items: ["Newest", "Title", "Price"])

    /// Lays the list out and loads its first page.
    override func viewDidLoad() {{
        super.viewDidLoad()
        title = "Feature {n}"
        tableView.register(Feature{n}Cell.self, forCellReuseIdentifier: "item")
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        navigationItem.searchController = search
        sortControl.selectedSegmentIndex = 0
        sortControl.addTarget(self, action: #selector(sortChanged), for: .valueChanged)
        header.numberOfLines = 0
        header.font = .preferredFont(forTextStyle: .subheadline)
        let top = UIStackView(arrangedSubviews: [sortControl, header])
        top.axis = .vertical
        top.spacing = 8
        top.frame = CGRect(x: 0, y: 0, width: 320, height: 72)
        tableView.tableHeaderView = top
        refreshControl = UIRefreshControl()
        refreshControl?.addTarget(self, action: #selector(reload), for: .valueChanged)
        reload()
    }}

    /// Loads the first page again.
    @objc private func reload() {{
        service.load(page: 1, status: model.status) {{ [weak self] result in
            guard let self else {{ return }}
            self.refreshControl?.endRefreshing()
            if case .success(let page) = result {{
                self.model.update(page.items)
            }}
            self.render()
        }}
    }}

    /// Applies the sort the user chose.
    @objc private func sortChanged() {{
        model.sort = Feature{n}ViewModel.Sort.allCases[sortControl.selectedSegmentIndex]
        render()
    }}

    /// Shows the visible items and their summary.
    private func render() {{
        header.text = model.summary()
        tableView.reloadData()
    }}

    /// Filters the list by what the user typed.
    func updateSearchResults(for searchController: UISearchController) {{
        model.query = searchController.searchBar.text ?? ""
        render()
    }}

    /// One row per visible item.
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {{
        model.visible.count
    }}

    /// A row showing the visible item at `indexPath`.
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {{
        let cell = tableView.dequeueReusableCell(withIdentifier: "item", for: indexPath) as! Feature{n}Cell
        cell.show(model.visible[indexPath.row], with: model)
        return cell
    }}

    /// Opens the tapped item.
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {{
        navigationController?.pushViewController(Feature{n}DetailViewController(item: model.visible[indexPath.row]), animated: true)
    }}
}}

/// Feature {n}'s detail: an item's fields, its history and an edit button.
final class Feature{n}DetailViewController: UIViewController {{
    private let item: Feature{n}Item
    private let stack = UIStackView()
    private let model = Feature{n}ViewModel()

    /// A detail screen for `item`.
    init(item: Feature{n}Item) {{
        self.item = item
        super.init(nibName: nil, bundle: nil)
    }}

    /// Not used: the screen is built in code.
    required init?(coder: NSCoder) {{
        nil
    }}

    /// Lays the item's fields out.
    override func viewDidLoad() {{
        super.viewDidLoad()
        title = item.title
        view.backgroundColor = .systemBackground
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        for (name, value) in [("Title", model.title(of: item)), ("Details", model.detail(of: item)),
                              ("Tags", item.tags.joined(separator: ", ")), ("Status", item.status.label)] {{
            let label = UILabel()
            label.numberOfLines = 0
            label.text = "\\(name): \\(value)"
            stack.addArrangedSubview(label)
        }}
        let edit = UIButton(type: .system)
        edit.setTitle("Edit", for: .normal)
        edit.addTarget(self, action: #selector(editItem), for: .touchUpInside)
        stack.addArrangedSubview(edit)
    }}

    /// Asks for a new title and checks it.
    @objc private func editItem() {{
        let alert = UIAlertController(title: "Rename", message: nil, preferredStyle: .alert)
        alert.addTextField {{ $0.text = self.item.title }}
        alert.addAction(UIAlertAction(title: "Save", style: .default) {{ [weak self] _ in
            guard let self, let text = alert.textFields?.first?.text else {{ return }}
            if let problem = self.model.validate(title: text) {{
                self.title = "\\(problem)"
            }} else {{
                self.title = text
            }}
        }})
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }}
}}
'''


def main():
    """Writes COUNT features, one file each, and the catalog that reaches them, to OUTPUT_DIR."""
    if len(sys.argv) != 3:
        sys.exit("usage: features.py COUNT OUTPUT_DIR")
    count, output = int(sys.argv[1]), sys.argv[2]
    os.makedirs(output, exist_ok=True)
    for n in range(count):
        with open(os.path.join(output, f"Feature{n}.swift"), "w", encoding="utf-8") as fh:
            fh.write(FEATURE.format(n=n))
    cases = "\n".join(f"        case {n}: return Feature{n}ListViewController()" for n in range(count))
    with open(os.path.join(output, "Catalog.swift"), "w", encoding="utf-8") as fh:
        fh.write(f"""import UIKit

/// Every feature of the app.
public enum Catalog {{
    /// How many features there are.
    public static let count = {count}

    /// The list screen of the feature at `index`.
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
