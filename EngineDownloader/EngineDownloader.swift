import BackgroundAssets
import ExtensionFoundation
import StoreKit

/// Fetches KoTube's Apple-hosted asset packs (the YouTube engine, see `EnginePack` in the app) when the
/// system schedules it: at install, on app updates, and when a new pack version is published. Apple
/// hosts and signs the packs; this only says which to take, and KoTube has just the one.
@main
struct EngineDownloader: StoreDownloaderExtension {
    func shouldDownload(_ assetPack: AssetPack) -> Bool {
        assetPack.id == "engine"
    }
}
