// SPDX-License-Identifier: GPL-3.0-or-later
// What is on top of the pages: sheets, questions, messages, and work that goes on while the user does something else.
import AppKit
import Observation
import SDSCore
import SwiftUI
import UserNotifications

struct PresentedSheet: Identifiable {
    let id = UUID()
    let view: AnyView
}

struct Question: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let button: String
    var isDestructive = false
    let action: @MainActor () -> Void
}

/// Work that the bar at the bottom of the window shows.
@MainActor @Observable
final class Activity: Identifiable {
    let title: String
    /// 0 to 1; nil while it is unknown.
    var fraction: Double?
    var detail = ""
    @ObservationIgnored var task: Task<Void, Never>?
    let canCancel: Bool

    init(_ title: String, canCancel: Bool) {
        self.title = title
        self.canCancel = canCancel
    }
}

extension AppModel {
    var isAdmin: Bool { session?.account.isAdmin == true }
    var isAsking: Bool { sheet != nil || question != nil || problem != nil }

    func present<V: View>(_ make: (Session) -> V) {
        if let session { sheet = PresentedSheet(view: AnyView(make(session))) }
    }

    func ask(_ title: String, _ text: String, button: String, isDestructive: Bool = false, action: @escaping @MainActor () -> Void) {
        question = Question(title: title, text: text, button: button, isDestructive: isDestructive, action: action)
    }

    /// Waits until no dialog or question is open: something new would push it away, with all that was typed.
    func whenFree() async throws {
        while isAsking { try await Task.sleep(for: .milliseconds(200)) }
    }

    /// Shows a problem as soon as that disturbs nothing.
    private func report(_ text: String, _ session: Session) {
        Task {
            try? await whenFree()
            if self.session === session { problem = text }
        }
    }

