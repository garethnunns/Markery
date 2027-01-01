import AppKit
import Foundation
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// What somebody sends from the Help menu. markery.app makes it into an issue
/// on GitHub, where anyone can read it.
struct Report: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable { case bug, crash, idea }
    var kind = Kind.bug
    var title = ""
    var details = ""
    var name = ""
    var version = Self.version
    var system = Self.system
    var crash = ""

    static let address = URL(string: "https://markery.app/report")!
    static let support = "support@generativenoise.com"
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
    static var system: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var model = [CChar](repeating: 0, count: 64)
        var size = model.count
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let name = String(decoding: model.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
        return "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion), \(name)"
    }

    /// As much as markery.app takes.
    static let most = (title: 120, details: 6_000, name: 60, crash: 12_000)
    var canSend: Bool { title.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 }

    struct Refused: LocalizedError {
        let errorDescription: String?
    }

    /// Answers with where it can be read.
    func send(to address: URL = Self.address) async throws -> URL {
        struct Answer: Decodable {
            var url: URL?
            var error: String?
        }
        var report = self
        report.title = String(title.prefix(Self.most.title))
        report.details = String(details.prefix(Self.most.details))
        report.name = String(name.prefix(Self.most.name))
        report.crash = String(crash.prefix(Self.most.crash))
        var request = URLRequest(url: address, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(report)
        let (data, _) = try await URLSession.shared.data(for: request)
        let answer = try? JSONDecoder().decode(Answer.self, from: data)
        guard let url = answer?.url, url.scheme == "https" else {
            throw Refused(errorDescription: answer?.error ?? "It couldn't be sent. Try again later.")
        }
        return url
    }
}

/// One of macOS's own reports of the app having crashed.
struct CrashReport {
    let file: URL
    let date: Date

    static let folder = URL.libraryDirectory.appending(path: "Logs/DiagnosticReports")

    /// The newest first.
    static func all(of app: String = "Markery", in folder: URL = Self.folder, since: Date) -> [CrashReport] {
        let files =
            [folder, folder.appending(path: "Retired")].flatMap {
                (try? FileManager.default.contentsOfDirectory(
                    at: $0, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            }
        return files.compactMap { file in
            guard file.lastPathComponent.hasPrefix(app + "-"), file.pathExtension == "ips",
                let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                date > since
            else { return nil }
            return CrashReport(file: file, date: date)
        }.sorted { $0.date > $1.date }
    }

    /// What went wrong and where in the code, and nothing else that's in the
    /// file: no paths, messages or anything that says whose Mac it was.
    var summary: (title: String, text: String)? {
        struct Body: Decodable {
            struct Exception: Decodable {
                var type: String?
                var signal: String?
            }
            struct Termination: Decodable { var indicator: String? }
            struct Frame: Decodable {
                var imageOffset: Int?
                var imageIndex: Int?
                var symbol: String?
            }
            struct Thread: Decodable {
                var queue: String?
                var name: String?
                var frames: [Frame]?
            }
            struct Image: Decodable {
                var name: String?
                var uuid: String?
            }
            var exception: Exception?
            var termination: Termination?
            var faultingThread: Int?
            var threads: [Thread]?
            var usedImages: [Image]?
        }
        // a line about the file, and then the report
        guard let data = try? Data(contentsOf: file), let end = data.firstIndex(of: 0x0A),
            let body = try? JSONDecoder().decode(Body.self, from: data[data.index(after: end)...])
        else { return nil }
        struct Head: Decodable {
            var version: String?
            enum CodingKeys: String, CodingKey { case version = "app_version" }
        }
        let version = (try? JSONDecoder().decode(Head.self, from: data[..<end]))?.version ?? ""
        let kind = body.exception?.type ?? "Crash"
        var lines = [
            "Markery \(version)",
            [kind, body.exception?.signal, body.termination?.indicator]
                .compactMap(\.self).joined(separator: ", "),
        ]
        let images = body.usedImages ?? []
        if let own = images.first(where: { $0.name == "Markery" })?.uuid { lines.append("Build \(own)") }
        if let at = body.faultingThread, let thread = body.threads?[safe: at] {
            lines.append("Thread \(at) \(thread.queue ?? thread.name ?? "")".trimmingCharacters(in: .whitespaces))
            for (number, frame) in (thread.frames ?? []).prefix(40).enumerated() {
                let image = frame.imageIndex.flatMap { images[safe: $0]?.name } ?? "?"
                lines.append("\(number) \(image) +\(frame.imageOffset ?? 0) \((frame.symbol ?? "").prefix(200))")
            }
        }
        return ("Closed unexpectedly (\(kind))", lines.joined(separator: "\n"))
    }

    /// The latest since this was last asked. Only ever the app itself, and
    /// nothing from before it first ran.
    @MainActor static func new(in folder: URL = Self.folder, _ defaults: UserDefaults = .standard) -> CrashReport? {
        let key = "crashesSeen"
        let seen = defaults.object(forKey: key) as? Date
        defaults.set(Date.now, forKey: key)
        return seen.flatMap { all(in: folder, since: $0).first }
    }
}

/// Opens the app again after a crash, so it can ask about it.
enum Reopening {
    /// Waits for the app to go, which closes the pipe it's reading, then for
    /// macOS to have written about a crash. Quitting, or being forced to, leaves
    /// no report, so it isn't opened again after that.
    private static let script = """
        folder=$1; shift
        cat > /dev/null
        for try in $(seq 30); do
            if [ -n "$(find "$folder" -maxdepth 1 -name 'Markery-*.ips' -mmin -1 2> /dev/null)" ]; then exec "$@"; fi
            sleep 1
        done
        """

    /// Lasts until what's answered is closed, or this app goes.
    static func watch(_ folder: URL = CrashReport.folder, then command: [String]) throws -> Pipe {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script, "sh", folder.path] + command
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return pipe
    }
}

extension Array {
    fileprivate subscript(safe at: Int) -> Element? { indices.contains(at) ? self[at] : nil }
}

/// A file for somebody to look over and send by email.
enum LogFile {
    static func text(crashes folder: URL = CrashReport.folder) -> String {
        var parts = ["Markery \(Report.version), \(Report.system)\n\(Date.now.formatted(.iso8601))"]
        // what macOS has noted about the app since it opened
        if let store = try? OSLogStore(scope: .currentProcessIdentifier),
            let entries = try? store.getEntries(at: store.position(date: .now.addingTimeInterval(-3600)))
        {
            let lines = entries.lazy.compactMap { $0 as? OSLogEntryLog }
                .filter { $0.level == .error || $0.level == .fault }
                .map { "\($0.date.formatted(.iso8601)) \($0.subsystem) \($0.composedMessage)" }
            parts.append("# Errors in the last hour\n" + Array(lines).suffix(500).joined(separator: "\n"))
        }
        for crash in CrashReport.all(in: folder, since: .now.addingTimeInterval(-30 * 86_400)).prefix(5) {
            let text = (try? String(contentsOf: crash.file, encoding: .utf8)) ?? "It can't be read."
            parts.append("# \(crash.file.lastPathComponent)\n" + text)
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    @MainActor static func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Markery Log.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await Task.detached { try text().write(to: url, atomically: true, encoding: .utf8) }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { AppDelegate.show(error.localizedDescription, title: "The log couldn't be saved") }
        }
    }
}

struct ReportView: View {
    @State var report: Report
    var send: (Report) async throws -> URL = { try await $0.send() }
    let close: () -> Void
    @State private var isSending = false
    @State private var problem: String?
    @State private var sent: URL?
    @AppStorage("reportName") private var name = ""

