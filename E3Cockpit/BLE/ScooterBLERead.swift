import Foundation

extension ScooterBLEActor {
    func read<T: Sendable>(_ key: RegisterKey<T>) async -> ProvenancedValue<T> {
        await read(key, session: session, fast: false)
    }

    func read<T: Sendable>(_ key: RegisterKey<T>, session expected: UUID?, fast: Bool) async -> ProvenancedValue<T> {
        guard let expected, session == expected, handshake.state == .ready,
              !fast || isRiding == true else { return .unavailable(reason: "Not ready") }
        guard let row = try? registers.resolve(key) else { return .unavailable(reason: "Unverified register") }
        let request = Frame(source: ScooterBLEConstants.app, destination: row.board,
                            opcode: .read, index: row.register, payload: Data([row.length]))
        if fast, hasPending(request) {
            return .unavailable(reason: "Read already pending")
        }
        let started = ContinuousClock.now
        guard let reply = try? await enqueue(request, fast: fast), session == expected,
              let frame = try? codec.parse(reply.plain) else { return .unavailable(reason: "Read failed") }
        let time = started.duration(to: .now).components
        roundTripMs = Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        return registers.decode(key, row: row, payload: frame.payload, at: Date())
    }

}
