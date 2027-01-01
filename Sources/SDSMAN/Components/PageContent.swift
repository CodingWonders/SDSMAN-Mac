// SPDX-License-Identifier: GPL-3.0-or-later
import Observation
import SDSCore
import SwiftUI

/// Reads something from the server, again when it changed. What was read before stays until then.
@MainActor @Observable
final class PageLoader<Value: Sendable> {
    private(set) var value: Value?
    private(set) var problem: String?
    private(set) var isLoading = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var needsAgain = false

    /// - Parameter restarts: The question is another one, so an answer that is under way is of no use.
    func load(restarts: Bool, _ work: @escaping @MainActor () async throws -> Value, failed: @escaping @MainActor () -> Void) {
        if isLoading, !restarts {
            needsAgain = true
            return
        }
        task?.cancel()
        isLoading = true
        task = Task {
            repeat {
                needsAgain = false
                do {
                    let answer = try await work()
                    guard !Task.isCancelled else { return }
                    value = answer
                    problem = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    problem = error.localizedDescription
                    failed()
                }
            } while needsAgain
            isLoading = false
        }
    }

    func cancel() {
        task?.cancel()
        isLoading = false
    }
}

/// The frame of a page: reads its data, and shows problems and the title.
struct PageContent<Value: Sendable, Query: Equatable, Content: View>: View {
    let model: AppModel
    let title: String
    var subtitle: (Value) -> String = { _ in "" }
    /// What the data depends on, such as the filters.
    let query: Query
    let load: @MainActor (Session) async throws -> Value
    @ViewBuilder let content: (Value) -> Content

    @State private var loader = PageLoader<Value>()

    var body: some View {
        Group {
            if let value = loader.value {
                content(value)
                    .bar {
                        if let problem = loader.problem, model.connection == .fine {
                            ProblemLabel(text: problem)
                                .lineLimit(4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(.bar)
                        }
                    }
            } else if let problem = loader.problem {
                ContentUnavailableView {
                    Label(trLabel("MainForm", "PageError.Label"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(problem).textSelection(.enabled)
                } actions: {
                    Button(trLabel("MainForm", "TryNow.Label")) { reload(restarts: true) }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(SDSManagerApp.fullName)
        .navigationSubtitle([title, loader.value.map(subtitle) ?? ""].filter { !$0.isEmpty }.joined(separator: " — "))
        .onAppear { reload(restarts: true) }
        .onDisappear { loader.cancel() }
        .onChange(of: query) { reload(restarts: true) }
        .onChange(of: model.pageRevision) { reload(restarts: false) }
    }

    private func reload(restarts: Bool) {
        guard let session = model.session else { return }
        loader.load(restarts: restarts) { try await load(session) } failed: { model.checkConnection() }
    }
}

extension PageContent where Query == Bool {
    init(model: AppModel, title: String, subtitle: @escaping (Value) -> String = { _ in "" },
         load: @escaping @MainActor (Session) async throws -> Value, @ViewBuilder content: @escaping (Value) -> Content) {
        self.init(model: model, title: title, subtitle: subtitle, query: true, load: load, content: content)
    }
}

extension View {
    /// Puts a bar above the view. A table would draw its column titles below a bar in the safe area.
    func bar(@ViewBuilder _ bar: () -> some View) -> some View {
        VStack(spacing: 0) {
            bar()
            self.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A row of filters above a table.
struct FilterBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) { content }.padding(.horizontal, 12).padding(.vertical, 8)
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// A search field in the toolbar that asks the server when the typing pauses.
struct ServerSearch: ViewModifier {
    @Binding var text: String
    let prompt: String
    @State private var typed = ""

    func body(content: Content) -> some View {
        content
            .searchable(text: $typed, placement: .toolbar, prompt: Text(prompt))
            .task(id: typed) {
                if !typed.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
                if !Task.isCancelled { text = typed.trimmingCharacters(in: .whitespaces) }
            }
    }
}
