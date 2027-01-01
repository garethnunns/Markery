import SwiftUI

/// What's shown when no project is open: Markery on the left, and the projects
/// to go back to on the right.
struct WelcomeView: View {
    let recent: [URL]
    let version: String
    let new: () -> Void
    /// Nil asks for which one.
    let open: (URL?) -> Void
    let notes: () -> Void
    let help: () -> Void
    @State private var hovered: URL?

    var body: some View {
        HStack(spacing: 0) {
            about.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            projects.frame(width: 300).background(.background.secondary)
        }
        .frame(width: 740, height: 440)
    }

    private var about: some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Markery").font(.system(size: 44, weight: .semibold))
                    Text("Version \(version)").foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 20) {
                Button("What's New", action: notes)
                Button("Help", action: help)
            }
            .buttonStyle(.link)
        }
        .padding(24)
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Recent Projects").font(.headline).padding(.horizontal, 16).padding(.vertical, 14)
            Divider()
            if recent.isEmpty {
                Text("No recent projects").foregroundStyle(.secondary).padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(spacing: 2) { ForEach(recent, id: \.self, content: row) }.padding(8)
                }
            }
            Divider()
            HStack {
                Button {
                    open(nil)
                } label: {
                    Text("Open…").frame(maxWidth: .infinity)
                }
                Button(action: new) { Text("New Project…").frame(maxWidth: .infinity) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large).padding(12)
        }
    }

    private func row(_ url: URL) -> some View {
        Button {
            open(url)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(url.deletingPathExtension().lastPathComponent)
                Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).truncationMode(.head)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(hovered == url ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).help(url.path)
        .onHover { isOver in if isOver { hovered = url } else if hovered == url { hovered = nil } }
    }
}
