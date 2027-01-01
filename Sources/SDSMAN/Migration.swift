// SPDX-License-Identifier: GPL-3.0-or-later
// A migration that runs. It takes long, so the Mac stays awake and quitting asks first.
import Foundation
import Observation
import SDSCore

@MainActor @Observable
final class Migration {
    struct Line: Identifiable { let id: Int, text: String }

    private(set) var lines: [Line] = []
    private(set) var stage = ""
    private(set) var fraction = 0.0
    private(set) var isStopping = false
    /// Nil until it is over.
    private(set) var summary: WdsMigrator.Summary?
    /// The question whether to stop is open.
    var asksToStop = false

    @ObservationIgnored private var migrator: WdsMigrator?
    @ObservationIgnored private var work: Task<Void, Never>?
    var isRunning: Bool { migrator != nil && summary == nil }
    var log: String { lines.map(\.text).joined(separator: "\n") }

    func start(_ session: Session, _ inventory: WdsInventory, _ choices: WdsChoices) {
        guard migrator == nil else { return }
        Notifier.prepare()
        let title = trLabel("WdsMigrationWizard", "Form.Text"), begin = Date.now
        let migrator = WdsMigrator(session, inventory, choices) { [weak self] in self?.add($0, $1) } progressed: { [weak self] stage, fraction in
            guard let self else { return }
            if let stage, !isStopping { self.stage = stage }
            self.fraction = fraction
        }
        self.migrator = migrator
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: title)
        work = Task {
            let summary = await migrator.run()
            ProcessInfo.processInfo.endActivity(awake)
            asksToStop = false
            self.summary = summary
            if Date.now.timeIntervalSince(begin) > 5 { Notifier.tell(title, Self.describe(summary)) }
        }
    }

    /// After the current step.
    func stop() {
        guard isRunning else { return }
        isStopping = true
        stage = tr("WdsMigrationWizard", "StoppingAfterCurrentStep.Message")
        migrator?.stop()
    }

    /// The session is gone, so nothing more can be done.
    func abandon() {
        migrator?.stop()
        work?.cancel()
    }

    static func describe(_ summary: WdsMigrator.Summary) -> String {
        tr("WdsMigrationWizard", "ItemSMigratedSkippedFailed.Message", summary.migrated.formatted(), summary.skipped.formatted(), summary.failed.formatted())
    }

    private func add(_ level: WdsMigrator.Level, _ text: String) {
        let mark = switch level {
        case .info: ""
        case .good: tr("WdsMigrationWizard", "OK.Label")
        case .warning: tr("WdsMigrationWizard", "NOTE.Label")
        case .error: tr("WdsMigrationWizard", "ERROR.Label")
        }
        let time = Date.now.formatted(Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)", timeZone: .current, calendar: .current))
        lines.append(Line(id: lines.count, text: "\(time)  \(mark.padding(toLength: max(9, mark.count + 1), withPad: " ", startingAt: 0))\(text)"))
    }
}

extension AppModel {
    /// Asks the server whether there is a WDS server to migrate from.
    func checkWds() async {
        hasWds = false
        guard let session, isAdmin else { return }
        let isRunning = (try? await session.wdsStatus())?.running == true
        if self.session === session { hasWds = isRunning }
    }

    func migrateFromWds() {
        let migration = Migration()
        self.migration = migration
        present { WdsWizard(model: self, session: $0, migration: migration) }
    }
}
