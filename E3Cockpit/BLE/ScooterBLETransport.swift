import Foundation
import Synchronization

enum BLEError: Error, Sendable, Equatable {
    case unavailable, disconnected, released, timeout, gatt(Int), notReady, invalidApproval, busy
}

enum LinkEvent: Sendable, Equatable {
    case ready(maxWriteBytes: Int, withResponse: Bool), received(Data), writable, wrote, writeFailed, closed, failed(BLEError)
}

@MainActor protocol GATTLink: AnyObject, Sendable {
    var events: AsyncStream<(UUID, LinkEvent)> { get }
    func connect(device: UUID, session: UUID)
    /// Return false only when a write without response would exceed GATT capacity.
    func write(_ chunk: Data, session: UUID) -> Bool
    /// Emit .closed for this session when it can no longer issue callbacks or write.
    func disconnect(session: UUID)
}

@MainActor protocol BackgroundGATTLink: GATTLink {
    func pauseRSSIPoll()
    func resumeRSSIPoll()
    func queuePendingBackgroundConnect(device: UUID)
}

extension BackgroundGATTLink {
    func pauseRSSIPoll() {}
    func resumeRSSIPoll() {}
    func queuePendingBackgroundConnect(device: UUID) {}
}

final class BLECommandGate: Sendable {
    private let active = Mutex(true)

    func invalidate() { active.withLock { $0 = false } }

    @MainActor func connect(_ link: any GATTLink, device: UUID, session: UUID) {
        active.withLock { if $0 { link.connect(device: device, session: session) } }
    }

    @MainActor func write(
        _ link: any GATTLink, chunk: Data, session: UUID, deadline: ContinuousClock.Instant
    ) -> Bool {
        active.withLock {
            guard $0, ContinuousClock.now < deadline else { return false }
            return link.write(chunk, session: session)
        }
    }
}

enum ReplyWait {
    case opened(CheckedContinuation<Opened, any Error>)
    case writeOnly(CheckedContinuation<Void, any Error>)

    func resume(throwing error: any Error) {
        switch self {
        case .opened(let continuation): continuation.resume(throwing: error)
        case .writeOnly(let continuation): continuation.resume(throwing: error)
        }
    }
}

struct BLEPendingRequest {
    let id: UUID
    let request: Frame
    let fast: Bool
    var retried = false
    var probe = false
    let wait: ReplyWait
}

struct BLEInFlightRequest {
    let pending: BLEPendingRequest
    let deadline: ContinuousClock.Instant
    let timer: Task<Void, Never>
    var chunks: ArraySlice<Data> = []
    var dispatching = false
    var awaitingACK = false
    var blocked = false
    var earlyWake = false
    var reply: Opened?
}
