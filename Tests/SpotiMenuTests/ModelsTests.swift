import Foundation
import Testing
@testable import SpotiMenu

@Suite struct ModelsTests {
    @Test func dekodiertSong() throws {
        let s = try PlaybackState(json: fixture("playing-track.json"))
        #expect(s.isPlaying == true)
        #expect(s.item?.title == "Nein")
        #expect(s.item?.subtitle == "Bonez MC, RAF Camora")
        #expect(s.item?.tertiary == "Palmen aus Plastik 2")
        #expect(s.item?.saveableURI == "spotify:track:6AeDcN4Qqe71Jp4p46uyID")
        #expect(s.item?.artworkURL?.absoluteString == "https://i.scdn.co/image/ab67616d0000b273ebd4538e6787f7d7950d663d")
        #expect(s.progressMs == 24455)
        #expect(s.shuffle == true)
        #expect(s.repeatMode == .context)
        #expect(s.device?.supportsVolume == true)
        #expect(s.device?.volumePercent == 100)
        guard case .track(let t) = s.item else { Issue.record("kein Track"); return }
        #expect(t.durationMs == 194986)
    }

    @Test func verbindetMehrereInterpretenMitKomma() throws {
        // Die Fixture hat zwei Interpreten (Bonez MC, RAF Camora).
        let s = try PlaybackState(json: fixture("playing-track.json"))
        guard case .track(let t) = s.item else { Issue.record("kein Track"); return }
        #expect(t.artist == "Bonez MC, RAF Camora")
        #expect(s.item?.subtitle == "Bonez MC, RAF Camora")
    }

    @Test func dekodiertEpisodeMitShowStattInterpret() throws {
        let s = try PlaybackState(json: fixture("playing-episode.json"))
        #expect(s.item?.title == "#276 - Ist dein Vatter Glazer?")
        #expect(s.item?.subtitle == "DWIDSwoch - Fußball, Fankultur, Groundhopping")
        #expect(s.item?.tertiary == nil)
        #expect(s.item?.saveableURI == nil)
        #expect(s.item?.artworkURL?.absoluteString == "https://i.scdn.co/image/ab6765630000ba8a80c996f5ab382e296e25a4f7")
        #expect(s.repeatMode == .off)
    }

    @Test func dekodiertLokaleDateiOhneCover() throws {
        let s = try PlaybackState(json: fixture("local-file.json"))
        guard case .localFile(let f) = s.item else { Issue.record("keine lokale Datei"); return }
        #expect(f.title == "Nein")
        #expect(f.durationMs == 194986)
        #expect(s.item?.artworkURL == nil)
        #expect(s.item?.saveableURI == nil)
    }

    @Test func dekodiertZustandOhneAktivesGeraet() throws {
        let s = try PlaybackState(json: fixture("no-device.json"))
        #expect(s.device == nil)
        #expect(s.isPlaying == false)
    }

    @Test func dekodiertPausiert() throws {
        let s = try PlaybackState(json: fixture("paused.json"))
        #expect(s.isPlaying == false)
        #expect(s.item?.title == "Nein")
    }

    @Test func dekodiertZustandOhneItem() throws {
        let s = try PlaybackState(json: fixture("playing-no-item.json"))
        #expect(s.item == nil)
        #expect(s.isPlaying == true)
    }

    @Test func dekodiertGeraeteliste() throws {
        struct Wrapper: Decodable { let devices: [Device] }
        let list = try JSONDecoder().decode(Wrapper.self, from: fixture("devices.json")).devices
        #expect(list.count == 2)
        #expect(list[0].id == "device558")
        #expect(list[0].type == "Computer")
        #expect(list[0].isActive == true)
        #expect(list[1].volumePercent == 0)
    }
}
