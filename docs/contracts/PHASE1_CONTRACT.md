# Phase 1 BLE contract

Swift 6 strict concurrency, iOS 26+, one app target. Each file under E3Cockpit/BLE/ stays below
250 lines. Swift blocks are declarations only. Omitted bodies and private storage are intentional.
Use Foundation throughout. All wire offsets are zero-based, slices half-open, wire bytes in hex, counts decimal.

[Offline Encryption2](../encryption2_spec.md) plus the [Phase 0 capture profile](../../phase0_python/verify_auth_and_capture.py)
and its [pinned reference](../../phase0_python/README.md) define the proposed Gen2 profile.
Neither E3 hardware parity nor any register decoder is verified in this checkout.
## BLE/ScooterBLEConstants.swift
```swift
enum ScooterBLEConstants {
    static let service = "6e400001-0000-0000-006e-696e65626f74"
    static let tx = "6e400002-0000-0000-006e-696e65626f74"
    static let rx = "6e400004-0000-0000-006e-696e65626f74"
    static let app: UInt8 = 0x3E
    static let ble: UInt8 = 0x21
}
enum Opcode: UInt8, Sendable {
    case read = 0x01, write = 0x02, writeNR = 0x03, readACK = 0x04, writeACK = 0x05
    case preComm = 0x5B, setPwd = 0x5C, auth = 0x5D
}
```

App TX writes to 0002. RX subscribes to 0004. Exclude secondary write 0003.
Use the E3 capture default 21, never probe generic board 04 automatically. Opcode recognition
grants no transmit permission. Only handshake steps and verified reads are allowed in Phase 1.
## BLE/Encryption2Crypto.swift
```swift
enum CryptoError: Error, Sendable {
    case invalidSize, commonCrypto(Int32), invalidOutput, badMAC, replay, exhausted, wrongMode
}
enum CipherContext: Sendable {
    case preComm(name: Data)
    case sn(key: Data, challenge: Data)
}
protocol Encryption2Crypto: Sendable {
    func encryptBlock(_ block: Data, key: Data) throws -> Data
    func deriveKey(_ first: Data, _ second: Data) throws -> Data
    func nonce(counter: UInt16, challenge: Data) throws -> Data
    func ctr(_ body: Data, key: Data, nonce: Data) throws -> Data
    func mac(header: Data, body: Data, key: Data, nonce: Data) throws -> Data
    func seal(_ plain: Data, using context: CipherContext, counter: UInt16) throws -> Data
    func open(_ wire: Data, using context: CipherContext, lastRX: UInt16) throws -> Opened
}
struct Opened: Sendable { let plain: Data; let counter: UInt16 }
```

- Stateless CommonCrypto only. Never CryptoKit. E is CCCrypt with kCCEncrypt, kCCAlgorithmAES128,
  kCCOptionECBMode alone, nil IV, exactly 16 bytes each for key, input and output capacity.
  Require kCCSuccess and 16 bytes written. No padding. Decryption also uses E.
- K(a,b) = CC_SHA1(first16(a) || first16(b))[0..<16], right-zero-fill short inputs.
  Gen2 F = 97 CF B8 02 84 41 43 DE 56 00 2B 3B 34 78 0A 5D.
  PRE_COMM uses K(exact UTF-8 device name,F) and repeats E(F) across the body, per the
  capture code's Gen2 override of the generic zero defaults. Require a nonempty name.
- SN requires 16-byte key and challenge. Nonce N = BE32(zero-extended counter) || challenge[0..<8] || 00.
  A(i) = 01 || N || 00 || UInt8(i). XOR body chunks with E(A(i)), starting at 1.
  Truncate only the last keystream block to fit. Same operation both ways.
- MAC over plaintext H and B below. X = E(59 || N || 00 || UInt8(B.count)).
  For H then each successive 16-byte chunk of B, X = E(X XOR zeroRightPad16(chunk)).
  Pad H separately. No extra block. mac returns X[0..<4]. Wire tag = mac XOR E(A(0))[0..<4].
