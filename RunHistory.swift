import SwiftUI

struct RunNote: Codable {
    let disposition: String
    let model: String
    let deck: String?
    let fields: [String: String]
    let nid: Int64?
    let cids: [Int64]?

    var ids: String {
        guard let nid else { return "" }
        return (cids ?? []).map { "nid:\(nid) cid:\($0)" }.joined(separator: "\n")
    }
}

struct CaptureRun: Codable, Identifiable {
    let id: UUID
    let started: Date
    let kind: String
    let input: String
    var source: String
    var status = "queued"
    var title = "Queued"
    var message = ""
    var notes: [RunNote] = []
    var ids = ""

    var label: String {
        switch status {
        case "running": return "Running"
        case "added": return "Added"
        case "partial": return "Partly saved"
        case "duplicate": return "Duplicate"
        case "review": return "Draft"
        case "skipped": return "Skipped"
        case "error": return "Stopped"
        case "interrupted": return "Interrupted"
        default: return "Queued"
        }
    }
}

final class RunHistory: ObservableObject {
    @Published private(set) var runs: [CaptureRun] = []
    @Published private(set) var problem: String?
    @Published var selectedID: UUID?
    private let folder: URL
    private var active: Set<UUID> = []

    init(state: URL) {
        folder = state.appendingPathComponent("History", isDirectory: true)
        reload()
    }

    func reload() {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            var unreadable = false
            var loaded: [CaptureRun] = []
            for file in files where file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
                do {
                    var run = try JSONDecoder().decode(CaptureRun.self, from: Data(contentsOf: file))
                    if ["queued", "running"].contains(run.status) && !active.contains(run.id) {
                        run.status = "interrupted"
                        run.title = "Capture interrupted"
                        run.message = "The app closed before it could record the result."
                    }
                    loaded.append(run)
                } catch {
                    unreadable = true
                }
            }
            runs = loaded.sorted { $0.started > $1.started }
            problem = unreadable ? "Some history entries couldn’t be read." : nil
        } catch {
            problem = "Run history couldn’t be opened. \(error.localizedDescription)"
        }
    }

    func record(_ run: CaptureRun) {
        do {
            let path = folder.appendingPathComponent(run.id.uuidString + ".json")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(run).write(to: path, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
            if ["queued", "running"].contains(run.status) { active.insert(run.id) } else { active.remove(run.id) }
            if let index = runs.firstIndex(where: { $0.id == run.id }) {
                runs[index] = run
            } else {
                runs.insert(run, at: 0)
            }
        } catch {
            problem = "A run couldn’t be saved to history. \(error.localizedDescription)"
        }
    }
}

struct RunHistoryView: View {
    @ObservedObject var history: RunHistory
    let copyIDs: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let problem = history.problem {
                Text(problem)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                Divider()
            }
            if history.runs.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text("No runs recorded").font(.title2.weight(.semibold))
                    Text("Your next Lab Med capture will appear here.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(history.runs, selection: $history.selectedID) { run in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(run.input.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                                .lineLimit(2)
                                .font(.callout.weight(.medium))
                            HStack {
                                Text(run.label)
                                Spacer(minLength: 8)
                                Text(run.started.formatted(date: .abbreviated, time: .shortened))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        .padding(.vertical, 4)
                        .tag(run.id)
                    }
                    .listStyle(.sidebar)
                    .accessibilityLabel("Capture runs")
                    .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
                    if let run = history.runs.first(where: { $0.id == history.selectedID }) {
                        detail(run).id(run.id)
                    } else {
                        Text("Select a run")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .onAppear { selectFirstIfNeeded() }
        .onChange(of: history.runs.first?.id) { _ in selectFirstIfNeeded() }
    }

    private func selectFirstIfNeeded() {
        if !history.runs.contains(where: { $0.id == history.selectedID }) {
            history.selectedID = history.runs.first?.id
        }
    }

    private func detail(_ run: CaptureRun) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(run.title).font(.title2.weight(.semibold))
                    Text("\(run.kind) · \(run.started.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Input").font(.headline).accessibilityAddTraits(.isHeader)
                    Text(run.input).textSelection(.enabled)
                    if !run.source.isEmpty {
                        Text(run.source)
                            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }

                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(run.notes.isEmpty ? "Result" : "Notes")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if !run.ids.isEmpty {
                            Button("Copy IDs") { copyIDs(run.ids) }
                        }
                    }
                    if !run.message.isEmpty {
                        Text(run.message).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    ForEach(Array(run.notes.enumerated()), id: \.offset) { index, note in
                        if index > 0 { Divider() }
                        noteDetail(note)
                    }
                }
            }
            .frame(maxWidth: 730, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(minWidth: 360)
    }

    private func noteDetail(_ note: RunNote) -> some View {
        let preferred = ["Front", "Text", "Back", "Extra", "Back Extra", "Explain", "Mnemonic", "Notion", "Geeky Medics", "Textbook", "Lecture", "Source"]
        let fieldOrder = preferred + note.fields.keys.filter { !preferred.contains($0) }.sorted()
        return VStack(alignment: .leading, spacing: 9) {
            Text("\(note.disposition) · \(note.model)").font(.subheadline.weight(.semibold))
            if let deck = note.deck {
                Text(deck).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ForEach(fieldOrder, id: \.self) { name in
                if let value = note.fields[name], !value.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        Text(value).textSelection(.enabled)
                    }
                }
            }
            if !note.ids.isEmpty {
                Text(note.ids)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 3)
    }
}
