// SPDX-License-Identifier: GPL-3.0-or-later
// Sends the chosen drivers of a pack to the server.
import Foundation

public enum PackStage: Sendable { case packing(Double), sending(Double) }

extension Session {
    /// Creates the driver groups that are missing, then packs and sends the drivers.
    /// - Parameter description: For the new groups.
    public func send(_ batch: DriverBatch, of root: String, description: String, architectures: [String], isEnabled: Bool,
                     progress: @escaping @Sendable (PackStage) -> Void) async throws -> Job {
        let folder = try TemporaryFolder(), zip = folder.path + "/drivers.zip"
        progress(.packing(0))
        try await Work.run({ progress(.packing($0)) }) { try DriverPacks.pack(batch.infFiles, of: root, to: zip, $0) }
        progress(.sending(0))
        let upload = try await self.upload(URL(filePath: zip)) { progress(.sending($0)) }
        withExtendedLifetime(folder) {} // until here
        do {
            // Last, so that nothing is left behind when the packing or the upload fails.
            var names: [String] = []
            let known = batch.targets.isEmpty ? [] : try await driverGroups()
            for target in batch.targets {
                if let group = known.first(where: { $0.name.caseInsensitiveCompare(target.groupName) == .orderedSame }) {
                    names.addOnce(group.name)
                } else {
                    names.addOnce(try await createDriverGroup(target.group(description: description)).name)
                }
            }
            return try await addDrivers(from: .upload(upload), architectures: architectures, groups: names, isEnabled: isEnabled)
        } catch {
            await discardUpload(upload)
            throw error
        }
    }
}
