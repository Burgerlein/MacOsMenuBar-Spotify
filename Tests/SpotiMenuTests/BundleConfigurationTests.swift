import Foundation
import Testing

/// Läuft mit der App als Test-Host: `Bundle.main` ist hier das App-Bundle,
/// nicht das Test-Bundle.
@Suite struct BundleConfigurationTests {
    @Test func appLaeuftOhneDockIcon() throws {
        let plist = try #require(Bundle.main.infoDictionary)
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["CFBundleIdentifier"] as? String == "de.brickmakers.spotimenu")
    }
}