- Validate envelope before slicing. Mode comes from state. Reject zero in SN and nonzero in PRE_COMM.
  SN requires counter > lastRX. Compare all four tag bytes in constant time before exposing plaintext.
  PRE_COMM requires exact reserved zeros and checksum. No fallback, counter mutation or plaintext on error.
## BLE/NinebotFrameCodec.swift
```swift
struct Frame: Sendable {
    let source, destination: UInt8
    let opcode: Opcode
    let index: UInt8
    let payload: Data
}
enum FrameError: Error, Sendable {
    case sync, length, opcode(UInt8), checksum, invalidWriteLimit, unexpectedReply
}
protocol NinebotFrameCodec: Sendable {
    func build(_ frame: Frame) throws -> Data
    func parse(_ plain: Data) throws -> Frame
    func validateWire(_ wire: Data) throws
    func checksum(_ body: Data) -> UInt16
    func fragments(_ wire: Data, maxWriteBytes: Int) throws -> [Data]
}
struct FrameAssembler: Sendable {
    init()
    mutating func append(_ notification: Data) throws -> [Data]
    mutating func reset()
}
```

| Bytes | Plain | Wire |
|---|---|---|
| 0..<3 | H = 5A A5 L, L = payload byte count | unchanged |
| 3..<7 | source, destination, opcode, index | encrypted |
| 7..<(7+L) | payload | encrypted |
| (7+L)..<(13+L) | absent | six-byte tail |

B = plain[3...]. Require exact sizes L+7 and L+13. Reject L > 251 to keep B.count in one byte.
PRE_COMM tail = 00 00 || LE16((~sum(B)) & 0xFFFF) || 00 00, using wide sum.
SN tail = tag[4] || BE16(counter). No legacy checksum. TX source 3E, RX reverses endpoints.
READ index = register, payload = [length]. Require readACK, same index and exactly length bytes.

