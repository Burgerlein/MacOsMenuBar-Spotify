import Testing
import Foundation
@testable import SpotiMenu

// MARK: - Testhilfen

private final class DeviceClient: SpotifyControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: PlaybackState?
    private var _devices: Result<[Device], Error>
    private var _calls: [String] = []
    private var _transferGate: TransferGate?
    private var _devicesGate: TransferGate?
    private var _transferError: Error?

    init(state: PlaybackState?, devices: Result<[Device], Error> = .success([])) {
        _state = state
        _devices = devices
    }

    var calls: [String] { lock.withLock { _calls } }
    func count(_ name: String) -> Int { calls.filter { $0 == name }.count }
    func setState(_ s: PlaybackState?) { lock.withLock { _state = s } }
    func setDevices(_ r: Result<[Device], Error>) { lock.withLock { _devices = r } }
    func holdDevices(at g: TransferGate?) { lock.withLock { _devicesGate = g } }
    func failTransfer(with e: Error?) { lock.withLock { _transferError = e } }
    func holdTransfer(at g: TransferGate?) { lock.withLock { _transferGate = g } }

    func playbackState() async throws -> PlaybackState {
        let s = lock.withLock { () -> PlaybackState? in _calls.append("state"); return _state }
        guard let s else { throw SpotifyError.nothingPlaying }
        return s
    }
    func devices() async throws -> [Device] {
        let (r, gate) = lock.withLock { () -> (Result<[Device], Error>, TransferGate?) in
            _calls.append("devices"); return (_devices, _devicesGate)
        }
        await gate?.wait()
        return try r.get()
    }
    func transfer(toDeviceID id: String) async throws {
        let gate = lock.withLock { () -> TransferGate? in _calls.append("transfer:\(id)"); return _transferGate }
        await gate?.wait()
        if let e = lock.withLock({ _transferError }) { throw e }
    }
    func play() async throws {}
    func pause() async throws {}
    func next() async throws {}
    func previous() async throws {}
    func seek(toMs: Int) async throws {}
    func setVolume(percent: Int) async throws {}
    func setShuffle(_ on: Bool) async throws {}
    func setRepeat(_ mode: RepeatMode) async throws {}
    func save(uri: String) async throws {}
    func unsave(uri: String) async throws {}
    func isSaved(uri: String) async throws -> Bool { false }
}

private final class TransferGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    var waiterCount: Int { lock.withLock { waiters.count } }
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if opened { return true }
                waiters.append(c)
                return false
            }
            if now { c.resume() }
        }
    }
    func open() {
        let w = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            opened = true
            defer { waiters = [] }
            return waiters
        }
        w.forEach { $0.resume() }
    }
}

@MainActor
private final class NoopObserver: SystemStateObserving {
    func start(_ handler: @escaping @MainActor (SystemSignal) -> Void) {}
    func stop() {}
}

@MainActor
private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<10_000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("eventually: Bedingung nie erfuellt")
}

private func device(_ id: String?, _ name: String, active: Bool = false) -> Device {
    Device(spotifyID: id, name: name, type: "Smartphone", isActive: active, supportsVolume: true, volumePercent: 50)
}

private func playing() throws -> PlaybackState { try PlaybackState(json: fixture("playing-track.json")) }

private let handy = device("handy-1", "Tims iPhone")
private let rechner = device("mac-1", "Tims Mac", active: true)

// MARK: - Tests