    /// A short message that goes away by itself.
    func notify(_ text: String) {
        note = text
        AccessibilityNotification.Announcement(text).post()
        noteTimer?.cancel()
        noteTimer = Task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { note = nil }
        }
    }

    /// Runs something and tells when it fails. The page is read again in any case: part of it may have worked.
    func perform(_ title: String, canCancel: Bool = false, _ work: @escaping @MainActor (Session, Activity) async throws -> Void) {
        guard let session else { return }
        let activity = Activity(title, canCancel: canCancel)
        activities.append(activity)
        activity.task = Task {
            do {
                try await work(session, activity)
            } catch is CancellationError {
            } catch {
                report(error.localizedDescription, session)
            }
            activities.removeAll { $0 === activity }
            if self.session === session { refresh() }
        }
    }

    /// Does something with each item.
    func performEach<T: Sendable>(_ items: [T], _ title: String, name: @escaping (T) -> String, done: String, _ work: @escaping @MainActor (Session, T) async throws -> Void) {
        perform(title) { [self] session, activity in
            var count = 0
            let result = await forEach(items, name: name) { item in
                activity.fraction = items.count > 1 ? Double(count) / Double(items.count) : nil
                count += 1
                try await work(session, item)
            }
            guard let problem = result.problem else {
                try result.check()
                return notify(done)
            }
            throw SDSError(items.count == 1 ? problem : tr("SdsPage", "Failed.Message", result.left.count.formatted(), items.count.formatted()) + "\n\n" + problem)
        }
    }

    /// Follows jobs of the server until they end, and gives those that did.
    func follow(_ jobs: [Job], _ title: String, then: @escaping @MainActor ([Job]) -> Void) {
        guard !jobs.isEmpty else { return }
        Notifier.prepare()
        let start = Date.now
        perform(title) { session, activity in
            var current = jobs
            while true {
                activity.fraction = current.reduce(0) { $0 + ($1.isFinished ? 100 : $1.progress ?? 0) } / Double(100 * current.count)
                activity.detail = current.first { !$0.isFinished }?.stage ?? ""
                if current.allSatisfy(\.isFinished) { break }
                try await Task.sleep(for: .seconds(1))
                for index in current.indices where !current[index].isFinished {
                    do {
                        current[index] = try await session.job(current[index].id)
                    } catch let error as SDSError where error.kind == .status(404) || error.kind == .status(401) {
                        throw error // it will not come back
                    } catch let error as SDSError {
                        activity.detail = error.message // the next round tries again
                    }
                }
            }
            let good = current.filter { $0.status == "Succeeded" }, bad = current.filter { $0.status != "Succeeded" }
            if !good.isEmpty { then(good) }
            if Date.now.timeIntervalSince(start) > 5 { Notifier.tell(title, bad.first?.error ?? valueText("JobStatus", bad.isEmpty ? "Succeeded" : "Failed")) }
            if !bad.isEmpty { throw SDSError(bad.map { tr("SdsPage", "Failed.Label", $0.description ?? title, $0.error ?? "") }.joined(separator: "\n")) }
        }
    }

    /// Asks where to save an exported image, then downloads it.
    func download(_ job: Job, to destination: URL) {
        perform(tr("SdsPage", "Saving.Message", destination.lastPathComponent), canCancel: true) { [self] session, activity in
            try await session.downloadFile(of: job, to: destination) { fraction in Task { @MainActor in activity.fraction = fraction } }
            notify(tr("SdsPage", "Saved.Message", destination.path))
        }
    }

    static func askWhereToSave(_ name: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = trLabel("SdsPage", "SaveExportedImage.Label")
        panel.nameFieldStringValue = name.lowercased().hasSuffix(".wim") ? name : name.replacing("/", with: "") + ".wim"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Tells about jobs that end while another program is in front.
@MainActor
enum Notifier {
    /// Only a real program has notifications; the tests are none.
    private static var center: UNUserNotificationCenter? { Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil }

    static func prepare() {
        guard let center else { return }
        Task { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
    }
    static func tell(_ title: String, _ text: String) {
        guard let center, !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        Task { try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
    }
}

/// The bar at the bottom of the window.
struct ActivityBar: View {
    let model: AppModel

    var body: some View {
        if !model.activities.isEmpty || model.note != nil {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(model.activities.prefix(4)) { ActivityRow(activity: $0) }
                if let note = model.note {
                    Label { Text(note).lineLimit(2).textSelection(.enabled) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
        }
    }
}

private struct ActivityRow: View {
    let activity: Activity

    var body: some View {
        HStack(spacing: 10) {
            Text(activity.title).lineLimit(1)
            if !activity.detail.isEmpty { Text(activity.detail).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            Group {
                if let fraction = activity.fraction {
                    ProgressView(value: min(max(fraction, 0), 1))
                    Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .frame(maxWidth: 160)
            .accessibilityLabel(activity.title)
            if activity.canCancel {
                Button(trLabel("MessageBox", "Cancel.Button"), systemImage: "xmark.circle.fill") { activity.task?.cancel() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(trLabel("MessageBox", "Cancel.Button"))
            }
        }
    }
}

/// The sheet, the question and the message of the window.
struct DeskModifier: ViewModifier {
    @Bindable var model: AppModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.sheet) { $0.view }
            .alert(model.question?.title ?? "", isPresented: isPresented(\.question), presenting: model.question) { question in
                Button(question.button, role: question.isDestructive ? .destructive : nil, action: question.action)
                Button(trLabel("MessageBox", "Cancel.Button"), role: .cancel) {}
            } message: { Text($0.text) }
            .alert("SDS Manager", isPresented: isPresented(\.problem), presenting: model.problem) { _ in
                Button(trLabel("MessageBox", "OK.Button"), role: .cancel) {}
            } message: { Text($0) }
    }

    private func isPresented<T>(_ path: ReferenceWritableKeyPath<AppModel, T?>) -> Binding<Bool> {
        Binding { model[keyPath: path] != nil } set: { if !$0 { model[keyPath: path] = nil } }
    }
}
