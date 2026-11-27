#if DEBUG && os(macOS)
import CoreData
import Foundation
import SwiftData

extension EngineCheck {
    /// `KoTube --cloud-schema [--dry-run]`: writes the library's whole schema (every model, every
    /// field, set or not) to iCloud's *development* environment, so it can then be deployed to
    /// production in CloudKit Console. Production only accepts fields that were deployed, and iCloud
    /// only learns a field when a record carrying it is saved, so a field that happens to be empty on
    /// the developer's device (a profile with no photo) never reaches production by itself, and a
    /// TestFlight build that fills it can't sync.
    ///
    /// Needs a development-signed build (it has the iCloud entitlement) and this Mac signed in to
    /// iCloud. Works in a store of its own in a temporary folder: the library isn't opened. Apple's
    /// API refuses to run against production. `--dry-run` only prints what would be sent.
    static func cloudSchemaAndExit() -> Never {
        let dryRun = CommandLine.arguments.contains("--dry-run")
        guard LibraryStore.hasCloudEntitlement else {
            print("✗ This build has no iCloud entitlement (it has to be signed for development, not unsigned)."); exit(2)
        }
        guard let model = NSManagedObjectModel.makeManagedObjectModel(for: LibraryStore.models.map { $0 as any PersistentModel.Type }) else {
            print("✗ Couldn't make the data model."); exit(1)
        }
        let folder = URL.temporaryDirectory.appending(path: "KoTubeSchema-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let description = NSPersistentStoreDescription(url: folder.appending(path: "Schema.store"))
            description.cloudKitContainerOptions = NSPersistentCloudKitContainerOptions(containerIdentifier: LibraryStore.cloudContainer)
            description.setOption(true as NSNumber, forKey: NSPersistentHistoryTrackingKey)
            description.shouldAddStoreAsynchronously = false
            let container = NSPersistentCloudKitContainer(name: "KoTubeSchema", managedObjectModel: model)
            container.persistentStoreDescriptions = [description]
            var loadError: Error?
            container.loadPersistentStores { _, error in loadError = error }
            if let loadError { throw loadError }
            for entity in model.entities.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }) {
                print("\(entity.name ?? "?"): \(entity.attributesByName.keys.sorted().joined(separator: ", "))")
            }
            try container.initializeCloudKitSchema(options: dryRun ? [.dryRun, .printSchema] : [])
            try? FileManager.default.removeItem(at: folder)
            print(dryRun ? "\n✓ Dry run: nothing was sent."
                         : "\n✓ The development schema now has every model and field. Deploy it to production in CloudKit Console.")
            exit(0)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            print("✗ \(error)")
            exit(1)
        }
    }
}
#endif