Seal once, split contiguously by positive [maximumWriteValueLength(for:)](https://developer.apple.com/documentation/corebluetooth/cbperipheral/maximumwritevaluelength%28for%3A%29)
for the selected write type (already payload bytes). No fragment headers. RX scans for 5A A5,
keeps a trailing lone 5A, waits for L then consumes exactly L+13 without scanning inside ciphertext.
On impossible L advance one byte and rescan. Emit all complete wires in order, retain at most
263 incomplete bytes. Reset on session loss. Pipeline is append → validateWire → open → parse → match.
## BLE/HandshakeManager.swift
```swift
enum HandshakeState: Sendable { case idle, awaitingPreComm, awaitingSetPwd, awaitingAuth, ready, failed }
enum HandshakeError: Error, Sendable {
    case invalidState, identityMismatch, missingPairing, denied, pending, rejected, authenticationDenied, invalidCredential
}
struct Pairing: Sendable { let name, serial: Data; let password: Data? }
struct HandshakeManager {
    private(set) var state: HandshakeState
    private(set) var lastRX, lastTX: UInt16
    init()
    mutating func begin(_ pairing: Pairing) throws -> Frame
    mutating func beginRepair(_ pairing: Pairing, replacement: Data,
                              forceRepairConfirmation: Bool) throws -> Frame
    mutating func accept(_ reply: Frame, counter: UInt16) throws -> Frame?
    mutating func reserveTX(for frame: Frame) throws -> UInt16
    func context() throws -> CipherContext
    mutating func commitReadRX(_ counter: UInt16) throws
    mutating func reset()
}
```

Actor-private value, synchronous transitions. begin from idle → awaitingPreComm. All handshake requests
target 21, index 00. Require reversed endpoints and the outstanding opcode on replies.

1. PRE_COMM sends empty payload with counter 0. Require ≥30 reply bytes. Take challenge [0..<16]
   and ASCII serial [16..<30]. Match expected 14-byte serial ignoring ASCII case. Use received bytes
   for AUTH. Enter SN with lastTX = 1, lastRX = 0. Normal flow requires nonzero reply index and
   stored 16-byte password. Otherwise fail closed. Go directly to awaitingAuth.
2. Only beginRepair with explicit forceRepairConfirmation == true can arm one SET_PWD after
   matching PRE_COMM. Require a fresh, device-bound two-step approval (Advanced warning, then
   explicit Force Re-Pair) and confirmed stationary state. Consume authorization once at dispatch.
   In awaitingSetPwd send the 16-byte replacement under K(name,challenge). Index 01 → awaitingAuth.
   Index 00 → pending error, stop. Never retry automatically.
3. AUTH sends serial under K(password,challenge), using replacement only on the repair path.
   Index 01 → ready, retain AUTH key and commit replacement to secure storage only now.
   Any other index fails. accept returns the next request or nil on success.
4. reserveTX gates transmission by phase, returns zero for PRE_COMM, and increments once per SN
   frame (first 2). Keep the counters through AUTH. Commit lastRX only after authenticated matching
   replies, including ready reads. End the session before wrap. Reconnect starts with PRE_COMM.
   The actor rejects reuse of an SN key and nonce prefix during its lifetime.
   On failure invalidate authorization, discard secrets and enter failed. Reset only for a new session.
   No credential, challenge, serial, ident or raw handshake logging.
## BLE/ScooterBLEActor.swift
```swift
enum BLEError: Error, Sendable {
    case unavailable, disconnected, released, timeout, gatt(Int), notReady, invalidApproval, busy
}
struct RepairApproval: Sendable { fileprivate let attempt, token: UUID }
enum LinkEvent: Sendable {
    case ready(maxWriteBytes: Int, withResponse: Bool), received(Data), writable, wrote
    case closed, failed(BLEError)
}
@MainActor protocol GATTLink: AnyObject, Sendable {
    var events: AsyncStream<(UUID, LinkEvent)> { get }
    func connect(device: UUID, session: UUID)
    func write(_ chunk: Data, session: UUID) -> Bool
    func disconnect(session: UUID)
}
actor ScooterBLEActor {
    init(link: any GATTLink, registers: RegisterMap)
    func connect(device: UUID, pairing: Pairing) async throws
    func acknowledgeRepairWarning(device: UUID) throws -> UUID
    func confirmRepair(warning: UUID) throws -> RepairApproval
    func forceRepair(_ approval: RepairApproval, replacement: Data,
                     forceRepairConfirmation: Bool) async throws -> Pairing
    func read<T: Sendable>(_ key: RegisterKey<T>) async -> ProvenancedValue<T>
    func setRiding(_ active: Bool)
    func releaseToSegwayApp() async
}
```

- Use a main-queue NSObject bridge conforming to CBCentralManagerDelegate and CBPeripheralDelegate.
  Keep CB objects on MainActor. Verify service, TX properties and confirmed RX notifications before
  ready. Copy events to one ordered stream, one consumer. Bind callbacks to original connection,
  drain old disconnect before reuse. No independent per-notification tasks or delegate-driven commands.
  GATT writes return false for temporary write-without-response backpressure. Recheck GATT capacity
  atomically with dispatch. Emit the old session's closed event even if cancellation preceded connect.
- Actor owns session UUID, manager, assembler, polling and FIFO. Reserve handshake exclusively before
  any await. No raw send API. Recheck state and one-shot repair permission before first write.
  Only the advanced flow can mint an approval after both steps. Validate its outstanding token,
  device and session, invalidate on cancellation or disconnect. Repair starts a fresh handshake with the retained pairing.
- One in-flight request. Install ID, continuation and ContinuousClock deadline before suspension.
  1.5 s from dequeue through all writes and matching reply. Ready and physical-close waits have
  separate 10 s deadlines. Track wrote per acknowledged chunk and honor writable in unacknowledged
  mode. Buffer a matching early reply until final write completes.
  Check session and request after every await. Ignore echoes, unrelated replies and obsolete events.
- One isolated finish path removes pending state and cancels timer before exactly one resume.
  Handle cancellation before enqueue and while queued via cancellation handler and CancellationError.
  Active cancellation, timeout, integrity failure or link loss invalidate session, fail all waiters,
  reset assembler and disconnect before reuse. Late replies cannot satisfy a repeated read.
- releaseToSegwayApp first blocks reconnect until ContinuousClock.now + 300 s, cancels scans,
  polls and retries, invalidates session and drains callers with released. Request
  [GATT cancellation](https://developer.apple.com/documentation/corebluetooth/cbcentralmanager/cancelperipheralconnection%28_%3A%29)
  even during connection. Return after cancellation is requested. No promise of physical radio release.
- Poll only when ready. Fast every 200–250 ms while riding only (speed, V, A, W). Medium every
  2 s (SoC, both temperatures, odometer, mode, lock). Slow once per authenticated connection
  (serial, firmware, cycles, cell voltages). Coalesce duplicate reads, skip missed ticks, drop queued
  fast polls on ride end. Cadence is a target subject to FIFO throughput. No settings writes.
## BLE/RegisterMap.swift
```swift
enum RegisterError: Error, Sendable { case unverified, duplicate, invalidAddress, length, invalidValue }
struct RegisterRow: Decodable, Sendable {
    let metric, address, access, provenance: String
    let board, register, length: UInt8
    let verification: Verification
    struct Verification: Decodable, Sendable { let method, observed, before_hex, after_hex: String }
}
struct RegisterAddress: Sendable { let board, register, length: UInt8 }
struct RegisterKey<T: Sendable>: Sendable {
    fileprivate let metric: String, expected: RegisterAddress?
    fileprivate let decodePayload: @Sendable (Data) throws -> T
}
extension RegisterKey where T == Double {
    static var speedMPH: Self { get }; static var voltage: Self { get }; static var currentAmps: Self { get }
    static var powerWatts: Self { get }; static var socPercent: Self { get }; static var odometerMiles: Self { get }
    static var batteryCelsius: Self { get }; static var controllerCelsius: Self { get }
}
extension RegisterKey where T == RideMode { static var mode: Self { get } }
extension RegisterKey where T == Bool { static var locked: Self { get } }
extension RegisterKey where T == Int { static var cycles: Self { get } }
extension RegisterKey where T == [Double] { static var cellsVolts: Self { get } }
extension RegisterKey where T == String { static var serial: Self { get }; static var firmware: Self { get } }
struct RegisterMap: Sendable {
    init(json: Data) throws
    func resolve<T: Sendable>(_ key: RegisterKey<T>) throws -> RegisterRow
    func decode<T: Sendable>(_ key: RegisterKey<T>, row: RegisterRow,
                             payload: Data, at: Date) -> ProvenancedValue<T>
}
```

Load [bundled JSON](../../E3Cockpit/Resources/e3pro_registers.json) using the
[exporter schema](../../phase0_python/register_diff.py). Require verified or partially-verified status,
unique measured read rows, matching 0xBBRR address, length 1...251 and owner-confirmed diff evidence.
Resolve only exact metric/board/register/length matches to reviewed decoders. Never infer signedness,
endianness, scale, units or enum codes from observed text. No probing or fallback addresses.
Both JSON copies are empty. All keys have nil expected address until matching hex parity XCTest
against [vectors](../../E3CockpitTests/Fixtures/phase0_test_vectors.json) and verified conversion rules.
Bind speed, voltage, current, soc, temps, odometer, ride_mode, charge_cycles and cell_group_voltages
by exporter label. Watts, lock, serial and firmware lack exporter labels. Skip unresolved polls.
Decode only matched authenticated bytes as .measured at receipt. Return .unavailable on missing
mapping or invalid data. On disconnect mark prior measurements .stale preserving their timestamps.