@MainActor
struct DeviceListTests {
    private func makeStore(_ client: DeviceClient) -> PlayerStore {
        PlayerStore(client: client, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    }

    @Test func geraeteWerdenNurBeiOffenemPopoverGeladen() async {
        let client = DeviceClient(state: nil, devices: .success([rechner, handy]))
        let model = AppModel(client: client, observer: NoopObserver(), sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
        // Zu: auch nach einer Abfrage keine Geraeteabfrage.
        await model.store.refresh()
        await Task.yield()
        #expect(client.count("devices") == 0)

        model.setPopoverOpen(true)
        await eventually { model.store.devices.count == 2 }
        #expect(client.count("devices") == 1)

        model.setPopoverOpen(false)
        await model.store.refresh()
        #expect(client.count("devices") == 1)
    }

    @Test func wechselSetztAktivesGeraetSofortUndGleichtAb() async throws {
        let client = DeviceClient(state: try playing(), devices: .success([rechner, handy]))
        let store = makeStore(client)
        await store.refresh()
        await store.loadDevices()
        let gate = TransferGate()
        client.holdTransfer(at: gate)

        let action = Task { await store.transfer(to: handy) }
        await eventually { gate.waiterCount == 1 }   // Befehl unterwegs, Antwort steht aus
        #expect(store.state?.device?.id == handy.id)
        #expect(store.state?.device?.name == "Tims iPhone")
        #expect(store.devices.first { $0.id == handy.id }?.isActive == true)
        #expect(store.devices.first { $0.id == rechner.id }?.isActive == false)
        #expect(client.calls.contains("transfer:handy-1"))

        gate.open()
        await action.value
        #expect(store.reconciles.count == 1)   // Abgleich ist eingeplant
    }

    @Test func leereGeraetelisteFuehrtZuNoDevice() async {
        let client = DeviceClient(state: nil, devices: .success([]))
        let store = makeStore(client)
        await store.loadDevices()
        #expect(store.devices.isEmpty)
        #expect(store.phase == .noDevice)
    }

    @Test func http204BeiGeraetenIstLeereListeUndAendertPhaseNicht() async throws {
        let client = DeviceClient(state: try playing(), devices: .failure(SpotifyError.nothingPlaying))
        let store = makeStore(client)
        await store.refresh()
        #expect(store.phase == .playing)
        await store.loadDevices()
        #expect(store.devices.isEmpty)
        #expect(store.phase == .playing)
    }

    @Test func leereListeUeberschreibtLaufendeWiedergabeNicht() async throws {
        let client = DeviceClient(state: try playing(), devices: .success([]))
        let store = makeStore(client)
        await store.refresh()
        await store.loadDevices()
        #expect(store.phase == .playing)
    }

    @Test func geraetOhneSpotifyIdWirdNieUebertragen() async throws {
        let client = DeviceClient(state: try playing(), devices: .success([]))
        let store = makeStore(client)
        await store.refresh()
        let before = store.state?.device
        await store.transfer(to: device(nil, "Eingeschraenkt"))
        #expect(client.calls.allSatisfy { !$0.hasPrefix("transfer") })
        #expect(store.state?.device == before)
        #expect(store.reconciles.isEmpty)
    }

    @Test func fehlgeschlageneAbfrageBehaeltBisherigeListe() async {
        let client = DeviceClient(state: nil, devices: .success([rechner, handy]))
        let store = makeStore(client)
        await store.loadDevices()
        client.setDevices(.failure(SpotifyError.transport("offline")))
        await store.loadDevices()
        #expect(store.devices.count == 2)
    }

    @Test func gleichnamigeGeraeteOhneIdWerdenZusammengefasst() {
        let a = device(nil, "Lautsprecher")
        let b = device(nil, "Lautsprecher")
        let result = PlayerStore.uniqueDevices([rechner, a, handy, b])
        #expect(result.map(\.id) == ["mac-1", "Lautsprecher", "handy-1"])
        #expect(Set(result.map(\.id)).count == result.count)
    }

    @Test func nurGeraeteMitIdUndNichtAktivSindWaehlbar() {
        #expect(DeviceList.canSelect(handy))
        #expect(!DeviceList.canSelect(rechner))
        #expect(!DeviceList.canSelect(device(nil, "Eingeschraenkt")))
    }

    @Test func ueberholteGeraeteantwortNachWechselWirdVerworfen() async throws {
        let client = DeviceClient(state: try playing(), devices: .success([rechner, handy]))
        let store = makeStore(client)
        await store.refresh()
        await store.loadDevices()
        let gate = TransferGate()
        client.holdDevices(at: gate)
        let stale = Task { await store.loadDevices() }   // Antwort kennt den Wechsel noch nicht
        await eventually { gate.waiterCount == 1 }

        await store.transfer(to: handy)
        gate.open()
        await stale.value
        #expect(store.devices.first { $0.id == handy.id }?.isActive == true)
        #expect(store.devices.first { $0.id == rechner.id }?.isActive == false)
    }

    @Test func gescheiterterWechselLaedtGeraetelisteNeu() async throws {
        let client = DeviceClient(state: try playing(), devices: .success([rechner, handy]))
        let store = makeStore(client)
        await store.refresh()
        await store.loadDevices()
        client.failTransfer(with: SpotifyError.transport("offline"))
        await store.transfer(to: handy)
        #expect(client.count("devices") == 2)   // neu geladen
        #expect(store.devices.first { $0.id == rechner.id }?.isActive == true)   // Optimismus zurueckgenommen
    }

    @Test func noDeviceBleibtBeiPollMit204Bestehen() async {
        let client = DeviceClient(state: nil, devices: .success([]))
        let store = makeStore(client)
        await store.loadDevices()
        await store.refresh()   // 204
        #expect(store.phase == .noDevice)
    }

    @Test func noDeviceEndetMitWiedergabezustand() async throws {
        let client = DeviceClient(state: nil, devices: .success([]))
        let store = makeStore(client)
        await store.loadDevices()
        client.setState(try playing())
        await store.refresh()
        #expect(store.phase == .playing)
        client.setState(nil)
        await store.refresh()
        #expect(store.phase == .idle)
    }

    @Test func zeileBleibtOhneAktivesGeraetSolangeGeraeteDa() {
        #expect(DeviceList.current(state: nil, list: [device("a", "A")]) == nil)
        #expect(DeviceList.showsRow(current: nil, list: [device("a", "A")]))
        #expect(!DeviceList.showsRow(current: nil, list: []))
        #expect(DeviceList.caption(phase: .idle, hasCurrent: false) == "Gerät wählen")
        #expect(DeviceList.caption(phase: .playing, hasCurrent: true) == "Läuft auf")
        #expect(DeviceList.caption(phase: .paused, hasCurrent: true) == "Pausiert auf")
    }
}
