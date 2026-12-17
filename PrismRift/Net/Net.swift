import Foundation
import Network

/// The room host. Runs on the phone that created the room. Every phone, the host's own UI included,
/// talks to it through a GameClient. Android and iPhone clients speak the same newline-JSON protocol.
final class GameServer {
    let logic: RoomLogic
    private let q = DispatchQueue(label: "prism.server")
    private var listener: NWListener?
    private var conns: [Int: NWConnection] = [:]
    private var lastHeard: [Int: Date] = [:]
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
        t.setEventHandler { [weak self] in
            guard let self else { return }
            // a phone silent for 30 s has gone: hold its seat
            let now = Date()
            for (id, at) in self.lastHeard where now.timeIntervalSince(at) > 30 { self.lost(id) }
            self.dispatch(self.logic.tick())
        }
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
                        let out: [RoomLogic.Out], reason: String?, id: Int?
                        switch m.str("t") {
                        case "hello":
                            let r = self.logic.hello(name: m.str("name")); out = r.out; reason = r.reject; id = r.id
                        case "rejoin":
                            let r = self.logic.rejoin(id: m.int("id"), token: m.str("token"))
                            out = r.out; reason = r.reject; id = r.ok ? m.int("id") : nil
                        default: continue
                        }
                        if let reason {
                            c.send(content: Wire.encode(["t": "reject", "reason": reason]), completion: .contentProcessed { _ in c.cancel() })
                            return
                        }
                        playerId = id!
                        if let old = self.conns[playerId], old !== c { old.cancel() }
                        self.conns[playerId] = c
                        self.lastHeard[playerId] = Date()
                        self.dispatch(out)
                    } else if m.str("t") == "leave" {
                        self.drop(playerId)
                        return
                    } else {
                        self.lastHeard[playerId] = Date()
                        self.dispatch(self.logic.message(m, from: playerId))
                    }
                }
                if done || error != nil {
                    if playerId > 0, self.conns[playerId] === c { self.lost(playerId) } else { c.cancel() }
                    return
                }
                receive()
            }
        }
        receive()
    }

    /// Left on purpose: free the seat now.
    private func drop(_ id: Int) {
        conns.removeValue(forKey: id)?.cancel()
        lastHeard[id] = nil
        dispatch(logic.drop(id))
    }

    /// Link died: keep the seat for 45 s so the phone can rejoin.
    private func lost(_ id: Int) {
        guard let c = conns.removeValue(forKey: id) else { return }
        c.cancel()
        lastHeard[id] = nil
        dispatch(logic.disconnect(id))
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
            if err != nil { self?.q.async { self?.lost(id) } }
        })
    }
}

/// One link to a room: a phone on the same Wi-Fi, or the online relay server. Sends the given first line
/// (hello, create, join or rejoin), keeps the link alive with pings, and delivers every message on the main thread.
final class GameClient {
    var onMessage: (JSON) -> Void = { _ in }
    var onDisconnected: () -> Void = {}
    private var conn: NWConnection?
    private let q = DispatchQueue(label: "prism.client")
    private var closed = false
    private var ready = false
    private var lastHeard = Date()
    private var pinger: DispatchSourceTimer?
    /// True when talking to the online server over a WebSocket: one JSON object per text message.
    private var ws = false

    /// `host` is an IP or name for a plain TCP room, or a ws:// / wss:// URL for the online server.
    func connect(host: String, port: UInt16 = Rules.port, first: JSON, failMsg: String, onFail: @escaping (String) -> Void) {
        let c: NWConnection
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        if host.contains("://"), let url = URL(string: host) {
            ws = true
            let params = NWParameters(tls: url.scheme == "wss" ? NWProtocolTLS.Options() : nil, tcp: tcp)
            let wsOpts = NWProtocolWebSocket.Options()
            wsOpts.autoReplyPing = true
            params.defaultProtocolStack.applicationProtocols.insert(wsOpts, at: 0)
            c = NWConnection(to: .url(url), using: params)
        } else {
            c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(rawValue: Rules.port)!,
                             using: NWParameters(tls: nil, tcp: tcp))
        }
        conn = c
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.ready = true
                self.lastHeard = Date()
                self.send(first)
                self.receive(Data())
                self.startPings()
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

    /// Ping every 4 s; 12 s without hearing anything means the link is dead.
    private func startPings() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 4, repeating: 4)
        t.setEventHandler { [weak self] in
            guard let self, !self.closed else { return }
            if Date().timeIntervalSince(self.lastHeard) > 12 { self.conn?.cancel(); self.lost(); return }
            self.send(["t": "ping"])
        }
        t.resume()
        pinger = t
    }

    private func receive(_ carry: Data) {
        if ws { receiveMessage(); return }
        var buffer = carry
        conn?.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty { buffer.append(data); self.lastHeard = Date() }
            let msgs = Wire.takeLines(&buffer).compactMap(Wire.decode).filter { $0.str("t") != "pong" }
            if !msgs.isEmpty { DispatchQueue.main.async { msgs.forEach { self.onMessage($0) } } }
            if done || error != nil { self.lost(); return }
            self.receive(buffer)
        }
    }

    private func receiveMessage() {
        conn?.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lastHeard = Date()
                var buffer = data
                buffer.append(0x0A)
                let msgs = Wire.takeLines(&buffer).compactMap(Wire.decode).filter { $0.str("t") != "pong" }
                if !msgs.isEmpty { DispatchQueue.main.async { msgs.forEach { self.onMessage($0) } } }
            }
            if error != nil { self.lost(); return }
            self.receiveMessage()
        }
    }

    private func frame(_ o: JSON) -> (Data, NWConnection.ContentContext) {
        guard ws else { return (Wire.encode(o), .defaultMessage) }
        var d = Wire.encode(o)
        if d.last == 0x0A { d.removeLast() }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        return (d, NWConnection.ContentContext(identifier: "msg", metadata: [meta]))
    }

    private func lost() {
        guard !closed else { return }
        closed = true
        pinger?.cancel(); pinger = nil
        DispatchQueue.main.async { self.onDisconnected() }
    }

    func send(_ o: JSON) {
        let (d, ctx) = frame(o)
        conn?.send(content: d, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
    }

    /// Close without firing onDisconnected. Pass `leave` to free the seat at once.
    func close(leave: Bool = false) {
        closed = true
        pinger?.cancel(); pinger = nil
        guard let c = conn else { return }
        conn = nil
        if leave && ready {
            let (d, ctx) = frame(["t": "leave"])
            c.send(content: d, contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
        } else {
            c.cancel()
        }
    }
}
