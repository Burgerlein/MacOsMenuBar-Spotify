import Foundation

private final class BundleToken {}

/// Lädt eine aufgezeichnete Spotify-Antwort aus `Tests/Fixtures/`.
/// Die Dateien werden per project.yml als Ressourcen ins Test-Bundle kopiert
/// (`Bundle.main` ist wegen des App-Hosts das App-Bundle, daher `Bundle(for:)`).
func fixture(_ name: String) -> Data {
    let bundle = Bundle(for: BundleToken.self)
    guard let url = bundle.url(forResource: name, withExtension: nil) else {
        fatalError("Fixture \(name) fehlt im Test-Bundle \(bundle.bundlePath)")
    }
    do { return try Data(contentsOf: url) } catch {
        fatalError("Fixture \(name) nicht lesbar: \(error)")
    }
}