    var body: some View {
        if let sent { thanks(sent) } else { form }
    }

    private func thanks(_ url: URL) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.largeTitle).foregroundStyle(.green)
            Text("It's been sent. Thank you.").font(.headline)
            Link("View it on GitHub", destination: url)
            Button("Done", action: close).keyboardShortcut(.defaultAction)
        }
        .padding(32).frame(width: 460)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            if report.kind == .crash {
                Text("Markery closed unexpectedly. Would you like to report it?").font(.headline)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("In a few words")
                TextField("In a few words", text: $report.title).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(
                    report.kind == .idea
                        ? "What would it do, and what's it for?" : "What were you doing, and what happened?")
                TextEditor(text: $report.details).font(.body).frame(height: 120).padding(4)
                    .background(.background, in: .rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                    .accessibilityLabel("Details")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Your name (optional)")
                TextField("Your name", text: $name).labelsHidden()
            }
            DisclosureGroup("Sent with it") {
                ScrollView {
                    Text(
                        ["Markery \(report.version)", report.system, report.crash].filter { !$0.isEmpty }
                            .joined(separator: "\n")
                    )
                    .font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: report.crash.isEmpty ? 34 : 120).padding(.top, 4)
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Button("Save Log…") { LogFile.save() }.help("A file to attach to an email")
                Spacer()
                if isSending { ProgressView().controlSize(.small) }
                Button(report.kind == .crash ? "Don't Send" : "Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Send", action: submit).keyboardShortcut(.defaultAction).disabled(!report.canSend || isSending)
            }
            Divider()
            Text(
                "Reports are public, on GitHub, with your name if you give it. If you'd like a reply, email [\(Report.support)](mailto:\(Report.support)) instead, with a log if something went wrong. A log can have the names of your files in it."
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(width: 460)
    }

    private func submit() {
        (isSending, problem) = (true, nil)
        report.name = name
        Task {
            do { sent = try await send(report) } catch let error as URLError
                where error.code == .notConnectedToInternet
            { problem = "This Mac isn't online." } catch { problem = error.localizedDescription }
            isSending = false
        }
    }
}
