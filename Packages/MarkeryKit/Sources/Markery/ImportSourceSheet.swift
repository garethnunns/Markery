import MarkeryModel
import SwiftUI

/// Somewhere that tracks can come from.
enum ImportSource: String, CaseIterable, Identifiable {
    case files, reaper, grandMA3, cuePilot, project

    var id: String { rawValue }
    var name: String {
        switch self {
        case .files: "Files"
        case .reaper: "Reaper"
        case .grandMA3: "grandMA3"
        case .cuePilot: "CuePilot"
        case .project: "Another Project"
        }
    }
    var icon: String {
        switch self {
        case .files: "folder"
        case .reaper: "slider.horizontal.3"
        case .grandMA3: "lightbulb.led"
        case .cuePilot: "video"
        case .project: "doc.on.doc"
        }
    }

    /// Where it was the last time.
    static var last: Self {
        get { UserDefaults.standard.string(forKey: "importFrom").flatMap(Self.init) ?? .files }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "importFrom") }
    }
}

/// Where to import from. What's found there is shown in its own sheet, to check
/// before it's added.
struct ImportSourceSheet: View {
    let document: Document
    /// Asks for files, or for another project.
    let choose: (_ project: Bool) async -> [URL]
    @State var source = ImportSource.last
    @State private var isOver = false

    var body: some View {
        HStack(spacing: 0) {
            List(ImportSource.allCases, selection: Binding($source)) {
                Label($0.name, systemImage: $0.icon).tag($0)
            }
            .listStyle(.sidebar).frame(width: 180)
            Divider()
            Group {
                switch source {
                case .files: files
                case .reaper: reaper
                case .grandMA3: FromGrandMA3Sheet(document: document)
                case .cuePilot: FromCuePilotSheet(document: document)
                case .project:
                    if let other = document.other {
                        ProjectImportSheet(document: document, other: other, another: chooseProject)
                            .id(other.url)
                    } else {
                        project
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 780, height: 560)
        .onChange(of: source) { ImportSource.last = source }
        .onDisappear { document.other = nil }
    }

    private var files: some View {
        page(
            "Import Files",
            "Audio, video or a folder of stems. Reaper projects, CuePilot's .cue files, and markers in a CSV or TSV file too.",
            "Choose Files…", action: chooseFiles
        ) {
            VStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down").font(.system(size: 34)).foregroundStyle(.secondary)
                Text("Drop them here").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary.opacity(isOver ? 1 : 0.4), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                leave { document.offer(urls) }
                return true
            } isTargeted: {
                isOver = $0
            }
        }
    }

    private var reaper: some View {
        page(
            "Import from Reaper",
            "The project that's open in Reaper on this Mac, saved or not, with its audio, tempo, markers and regions. Nothing in it changes. If it isn't open, import its .RPP file from Files.",
            "Import"
        ) {
            leave { Task { await document.importFromReaper() } }
        } content: {
            Spacer()
        }
    }

    private var project: some View {
        page(
            "Import from Another Project",
            "Tracks from another Markery project, or only their markers, sections, beat grid, lyrics or notes. That project isn't changed.",
            "Choose Project…", action: chooseProject
        ) { Spacer() }
    }

    private func page(
        _ title: String, _ how: String, _ button: String, action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold())
            Text(how).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            content()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { document.exchange = nil }.keyboardShortcut(.cancelAction)
                Button(button, action: action).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
    }

    private func chooseFiles() {
        Task {
            let urls = await choose(false)
            if !urls.isEmpty { leave { document.offer(urls) } }
        }
    }

    private func chooseProject() {
        Task { if let url = await choose(true).first { document.offer(project: url) } }
    }

    /// One sheet has to go before the next can come.
    private func leave(_ then: @escaping @MainActor () -> Void) {
        document.exchange = nil
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            then()
        }
    }
}
