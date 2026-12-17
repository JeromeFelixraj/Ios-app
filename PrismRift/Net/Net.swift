import Foundation
import Network

/// The room host. Runs on the phone that created the room. Every phone, the host's own UI included,
/// talks to it through a GameClient. Android and iPhone clients speak the same newline-JSON protocol.
final class GameServer {
    let logic: RoomLogic
    private let q = DispatchQueue(label: "prism.server")
    private var listener: NWListener?
    private var conns: [Int: NWConnection] = [:]
    private var timer: DispatchSourceTimer?

    init(mode: String) { logic = RoomLogic(mode: mode) }

    func start(onFail: @escaping (String) -> Void) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options { tcp.noDelay = true }
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Rules.port)!)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { state in
                if case .failed = state { DispatchQueue.main.async { onFail("Couldn't open the room on this network.") } }
            }
            l.start(queue: q)
            listener = l
        } catch {
            onFail("Couldn't open the room: \(error.localizedDescription)")
            return
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in guard let self else { return }; self.dispatch(self.logic.tick()) }
        t.resume()
        timer = t
    }

    func stop() {
        q.async { [self] in
            timer?.cancel(); timer = nil
            listener?.cancel(); listener = nil
            conns.values.forEach { $0.cancel() }
            conns.removeAll()
        }
    }

    private func accept(_ c: NWConnection) {
        var buffer = Data()
        var playerId = -1
        c.start(queue: q)
        func receive() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
                guard let self else { return }
                if let data { buffer.append(data) }
                for line in Wire.takeLines(&buffer) {
                    guard let m = Wire.decode(line) else { continue }
                    if playerId < 0 {
                        guard m.str("t") == "hello" else { continue }
                        let r = self.logic.hello(name: m.str("name"))
                        if let reason = r.reject {
                            c.send(content: Wire.encode(["t": "reject", "reason": reason]), completion: .contentProcessed { _ in c.cancel() })
                            return
                        }
                        playerId = r.id!
                        self.conns[playerId] = c
                        self.dispatch(r.out)
                    } else {
                        self.dispatch(self.logic.message(m, from: playerId))
                    }
                }
                if done || error != nil {
                    if playerId > 0 { self.drop(playerId) } else { c.cancel() }
                    return
                }
                receive()
            }
        }
        receive()
    }

    private func drop(_ id: Int) {
        guard let c = conns.removeValue(forKey: id) else { return }
        c.cancel()
        dispatch(logic.drop(id))
    }

    private func dispatch(_ outs: [RoomLogic.Out]) {
        for o in outs {
            switch o {
            case .to(let id, let j): send(id, Wire.encode(j))
            case .all(let j):
                let d = Wire.encode(j)
                for id in conns.keys { send(id, d) }
            }
        }
    }

    private func send(_ id: Int, _ d: Data) {
        guard let c = conns[id] else { return }
        c.send(content: d, completion: .contentProcessed { [weak self] err in
            if err != nil { self?.q.async { self?.drop(id) } }
        })
    }
}

/// One per phone. Talks to the host and delivers every message on the main thread.
final class GameClient {
    var onMessage: (JSON) -> Void = { _ in }
    var onDisconnected: () -> Void = {}
    private var conn: NWConnection?
    private let q = DispatchQueue(label: "prism.client")
    private var closed = false
    private var ready = false

    func connect(ip: String, name: String, onFail: @escaping (String) -> Void) {
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = 6
        }
        let c = NWConnection(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: Rules.port)!, using: params)
        conn = c
        let failMsg = "Couldn't reach the room. Check the code and that you're on the same Wi-Fi or hotspot."
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.ready = true
                self.send(["t": "hello", "name": name])
                self.receive(Data())
            case .waiting, .failed:
                if !self.ready && !self.closed {
                    self.closed = true
                    c.cancel()
                    DispatchQueue.main.async { onFail(failMsg) }
                } else if case .failed = state { self.lost() }
            default: break
            }
        }
        c.start(queue: q)
        q.asyncAfter(deadline: .now() + 7) { [weak self] in
            guard let self, !self.ready, !self.closed else { return }
            self.closed = true
            c.cancel()
            DispatchQueue.main.async { onFail(failMsg) }
        }
    }

    private func receive(_ carry: Data) {
        var buffer = carry
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { buffer.append(data) }
            let msgs = Wire.takeLines(&buffer).compactMap(Wire.decode)
            if !msgs.isEmpty { DispatchQueue.main.async { msgs.forEach { self.onMessage($0) } } }
            if done || error != nil { self.lost(); return }
            self.receive(buffer)
        }
    }

    private func lost() {
        guard !closed else { return }
        closed = true
        DispatchQueue.main.async { self.onDisconnected() }
    }

    func send(_ o: JSON) {
        conn?.send(content: Wire.encode(o), completion: .contentProcessed { _ in })
    }

    func close() {
        closed = true
        conn?.cancel()
        conn = nil
    }
}
