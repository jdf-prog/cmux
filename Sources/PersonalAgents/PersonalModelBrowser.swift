import Foundation
import SwiftUI

struct PersonalRouterCatalog: Decodable {
    struct Item: Decodable {
        struct Price: Decodable { let prompt: String; let completion: String }
        let id: String
        let supported_parameters: [String]?
        let pricing: Price?
    }
    let data: [Item]

    func prices() -> [String: String] {
        var result: [String: String] = [:]
        for item in data {
            guard item.supported_parameters?.contains("tools") == true,
                  !item.id.lowercased().contains("nemotron"),
                  PersonalAgentLaunchCommandBuilder().isSafeModelName("openrouter/" + item.id),
                  let price = item.pricing, let input = Double(price.prompt), let output = Double(price.completion),
                  input.isFinite, output.isFinite, input >= 0, output >= 0 else { continue }
            result["openrouter/" + item.id] = input == 0 && output == 0 ? "FREE" :
                String(format: "$%.4g / $%.4g", input * 1e6, output * 1e6)
        }
        return result
    }
}

struct PersonalModelBrowser: View {
    let tool: String
    let presets: [String]
    @Binding var selection: [String]
    @Binding var prices: [String: String]
    @FocusState private var searching: Bool
    @State private var query = ""
    let router: Bool
    /// A CC Switch card names its models without the catalog's `openrouter/`.
    var hidesRouterPrefix = false
    @State private var loading = false
    @State private var failed = false
    @State private var favorites: [String] = []
    @Environment(\.dismiss) private var dismiss

    static func remember(_ requests: [PersonalAgentLaunchRequest]) {
        guard let first = requests.first else { return }
        let key = "personal.recent." + first.harnessID
        let ids = requests.map(\.model).filter { !$0.isEmpty }
        let old = UserDefaults.standard.stringArray(forKey: key) ?? []
        UserDefaults.standard.set(Array((ids + old.filter { !ids.contains($0) }).prefix(8)), forKey: key)
    }

    private var rows: [String] {
        let recent = UserDefaults.standard.stringArray(forKey: "personal.recent." + tool) ?? []
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var seen = Set<String>()
        let candidates = selection + favorites + recent + presets + (router ? prices.keys.sorted() : [])
        return candidates.filter { id in
            seen.insert(id).inserted && (router == id.hasPrefix("openrouter/")) &&
                terms.allSatisfy { id.localizedCaseInsensitiveContains($0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "studio.models.title", defaultValue: "Select up to four models")).font(.headline)
            TextField(String(localized: "studio.models.search", defaultValue: "Search models or enter an ID"), text: $query)
                .textFieldStyle(.roundedBorder).focused($searching)
            if router {
                HStack {
                    Button(String(localized: "studio.models.load", defaultValue: "Load OpenRouter prices")) {
                        Task { await load() }
                    }.disabled(loading)
                    if loading { ProgressView().controlSize(.small) }
                    Text(String(localized: "studio.models.price", defaultValue: "Input / output per 1M tokens")).foregroundStyle(.secondary)
                }.font(.caption)
                if failed {
                    Text(String(localized: "studio.models.offline", defaultValue: "Catalog unavailable. Presets are still available."))
                }
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    let listed = rows
                    let custom = router && !query.hasPrefix("openrouter/") ? "openrouter/" + query : query
                    if listed.isEmpty && !query.isEmpty && (!router || custom.split(separator: "/").count >= 3) && PersonalAgentLaunchCommandBuilder().isSafeModelName(custom)
                        && router == custom.hasPrefix("openrouter/")
                        && (tool != "opencode" || query.contains("/")) {
                        Label(String(localized: "personalAgent.form.customModel", defaultValue: "Custom model…"), systemImage: "plus.circle").foregroundStyle(.secondary)
                        row(custom)
                    }
                    ForEach(listed, id: \.self) { id in row(id) }
                }
            }.frame(height: 235)
            HStack {
                Button(String(localized: "studio.models.clear", defaultValue: "Clear selection")) {
                    selection = []
                    dismiss()
                }
                Spacer()
                Text(verbatim: "\(selection.count) / 4").monospacedDigit()
                Button(String(localized: "studio.models.done", defaultValue: "Done")) { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width: 440)
        .task { if router && prices.isEmpty { await load() } }
        .onAppear { searching = true; favorites = UserDefaults.standard.stringArray(forKey: "personal.favorites." + tool) ?? [] }
    }

    private func row(_ id: String) -> some View {
        let active = selection.contains(id)
        let favorite = favorites.contains(id)
        return HStack {
            Button {
                if active { selection = selection.filter { $0 != id } }
                else if selection.count < 4 { selection = selection + [id] }
            } label: {
                HStack {
                    Image(systemName: active ? "checkmark.square.fill" : "square")
                        .foregroundStyle(active ? Color.accentColor : .secondary)
                    Text(verbatim: hidesRouterPrefix && id.hasPrefix("openrouter/") ? String(id.dropFirst("openrouter/".count)) : id)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let price = prices[id] ?? (id.hasSuffix("-free") || id.hasSuffix(":free") ? "FREE" : nil) {
                        Text(verbatim: price).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!active && selection.count >= 4).help(id)
            Button {
                if favorite { favorites.removeAll { $0 == id } } else { favorites.append(id) }
                UserDefaults.standard.set(favorites, forKey: "personal.favorites." + tool)
            } label: { Image(systemName: favorite ? "star.fill" : "star") }
                .buttonStyle(.borderless)
                .accessibilityLabel(String(localized: "studio.models.favorite", defaultValue: "Favorite model"))
        }.padding(.vertical, 5)
    }

    @MainActor private func load() async {
        loading = true
        defer { loading = false }
        do {
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            let request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/models")!, timeoutInterval: 12)
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 16_777_216 else {
                throw URLError(.badServerResponse)
            }
            let entries = try JSONDecoder().decode(PersonalRouterCatalog.self, from: data).prices()
            guard !entries.isEmpty else { throw URLError(.cannotParseResponse) }
            prices = entries
            failed = false
        } catch { failed = true }
    }
}
