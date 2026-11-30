#if DEBUG
import Foundation
import Network

extension EngineCheck {
    /// `MeTube --dns-check`: that requiring encrypted DNS really sends the app's lookups to the chosen
    /// provider (each provider's own check passes only then), and that YouTube still loads. Exits 1 on
    /// a failure.
    static func dnsCheckAndExit() -> Never {
        Task {
            var failures = 0
            func expect(_ label: String, _ ok: Bool) {
                if !ok { failures += 1 }
                print("\(ok ? "✓" : "✗") \(label)")
            }
            // Off: neither provider's own check passes (the network's resolver answers).
            EncryptedDNS.require(nil)
            expect("off: Cloudflare doesn't answer", !(await EncryptedDNS.confirms(.cloudflare)))
            expect("off: Quad9 doesn't answer", !(await EncryptedDNS.confirms(.quad9)))
            expect("off: YouTube loads", await EncryptedDNS.reachesYouTube())
            if await EncryptedDNS.deviceEncrypts() {
                // Its own comes first, whatever is asked for: lookups are encrypted, by neither provider.
                print("  (this device has an encrypted DNS of its own)")
                EncryptedDNS.require(EncryptedDNS.Provider.cloudflare.resolver)
                expect("device's own first: Cloudflare doesn't answer", !(await EncryptedDNS.confirms(.cloudflare)))
                expect("device's own first: YouTube loads", await EncryptedDNS.reachesYouTube())
                EncryptedDNS.require(nil)
                print(failures == 0 ? "All DNS checks passed." : "\(failures) DNS check(s) failed.")
                exit(failures == 0 ? 0 : 1)
            }
            // Each provider required: its own check passes, the other's doesn't, and YouTube loads.
            EncryptedDNS.require(EncryptedDNS.Provider.cloudflare.resolver)
            expect("Cloudflare required: Cloudflare answers", await EncryptedDNS.confirms(.cloudflare))
            expect("Cloudflare required: YouTube loads", await EncryptedDNS.reachesYouTube())
            EncryptedDNS.require(EncryptedDNS.Provider.quad9.resolver)
            expect("Quad9 required: Quad9 answers", await EncryptedDNS.confirms(.quad9))
            expect("Quad9 required: YouTube loads", await EncryptedDNS.reachesYouTube())
            EncryptedDNS.require(nil)
            print(failures == 0 ? "All DNS checks passed." : "\(failures) DNS check(s) failed.")
            exit(failures == 0 ? 0 : 1)
        }
        dispatchMain()
    }
}
#endif
