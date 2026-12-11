import SwiftUI

struct AddonsView: View {
    @Environment(AddonStore.self) private var store
    @State private var showAdd = false
    @State private var urlText = ""
    @State private var installing = false
    @State private var error: String?

    var body: some View {
        List {
            if !store.addons.isEmpty {
                Section {
                    ForEach(store.addons) { addon in
                        let enabled = !store.disabled.contains(addon.id)
                        HStack(spacing: 12) {
                            AddonRow(addon: addon)
                                .opacity(enabled ? 1 : 0.5)
                            Spacer()
                            Toggle("Enabled", isOn: Binding(get: { enabled }, set: { store.setEnabled(addon, $0) }))
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.small)
                                .help(enabled ? "Turn off to stop asking this add-on" : "Turn on to use this add-on")
                                .accessibilityLabel("\(addon.manifest.name) enabled")
                        }
                        .contextMenu {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                if let i = store.addons.firstIndex(of: addon) { store.remove(atOffsets: [i]) }
                            }
                        }
                    }
                    .onDelete { store.remove(atOffsets: $0) }
                    .onMove { store.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Add-ons are asked for details in this order. Drag to reorder. Add-ons are run by third parties and can see what you browse. Only install add-ons you trust, for content you have the right to watch.")
                }
            }
        }
        .disabled(installing)
        .overlay {
            if installing {
                ProgressView("Installing…").padding().background(.regularMaterial, in: .rect(cornerRadius: 16))
            } else if store.addons.isEmpty {
                ContentUnavailableView {
                    Label("No Add-ons", systemImage: "puzzlepiece.extension")
                } description: {
                    Text("Install Stremio-compatible add-ons to browse catalogs and play streams right here.")
                } actions: {
                    // The usual first add-on: catalogs and details for movies and series, from Stremio itself.
                    Button("Add Cinemeta") { install("https://v3-cinemeta.strem.io/manifest.json") }
                        .buttonStyle(.borderedProminent)
                    Button("Add by URL…") { showAdd = true }
                }
            }
        }
        .navigationTitle("Add-ons")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add by URL…", systemImage: "plus") { showAdd = true }
                    .help("Add an add-on by manifest URL")
            }
        }
        .alert("Add Add-on", isPresented: $showAdd) {
            TextField("https://…/manifest.json", text: $urlText)
            Button("Cancel", role: .cancel) { urlText = "" }
            Button("Install") {
                install(urlText)
                urlText = ""
            }
        } message: {
            Text("Paste a manifest URL or a stremio:// link.")
        }
        .alert("Couldn't Install Add-on", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    private func install(_ url: String) {
        guard !url.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        installing = true
        Task {
            defer { installing = false }
            do {
                try await store.install(url)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct AddonRow: View {
    let addon: Addon

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(addon.manifest.name).font(.headline)
                if let v = addon.manifest.version {
                    Text("v\(v)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(addon.manifest.description ?? addon.baseURL)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(spacing: 6) {
                ForEach(addon.capabilities, id: \.self) { Badge(text: $0, tint: .accentColor) }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 2)
    }
}
