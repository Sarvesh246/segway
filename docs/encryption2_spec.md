# Segway-Ninebot BLE Protocol: offline copy (Encryption2)

Source: https://nootnooot.codeberg.page/segway-ninebot-ble/
Repository: https://codeberg.org/NootNooot/segway-ninebot-ble (snapshot 2026-12-16)
Copyright 2026 NootNooot, Apache License 2.0. Unofficial reverse-engineered documentation.
Reproduced page by page; only the `--8<--` includes are expanded. Relative links point at the site.
Not verified against our E3 Pro: confirm registers in Phase 0 before trusting them.


---

<!-- page: transport -->

# BLE Transport Layer

The Segway-Ninebot BLE protocol runs over standard BLE GATT. Three service profiles are supported, selected based on hardware generation.

---

## Service & characteristic UUIDs

### Ninebot Custom (primary — modern devices)

This is the primary service used by current Segway-Ninebot vehicles.

| Role | UUID |
|------|------|
| **Service** | `6e400001-0000-0000-006e-696e65626f74` |
| Write (app → device) | `6e400002-0000-0000-006e-696e65626f74` |
| RCTP Write (secondary) | `6e400003-0000-0000-006e-696e65626f74` |
| **Notify (device → app)** | `6e400004-0000-0000-006e-696e65626f74` |
| Test Write (factory) | `6e400005-0000-0000-006e-696e65626f74` |
| Test Notify (factory) | `6e400006-0000-0000-006e-696e65626f74` |

!!! note "UUID structure"
    The UUID suffix `006e-696e65626f74` decodes to `\x00ninebot` in ASCII. The internal codename for this service is **"Hospitality"**.

!!! warning "Characteristic 0004, not 0003"
    The **notify** characteristic is `0004`, not `0003`. Characteristic `0003` is the RCTP Write channel (a secondary write path), not the notification channel. This is a common source of confusion.

### Nordic UART (compatibility)

Older devices and some accessories use the standard Nordic UART Service.

| Role | UUID |
|------|------|
| **Service** | `6e400001-b5a3-f393-e0a9-e50e24dcca9e` |
| Write (TX) | `6e400002-b5a3-f393-e0a9-e50e24dcca9e` |
| Notify (RX) | `6e400003-b5a3-f393-e0a9-e50e24dcca9e` |

### HMSoft (legacy)

Very old devices may use the HMSoft BLE module profile.

| Role | UUID |
|------|------|
| **Service** | `0000ffe0-0000-1000-8000-00805f9b34fb` |
| Notify | `0000ffe1-0000-1000-8000-00805f9b34fb` |

---

## Characteristic roles

| Characteristic | Property | Usage |
|----------------|----------|-------|
| `0002` (RTP Write) | Write | App → device commands |
| `0003` (RCTP Write) | Write | App → device (secondary channel) |
| `0004` (RTCP Notify) | Notify | Device → app responses |
| `0005` (Test Write) | Write | Factory/diagnostic writes |
| `0006` (Test Notify) | Notify | Factory/diagnostic reads |

The app writes encrypted frames to characteristic `0002` and subscribes to notifications on characteristic `0004`.

---

## MTU & fragmentation

BLE packets are fragmented at the GATT MTU boundary:

- **Default MTU**: 20 bytes (BLE 4.0)
- **Negotiated MTU**: Up to 512 bytes (BLE 4.2+)
- Modern devices support MTU negotiation (`mtu_negotiation: true` in device config)

The protocol layer handles reassembly across multiple GATT writes/notifications using the frame sync bytes (`0x5A 0xA5`) and the length field. A state machine scans incoming bytes for the sync pattern, reads the length, and accumulates bytes until a complete frame is received.

!!! warning "App must fragment writes too"
    Fragmentation is **bidirectional**. The device fragments its notifications automatically, but the **app must also split outgoing frames** that exceed the MTU payload size (`MTU - 3` bytes). At the default MTU of 23, the payload limit is **20 bytes**. For example:

    - PRE_COMM encrypted frame = **13 bytes** — fits in one write
    - AUTH encrypted frame = **27 bytes** — must be split into two writes (20 + 7)

    If the app writes more than `MTU - 3` bytes in a single GATT write, the BLE stack may silently truncate the data. The device receives an incomplete frame and never responds. Split large frames into `MTU - 3` byte chunks with a small inter-fragment delay (~10 ms).

### Frame reassembly state machine

```
IDLE ─── see 0x5A ───► HAVE_HEAD ─── see 0xA5 ───► HAVE_BEGIN ──► accumulate
                        │                                           │
                        └── other ──► IDLE              until LENGTH + 13 bytes
                                                                    │
                                                                    ▼
                                                              deliver frame
```

---

## Connection flow

```mermaid
sequenceDiagram
    participant App
    participant Device

    App->>Device: BLE Scan (look for "Ninebot*" / "S1D*" names)
    App->>Device: Connect
    App->>Device: Discover services
    App->>Device: Find write (0002) + notify (0004) characteristics
    App->>Device: Subscribe to notifications (0004)
    App->>Device: Negotiate MTU
    Note over App,Device: Begin authentication handshake
    App->>Device: PRE_COMM (encrypted, non-SN mode)
    Device->>App: auth_param + serial number
    App->>Device: SET_PWD (encrypted, SN mode)
    Device->>App: accepted
    App->>Device: AUTH (encrypted, SN mode)
    Device->>App: authenticated
    Note over App,Device: Normal encrypted communication
```

---

## iOS bonded device behaviour {#ios-bonded}

iOS caches BLE state for bonded (previously connected) peripherals. This creates several pitfalls when reconnecting:

### Stale CCCD state

iOS persists the Client Characteristic Configuration Descriptor (CCCD) across connections. If the app subscribed to notifications (0004) in a previous session, the device may still consider notifications enabled when the next connection starts — but the app hasn't set up its notification handler yet.

**Workaround**: Toggle CCCD off → wait 300 ms → on before starting the handshake:

```python
await notify_char.set_notify(False)
await asyncio.sleep(0.3)
await notify_char.set_notify(True)
```

### Stale notification draining

After re-subscribing, the device may flush cached notifications from the previous session. These arrive before the app sends its first command and will confuse the frame parser if consumed as real responses.

**Workaround**: Start the notification listener immediately (to consume stale data), but don't process frames until a short drain period (~200 ms) has elapsed. Then "activate" the transport for real communication.

### Echo detection

On some iOS reconnections, the device enters a state where it echoes back whatever the app writes instead of processing commands. The PRE_COMM request comes back verbatim as a notification — the app receives its own encrypted frame instead of the device's response.

**Detection**: After sending PRE_COMM, check if the response bytes match the request bytes. If they do, the device is echoing.

**Recovery**: Disconnect, wait 1–2 seconds (escalating delay), and reconnect. The disconnect resets the device's BLE stack. Up to 3 retry attempts with increasing delays (1s, 2s) reliably recovers the connection.

```
Attempt 1: Connect → PRE_COMM → echo detected → disconnect, wait 1s
Attempt 2: Connect → PRE_COMM → echo detected → disconnect, wait 2s
Attempt 3: Connect → PRE_COMM → real response → continue handshake
```

### System device discovery

On iOS, bonded peripherals don't appear in BLE scans. To find them, query the system's connected peripherals using the service UUIDs:

```python
# iOS: find already-connected peripherals by service UUID
connected = FlutterBluePlus.systemDevices([
    Guid("6e400001-0000-0000-006e-696e65626f74"),  # Ninebot Custom
    Guid("6e400001-b5a3-f393-e0a9-e50e24dcca9e"),  # Nordic UART
])
```

These system devices connect instantly (no scan needed) but are more prone to the stale state issues above.

---

## Device discovery

Segway-Ninebot vehicles advertise with BLE names that typically follow these patterns:

| Pattern | Example | Device type |
|---------|---------|-------------|
| `S1DXXXXXXXXXX` | `S1DCA000000000` | Mopeds (E-series) |
| `NBxxxxxxxxxx` | `NB-MK046J2345` | Kick scooters (Max, F-series) |
| `Ninebot-XXXX` | `Ninebot-1234` | Self-balancing vehicles |

The BLE device name is significant — it is used as **key material** during the first two phases of the authentication handshake.


---

<!-- page: protocol -->

# Frame Formats

The Ninebot protocol has evolved through four generations. The current production protocol is **Encryption2** (`0x5A 0xA5` header).

---

## Protocol versions

| Version | Header | Encryption | Max payload | Status |
|---------|--------|------------|-------------|--------|
| Protocol 1 | `55 AA` | Optional XOR | 255 bytes | Legacy |
| Protocol 2 | `5A A5` | Optional XOR | 255 bytes | Legacy |
| **Encryption2** | **`5A A5`** | **AES-128 CTR** | **255 bytes** | **Current** |
| Encryption3 | `5A A5` | AES-128 CTR (V3Auth) | 255 bytes | Newest BLE |
| WiFi v2 | `5A B5` | AES-128 CTR | 65,535 bytes | WiFi only |

### Version selection

Devices report their protocol version and encryption support in their configuration:

```
protocol=2 AND encrypt=2  →  BleEncryption2Protocol2  (current standard)
protocol=2 AND encrypt=3  →  BleEncryption3Protocol2  (newer variant)
protocol=2 AND encrypt=0  →  BleProtocol2             (XOR only)
protocol=1 AND encrypt=2  →  BleEncryption2Protocol1
protocol=1 AND encrypt=0  →  BleProtocol1             (no encryption)
```

### Version constants

```
VERSION_NO_CRYPTO  = 0   →  Protocol 1 or 2 (no AES)
VERSION_MI_CRYPTO  = 1   →  Reserved (Mi encryption, unused)
VERSION_CRYPTO     = 2   →  Encryption2+ (AES-128)
```

---

## Protocol 1 — Legacy (`0x55 0xAA`)

The original Ninebot protocol, still used by very old devices.

```
Offset  Size  Field        Description
──────  ────  ─────        ───────────
  0      1    SYNC_1       0x55
  1      1    SYNC_2       0xAA
  2      1    LENGTH       Payload length + 2 (includes ID and CMD)
  3      1    TARGET_ID    Destination board ID
  4      1    CMD          Command byte
  5      1    INDEX        Register address
  6..    N    PAYLOAD      Command data (N = LENGTH - 2)
  6+N    1    CRC_LO       Checksum low byte
  7+N    1    CRC_HI       Checksum high byte
```

**Total frame size**: `LENGTH + 6` bytes

### Optional XOR encryption (Protocol 1)

When `encryptKey` is set (16 bytes), bytes 3 through end are XOR'd:

```python
for i in range(3, frame_length):
    frame[i] ^= encrypt_key[(i - 3) % len(encrypt_key)]
```

Key derivation for XOR mode:

```python
# password = BT name string (6 chars), random_number = 16-byte from device
key = bytes([(random_number[i] ^ password[i % 6]) & 0xFF for i in range(16)])
```

---

## Protocol 2 — Legacy (`0x5A 0xA5`)

An evolution of Protocol 1 with an added BT_ID field.

```
Offset  Size  Field        Description
──────  ────  ─────        ───────────
  0      1    SYNC_1       0x5A
  1      1    SYNC_2       0xA5
  2      1    LENGTH       Payload length (data bytes only)
  3      1    BT_ID        Always 0x3E (62) — protocol identifier
  4      1    TARGET_ID    Destination board ID
  5      1    CMD          Command byte
  6      1    INDEX        Register address
  7..    N    PAYLOAD      Command data (N = LENGTH)
  7+N    1    CRC_LO       Checksum low byte
  8+N    1    CRC_HI       Checksum high byte
```

**Total frame size**: `LENGTH + 9` bytes

### Differences from Protocol 1

- Header changed from `55 AA` to `5A A5`
- Added `BT_ID` field at offset 3 (always `0x3E`)
- LENGTH counts only payload bytes (not ID+CMD)
- Same XOR encryption scheme available

### BT_ID validation

On receive, the `BT_ID` field is verified — frames with `BT_ID != 0x3E` are silently discarded.

---

## Encryption2 — Current (`0x5A 0xA5`) {#encryption2}

This is the **current production protocol** used by all modern Segway-Ninebot devices.

!!! warning "Same header as Protocol 2"
    Encryption2 uses the **same** `0x5A 0xA5` sync bytes as Protocol 2. The `0x5A 0xB5` header is used exclusively by the **WiFi v2 transport**, not by any BLE protocol. This has been confirmed by decompilation of `BleEncryption2Protocol.java` (field `FRAME_BEGIN = -91`, i.e. `0xA5`).

### Plaintext frame (before encryption)

```
Offset  Size  Field        Description
──────  ────  ─────        ───────────
  0      1    SYNC_1       0x5A
  1      1    SYNC_2       0xA5
  2      1    LENGTH       Payload length (data bytes only)
  3      1    BT_ID        Always 0x3E (62)
  4      1    TARGET_ID    Destination board ID
  5      1    CMD          Command byte
  6      1    INDEX        Register address
  7..    N    PAYLOAD      Command data (N = LENGTH)
```

Plaintext size: `LENGTH + 7` bytes

### Encrypted frame (on the wire)

```
Offset  Size  Field         Description
──────  ────  ─────         ───────────
  0      1    SYNC_1        0x5A           ─┐
  1      1    SYNC_2        0xA5            ├── NOT encrypted
  2      1    LENGTH        Payload length ─┘
  3..    M    CIPHERTEXT    Encrypted(BT_ID ‖ TARGET_ID ‖ CMD ‖ INDEX ‖ PAYLOAD)
  3+M    4    MAC           Authentication tag (SN mode) or padding (non-SN)
  7+M    2    COUNTER       Packet counter (SN mode) or checksum (non-SN)
```

Encrypted size: **`LENGTH + 13`** bytes (plaintext + 6 bytes overhead)

!!! info "First 3 bytes are never encrypted"
    The sync bytes and length field are **always** transmitted in plaintext. Only the payload (starting from BT_ID) is encrypted.

### SN-mode tail (counter > 0)

```
[...ciphertext...][MAC_0][MAC_1][MAC_2][MAC_3][CTR_HI][CTR_LO]
                   └──── 4-byte tag ────┘     └─ 2-byte counter ─┘
```

The counter is a big-endian unsigned 16-bit integer.

### Non-SN-mode tail (counter == 0)

```
[...ciphertext...][0x00][0x00][CSUM_LO][CSUM_HI][0x00][0x00]
                   └───── 6-byte checksum block ──────┘
```

---

## WiFi transport

### Standard WiFi (`0x5A 0xA5`)

Identical frame format to Encryption2 (including header bytes), but encryption can be toggled:

- Encryption off: frame is `LENGTH + 9` bytes (no MAC/counter tail)
- Encryption on: frame is `LENGTH + 15` bytes

### WiFi v2 (extended length, `0x5A 0xB5`)

The **only** protocol that uses `0xB5` as the second sync byte. Supports payloads > 255 bytes with a 2-byte length field and 2-byte register index:

```
Offset  Size  Field         Description
──────  ────  ─────         ───────────
  0      1    SYNC_1        0x5A
  1      1    SYNC_2        0xB5
  2      1    LEN_LO        Payload length, low byte
  3      1    LEN_HI        Payload length, high byte
  4      1    BT_ID         0x3E
  5      1    TARGET_ID     Destination board ID
  6      1    CMD           Command byte
  7      1    INDEX_0       Index byte 0  ─┐
  8      1    INDEX_1       Index byte 1  ─┘  2-byte index
  9..    N    PAYLOAD       Command data
```

Maximum payload: **65,535 bytes**.

---

## Checksums

### 15-bit inverted sum (Protocol 1 & 2)

```python
def checksum(data: bytes, start: int, end: int) -> int:
    total = sum(b & 0xFF for b in data[start:end])
    return (~total) & 0x7FFF
```

| Protocol | Checksum covers |
|----------|----------------|
| Protocol 1 | bytes `[2 .. 5+N]` (LENGTH through end of PAYLOAD) |
| Protocol 2 | bytes `[2 .. 6+N]` (LENGTH through end of PAYLOAD) |

### 16-bit inverted sum (Encryption2 non-SN mode)

```python
def checksum_non_sn(payload: bytes) -> int:
    return (~sum(payload)) & 0xFFFF
```

---

## Wire examples

### Unencrypted read request (Protocol 2)

Reading 2 bytes from register `0x10` on the CTRL board (target_id = `0x01`):

```
5A A5 02 3E 01 01 10 02 [CRC_LO] [CRC_HI]
│  │  │  │  │  │  │  │
│  │  │  │  │  │  │  └── DATA: bytes to read (2)
│  │  │  │  │  │  └── INDEX: register 0x10
│  │  │  │  │  └── CMD: 0x01 (read)
│  │  │  │  └── TARGET_ID: 0x01 (CTRL)
│  │  │  └── BT_ID: 0x3E
│  │  └── LENGTH: 2
│  └── SYNC_2: 0xA5
└── SYNC_1: 0x5A
```

### Encrypted read request (Encryption2)

Same read command, but encrypted:

```
Before encryption:
5A A5 02 3E 01 01 10 02

After encryption:
5A A5 02 [encrypted: 3E 01 01 10 02 + padding] [4-byte MAC] [2-byte counter]
         └──────── ciphertext ────────────────┘

Total: LENGTH + 13 = 15 bytes
```


---

<!-- page: encryption -->

# Encryption Algorithm

The Encryption2 protocol uses AES-128 in a custom CTR-like mode with CBC-MAC authentication. This encryption scheme must be implemented by any software that communicates with Segway-Ninebot vehicles — understanding it is essential for interoperability. This page documents the complete encryption and decryption algorithms, enabling vehicle owners to establish authenticated sessions with their own devices using independent software.

---

## Overview

| Property | Value |
|----------|-------|
| Block cipher | AES-128-ECB |
| Mode | Custom CTR with CBC-MAC (similar to CCM) |
| Key size | 128 bits (16 bytes) |
| Key derivation | SHA-1 of concatenated key pair |
| Tag size | 4 bytes (truncated) |
| Counter | 16-bit, big-endian, monotonically increasing |
| Replay protection | Yes — counter must strictly increase |

!!! warning "Non-standard CTR"
    The CTR mode is **not** standard NIST SP 800-38A CTR. It uses a custom nonce format built from the counter and device serial number. The CBC-MAC construction is similar to, but not identical to, NIST CCM.

---

## Key derivation

Two 16-byte keys are combined and hashed to produce the AES key:

```
Input:  key1[16], key2[16]
Step 1: combined = key1_padded ‖ key2_padded          (32 bytes)
Step 2: hash = SHA-1(combined)                         (20 bytes)
Step 3: aes_key = hash[0:16]                           (first 16 bytes)
```

If `key2` is null, 16 zero bytes are used in its place.

The key pair changes during the authentication handshake:

| Phase | key1 | key2 |
|-------|------|------|
| PRE_COMM | BLE device name | `null` (zeros) |
| SET_PWD | BLE device name | auth parameter (from device) |
| AUTH / COMM | session password | auth parameter |

See [Authentication](authentication.md) for the full key exchange sequence.

### The `fw_data` constant {#fw-data}

A 16-byte constant embedded in `libnbcrypto.so` plays a role in Gen2 (Encryption2) protocol:

```
fw_data = 97 CF B8 02 84 41 43 DE 56 00 2B 3B 34 78 0A 5D
```

When the app calls `crypto_setKey(btName, null)` during PRE_COMM, the native library substitutes `fw_data` as key2 for **non-SN mode ECB input** (the static keystream block). For Gen3 devices, key2 remains null (16 zero bytes). This means Gen2 and Gen3 produce different ciphertext even for the same plaintext in non-SN mode.

`fw_data` is also used as the initial key2 for the PRE_COMM handshake phase on Gen2 devices. The NbCrypto context is initialized with `ecb_input = fw_data` (Gen2) or `ecb_input = zeros` (Gen3).

!!! info "Why document this constant?"
    `fw_data` is not a secret key — it is a fixed protocol parameter shared identically across all devices and app versions. It is not derived from any per-device or per-user secret. Without it, independent implementations cannot complete the Gen2 handshake, making it essential for interoperability (EU Directive 2009/24/EC, Article 6). It does not, on its own, grant access to any vehicle — per-device authentication still requires a key exchange and physical button press.

```python
import hashlib

def derive_key(key1: bytes, key2: bytes | None) -> bytes:
    """Derive AES-128 key from key pair."""
    k1 = (key1 + b"\x00" * 16)[:16]
    k2 = (key2 + b"\x00" * 16)[:16] if key2 else b"\x00" * 16
    return hashlib.sha1(k1 + k2).digest()[:16]
```

---

## Nonce construction

The 13-byte nonce is built from the packet counter and the authentication parameter (derived from the device serial number):

```
nonce[13] = counter_BE[4] ‖ auth[0:8] ‖ 0x00
```

Where:

- `counter_BE[4]` — 4-byte big-endian representation of the packet counter
- `auth[0:8]` — first 8 bytes of the 16-byte auth parameter
- `0x00` — constant padding byte

```python
import struct

def build_nonce(counter: int, auth: bytes) -> bytes:
    return struct.pack(">I", counter) + auth[:8] + b"\x00"
```

---

## Block formats

Two block formats are used, derived from the 13-byte nonce:

### CTR block (A_i)

Used for keystream generation:

```
A_i[16] = [0x01] ‖ nonce[13] ‖ [0x00, i]
```

Where `i` is the block index: `0` for encrypting the tag, `1+` for encrypting data.

### MAC block (B_0)

Used as the initial value for CBC-MAC:

```
B_0[16] = [0x59] ‖ nonce[13] ‖ [0x00, payload_len]
```

Where `payload_len` is the number of bytes after the 3-byte header.

---

## SN-mode encryption (counter > 0) {#sn-mode}

This is the primary mode used after authentication completes.

### Algorithm

```
encrypt(ctx, plaintext) → ciphertext:

    1. aes_key = SHA-1(key1 ‖ key2)[0:16]

    2. Copy header (NOT encrypted):
       ciphertext[0:3] = plaintext[0:3]     // 0x5A, 0xA5, LEN

    3. counter = ++ctx.counter

    4. nonce = build_nonce(counter, ctx.auth)

    5. Compute CBC-MAC tag over plaintext:
       raw_tag = cbc_mac(aes_key, plaintext, nonce)

    6. CTR-encrypt payload (plaintext[3:]):
       for each 16-byte block i (i = 1, 2, ...):
           A_i = [0x01 ‖ nonce ‖ 0x00 ‖ i]
           keystream = AES_ECB(aes_key, A_i)
           ciphertext_block = plaintext_block XOR keystream

    7. Encrypt tag with A_0 keystream:
       A_0 = [0x01 ‖ nonce ‖ 0x00 ‖ 0x00]
       enc_tag = raw_tag[0:4] XOR AES_ECB(aes_key, A_0)[0:4]

    8. Append tail:
       ciphertext += enc_tag[4]               // 4-byte encrypted MAC
       ciphertext += counter_BE[2]            // 2-byte counter (big-endian)

    Return: ciphertext (plaintext_len + 6 bytes)
```

### CBC-MAC computation

```
cbc_mac(aes_key, plaintext, nonce) → tag[4]:

    1. B_0 = [0x59 ‖ nonce ‖ 0x00 ‖ payload_len]
       X = AES_ECB(aes_key, B_0)

    2. Associated data (3-byte header, zero-padded to 16):
       aad = plaintext[0:3] ‖ zeros[13]
       X = AES_ECB(aes_key, X XOR aad)

    3. For each 16-byte block of plaintext[3:]:
       block = payload_chunk (zero-padded to 16 if last block)
       X = AES_ECB(aes_key, X XOR block)

    4. tag = X[0:4]
```

---

## Non-SN-mode encryption (counter == 0) {#non-sn-mode}

A simpler fallback mode used before authentication or with legacy devices.

```
encrypt(ctx, plaintext) → ciphertext:

    1. aes_key = SHA-1(key1 ‖ key2)[0:16]

    2. Copy header verbatim:
       ciphertext[0:3] = plaintext[0:3]

    3. checksum = (~sum(plaintext[3:])) & 0xFFFF

    4. Generate static keystream:
       keystream = AES_ECB(aes_key, zeros[16])

    5. XOR each 16-byte block with the SAME keystream:
       for each block:
           ciphertext_block = plaintext_block XOR keystream

    6. Append tail:
       ciphertext += [0x00, 0x00, checksum_lo, checksum_hi, 0x00, 0x00]
```

!!! note "Weak encryption in non-SN mode"
    Non-SN mode uses the same keystream for every block (static ECB). This means identical plaintext blocks produce identical ciphertext blocks. SN mode should always be used for production communication.

---

## Decryption

Decryption is the inverse of encryption:

```
decrypt(ctx, ciphertext) → (plaintext, return_code):

    1. aes_key = SHA-1(key1 ‖ key2)[0:16]

    2. Copy header verbatim:
       plaintext[0:3] = ciphertext[0:3]

    3. Read tail (last 6 bytes):
       counter = ciphertext[-2:] as big-endian uint16
       mac = ciphertext[-6:-2]                               // 4 bytes

    4. If SN mode (counter > 0):
       a. Replay check: if counter <= ctx.last_counter → return error -3
       b. nonce = build_nonce(counter, ctx.auth)
       c. CTR-decrypt payload blocks (same XOR as encrypt)
       d. Decrypt received tag with A_0 keystream
       e. Recompute CBC-MAC and compare → if mismatch return error -2
       f. Update ctx.last_counter = counter

    5. If non-SN mode (counter == 0):
       a. Decrypt with static keystream
       b. Verify checksum

    Return: 0 (success), -2 (MAC mismatch), -3 (replay)
```

### Error codes

| Code | Constant | Meaning |
|------|----------|---------|
| 0 | `NB_ENCRYPT_SUCCESS` | Success |
| -1 | `NB_ENCRYPT_FAILED` | General failure |
| -2 | `NB_ENCRYPT_FAILED_AUTH` | MAC verification failed |
| -3 | `NB_ENCRYPT_FAILED_ONCE_SN` | Counter replay detected |

---

## Implementation notes

1. **Counter must strictly increase** — The device maintains a last-seen counter and rejects any packet with `counter <= last_counter`.

2. **Counter wraps at 16 bits** — The on-wire counter is 2 bytes (0–65535). The internal counter may be larger, but only the lower 16 bits are transmitted.

3. **Tag IS encrypted** — The 4-byte MAC tag is XOR'd with the A_0 keystream before transmission. It is not sent in plaintext.

4. **Software AES** — The native library uses a pure software AES implementation (standard S-box), not hardware acceleration.

5. **SHA-1 for key derivation** — SHA-1 is used for key derivation (via mbed TLS). While SHA-1 has known weaknesses for collision resistance, it remains adequate for key derivation purposes.

---

## Python reference implementation

```python
from Crypto.Cipher import AES
import hashlib, struct

def aes_ecb_one(key: bytes, block: bytes) -> bytes:
    """Single-block AES-128-ECB encrypt."""
    return AES.new(key, AES.MODE_ECB).encrypt(block)

def derive_key(key1: bytes, key2: bytes | None) -> bytes:
    k1 = (key1 + b"\x00" * 16)[:16]
    k2 = (key2 + b"\x00" * 16)[:16] if key2 else b"\x00" * 16
    return hashlib.sha1(k1 + k2).digest()[:16]

def build_nonce(counter: int, auth: bytes) -> bytes:
    return struct.pack(">I", counter) + auth[:8] + b"\x00"

def encrypt_sn(aes_key, plaintext, counter, auth):
    nonce = build_nonce(counter, auth)
    header = plaintext[:3]

    # CBC-MAC
    payload_len = len(plaintext) - 3
    b0 = b"\x59" + nonce + bytes([0x00, payload_len & 0xFF])
    x = aes_ecb_one(aes_key, b0)
    aad = plaintext[:3] + b"\x00" * 13
    x = aes_ecb_one(aes_key, bytes(a ^ b for a, b in zip(x, aad)))
    payload = plaintext[3:]
    for off in range(0, len(payload), 16):
        chunk = payload[off:off+16].ljust(16, b"\x00")
        x = aes_ecb_one(aes_key, bytes(a ^ b for a, b in zip(x, chunk)))
    raw_tag = x[:4]

    # CTR encrypt
    ct = bytearray()
    for i in range(1, (len(payload) + 15) // 16 + 1):
        a_i = b"\x01" + nonce + bytes([0x00, i & 0xFF])
        ks = aes_ecb_one(aes_key, a_i)
        for j in range(min(16, len(payload) - (i-1)*16)):
            ct.append(payload[(i-1)*16 + j] ^ ks[j])

    # Encrypt tag
    a0 = b"\x01" + nonce + b"\x00\x00"
    a0_ks = aes_ecb_one(aes_key, a0)
    enc_tag = bytes(a ^ b for a, b in zip(raw_tag, a0_ks[:4]))

    return header + bytes(ct) + enc_tag + struct.pack(">H", counter & 0xFFFF)
```

The complete implementation is available in the [Python BLE Client](client.md).


---

<!-- page: authentication -->

# Authentication Handshake

The Encryption2 protocol uses a **3-phase handshake** to establish an encrypted session between the app and the vehicle. This page documents the complete authentication flow.

---

## State machine

```mermaid
stateDiagram-v2
    [*] --> INITIAL
    INITIAL --> PRE_COMM: Start connection
    PRE_COMM --> SET_PWD: Got auth + SN
    PRE_COMM --> AUTH: Has stored password
    SET_PWD --> AUTH: Password accepted
    SET_PWD --> SET_PWD: Waiting for button
    AUTH --> COMM: Authenticated
    AUTH --> SET_PWD: Auth failed (retry)
    COMM --> [*]
```

```
INITIAL ──► PRE_COMM ──► SET_PWD ──► AUTH ──► COMM
  │            │            │          │        │
  │            │            │          │        └── Normal operation (encrypted)
  │            │            │          └── Verify password + SN
  │            │            └── Exchange session password
  │            └── Get auth params + serial number
  └── Not started
```

---

## Key evolution

The encryption keys change at each phase of the handshake:

| Phase | key1 | key2 | Counter mode |
|-------|------|------|-------------|
| PRE_COMM | BLE device name | `null` (zeros) | Non-SN (counter = 0) |
| SET_PWD | BLE device name | auth parameter | SN (counter > 0) |
| AUTH | session password | auth parameter | SN (counter > 0) |
| COMM | session password | auth parameter | SN (counter > 0) |

At each phase, the AES key is derived as `SHA-1(key1_pad16 ‖ key2_pad16)[0:16]`.

---

## Phase 1: PRE_COMM (cmd = 0x5B / 91) {#pre-comm}

**Purpose**: Retrieve authentication parameters and device serial number.

### Setup

```python
crypto.reset_sn()                                   # counter = 0 (non-SN mode)
crypto.set_key(bt_name.encode(), None)               # key1 = device name, key2 = null
```

### Request

```
CMD = 0x5B, INDEX = 0x00, DATA = [] (empty)
Target: BLE board (0x04)
```

Frame: `[5A A5 00 3E 04 5B 00]` (before encryption)

### Response

The device responds with 30+ bytes of payload:

```
Offset  Size  Field
  0      16   auth_param     Authentication challenge (random)
 16      14   serial_number  Device serial number (ASCII)
```

The `INDEX` byte in the response indicates whether the device has a stored password:

- `INDEX = 0` — No stored password, must do SET_PWD
- `INDEX != 0` — Has stored password, can skip to AUTH

### Processing

```python
auth_param = response.data[0:16]     # 16-byte random challenge
serial_number = response.data[16:30]  # 14-byte ASCII serial number

crypto.set_auth_param(auth_param)     # Store for nonce construction
crypto.start_sn()                     # Enable SN mode (counter = 1)
```

---

## Phase 2: SET_PWD (cmd = 0x5C / 92) {#set-pwd}

**Purpose**: Set a session password on the device.

### Setup

```python
crypto.set_key(bt_name.encode(), auth_param)  # key1 = device name, key2 = auth
```

### Password generation

The session password is generated from the auth parameter and current time:

```python
import hashlib, time

def generate_password(auth_param: bytes, time_ms: int = None) -> bytes:
    if time_ms is None:
        time_ms = int(time.time() * 1000)

    # Derive seed from auth_param
    seed_value = 0
    for i, b in enumerate(auth_param):
        signed_byte = b if b < 128 else b - 256
        shift = (i % 8) * 8
        val = signed_byte << (shift & 31)  # Java int shift wraps at 32
        seed_value += val

    seed = time_ms + seed_value

    # Java LCG PRNG
    rng = JavaRandom(seed)
    random_bytes = rng.next_bytes(16)

    # SHA-256 hash, take first 16 bytes
    return hashlib.sha256(random_bytes).digest()[:16]
```

!!! note "Java LCG"
    The PRNG is `java.util.Random`, a 48-bit Linear Congruential Generator. The seed combines `currentTimeMillis()` with a function of the auth parameter. Java uses 32-bit int semantics for shift operations (shift amount masked with `& 31`).

### Request

```
CMD = 0x5C, INDEX = 0x00, LENGTH = 16, DATA = password[16]
Target: BLE board (0x04)
```

### Response

- `INDEX = 1` — Password accepted, proceed to Phase 3
- `INDEX = 0` — Password pending, device may require user interaction (e.g., pressing a button on the vehicle)

### Waiting for user interaction

Some devices require the user to press a physical button to confirm pairing. The app retries every 2 seconds until the device accepts or timeout is reached.

**Default timeout**: 60 seconds (`COMM_WAIT_USER_TIMEOUT`)

---

## Phase 3: AUTH (cmd = 0x5D / 93) {#auth}

**Purpose**: Authenticate using the password and serial number.

### Setup

```python
crypto.set_key(password, auth_param)  # key1 = password, key2 = auth
```

### Request

```
CMD = 0x5D, INDEX = 0x00, LENGTH = 14, DATA = serial_number[14]
Target: BLE board (0x04)
```

### Response

- `INDEX = 1` — **Authentication successful**. State transitions to COMM.
- `INDEX = 0` — Authentication failed.

### On success

The password is stored for future reconnection. On the next connection, if the PRE_COMM response indicates a stored password (`INDEX != 0`), the app can skip SET_PWD and go directly to AUTH with the saved password.

### On failure

The app retries from SET_PWD (up to 5 times with a new password each attempt).

---

## Retry logic

| Phase | Max retries | Timeout per attempt |
|-------|-------------|-------------------|
| PRE_COMM | 10 | 2,000 ms |
| SET_PWD | timeout / 2000 | 2,000 ms |
| AUTH | 3 per attempt, 5 total restarts from SET_PWD | 2,000 ms |

---

## Password persistence

After a successful AUTH, the password is persisted (typically in app local storage, keyed by device MAC address). On subsequent connections:

1. PRE_COMM is sent as normal (non-SN mode, counter = 0)
2. If `INDEX != 0` in the response, the app checks for a stored password
3. If found, SET_PWD is skipped entirely — no re-keying to `SHA-1(bt_name, auth)` occurs
4. AUTH key is set directly: `SHA-1(stored_password, auth_param)`
5. AUTH frame is sent with **counter = 2** (start_sn sets counter to 1, first encrypt increments to 2 — same as the normal flow where SET_PWD would have used counter 2)
6. If AUTH fails, the stored password is cleared and SET_PWD is retried

!!! note "Counter value on reconnect"
    The first SN-mode frame always uses counter = 2, regardless of whether SET_PWD was performed. In the normal flow, SET_PWD uses counter 2 and AUTH uses counter 3. In the reconnect flow, AUTH uses counter 2. The device expects this — it tracks whether SET_PWD was skipped based on the stored password flag.

### Recovering a stored password {#stored-password-recovery}

If the official app has already paired with the device, a stored password exists and can be recovered from app data. This avoids needing to re-pair (which requires physical button press on the vehicle).

!!! warning "Own devices only"
    This section is intended for recovering access to **your own vehicle** using **your own device backup**. The stored password is specific to a device you have previously paired with through the official app.

**iOS** (from an unencrypted iTunes/Finder backup):

The password is stored in the app's UserDefaults plist:

```
File: Library/Preferences/com.ninebot.segway.plist
Key:  {SerialNumber}_decrypt
Value: Base64-encoded 16 bytes
```

For example, for a device with serial `S1DXXXXXXXXX01`:

```
Key:   S1DXXXXXXXXX01_decrypt
Value: dGhpcyBpcyBhIGRlbW8hIQ==    (base64)
       → 74 68 69 73 20 69 73 20 61 20 64 65 6d 6f 21 21  (16 bytes)
```

To extract from a backup:

```bash
# Find the plist in the backup's Manifest.db
sqlite3 Manifest.db "SELECT fileID, relativePath FROM Files
    WHERE domain = 'AppDomain-com.ninebot.segway'
    AND relativePath LIKE '%Preferences%plist'"

# Read the plist (copy fileID-named file, rename to .plist)
plutil -p com.ninebot.segway.plist | grep _decrypt
```

**Android**: The password is stored in the app's SharedPreferences or local database. Root access or an ADB backup is required to extract it.

Once recovered, the CLI reads it from its session file on subsequent runs. See the [Python BLE Client](client.md) page for the session-file schema and how to inject credentials for an already-paired device. The Flutter reference app uses the same values, delivered via a setup QR (see [Credential QR Setup](credentials-qr.md)).

---

## Complete handshake example

```mermaid
sequenceDiagram
    participant App
    participant Vehicle

    Note over App: key = SHA-1(bt_name ‖ zeros)
    Note over App: counter = 0 (non-SN)

    App->>Vehicle: PRE_COMM [5A A5 00 enc(3E 04 5B 00)]
    Vehicle->>App: [5A A5 1E enc(board 3E 5B idx auth[16] sn[14])]

    Note over App: Extract auth_param, serial_number
    Note over App: key = SHA-1(bt_name ‖ auth_param)
    Note over App: counter = 1 (SN mode)
    Note over App: Generate password

    App->>Vehicle: SET_PWD [5A A5 10 enc(3E 04 5C 00 pwd[16])]
    Vehicle->>App: [5A A5 00 enc(board 3E 5C 01)] (accepted)

    Note over App: key = SHA-1(password ‖ auth_param)

    App->>Vehicle: AUTH [5A A5 0E enc(3E 04 5D 00 sn[14])]
    Vehicle->>App: [5A A5 00 enc(board 3E 5D 01)] (authenticated)

    Note over App,Vehicle: Session established — all further communication uses password-derived key
```

---

## Security notes

- The BLE device name is used as key material in the first two handshake phases. An attacker who knows the device name (visible during BLE scanning) and can observe the PRE_COMM exchange has partial key material for Phase 1.

- The session password's PRNG seed includes `currentTimeMillis()`, which has millisecond resolution. Combined with the known auth parameter, the password space is approximately 2^13 per second of time uncertainty. However, the password is transmitted encrypted, so an attacker would need to break the Phase 2 encryption first.

- Replay protection via the monotonically increasing counter prevents replay of captured packets within a session.

---

## Authorization beyond the handshake

Completing all three phases only gives you an encrypted channel — it does **not** grant permission to actuate the vehicle. Commands that turn on the motor or open the seat compartment carry a separate, per-device authorization secret in their payload (the `$ident` token). See [Vehicle actions (cmd 0x64)](commands.md#vehicle-actions) for the wire format, and [Credential QR setup](credentials-qr.md) for how the open-source Flutter client transfers that secret from an iOS backup.


---

<!-- page: commands -->

# Command Reference

Commands are sent as register read/write operations within encrypted frames. Each command targets a specific **board** (module) and **register address**.

---

## Command types

| Value | Constant | Direction | Response? |
|-------|----------|-----------|-----------|
| `0x01` | `CMD_READ` | App → Device | Yes — read request |
| `0x02` | `CMD_WRITE` | App → Device | Yes — write with ACK |
| `0x03` | `CMD_WRITE_NR` | App → Device | No — write, no response |
| `0x04` | `CMD_READ_RESP` | Device → App | Read response |
| `0x05` | `CMD_WRITE_RESP` | Device → App | Write acknowledgment |
| `0x06` | `CMD_WR_BIT` | App → Device | Bitfield write |

### Read operation

**Request** (cmd = `0x01`):
```
INDEX = register_address
LENGTH = bytes_to_read
DATA = [LENGTH]              (length byte in data field)
```

**Response** (cmd = `0x04`):
```
INDEX = register_address
DATA = [requested_bytes...]
```

### Write operation

**Request** (cmd = `0x02` or `0x03`):
```
INDEX = register_address
DATA = [bytes_to_write...]
```

**Write ACK** (cmd = `0x05`):
```
INDEX = register_address
DATA[0] = echoed index      (for verification)
```

`CMD_WRITE_NR` (`0x03`) does not expect a response.

---

## Special command IDs

These commands use a dedicated command byte instead of the standard read/write types:

| Cmd | Hex | Purpose |
|-----|-----|---------|
| 87 | `0x57` | Vehicle activation |
| 91 | `0x5B` | PRE_COMM (handshake phase 1) |
| 92 | `0x5C` | SET_PWD (handshake phase 2) |
| 93 | `0x5D` | AUTH (handshake phase 3) |
| 99 | `0x63` | Vehicle unlock |
| 100 | `0x64` | Trunk/ACC open (requires auth) |
| 102 | `0x66` | Set password |
| 104 | `0x68` | NFC operations |
| 110 | `0x6E` | HID bond management |
| 111 | `0x6F` | BLE config (connect mode, RSSI) |
| 113 | `0x71` | Navigation data (to TFT) |
| 118-120 | `0x76-78` | File transfer (info/write/CRC) |
| 129 | `0x81` | TFT theme/gear name |
| 171 | `0xAB` | Handlebar calibration |
| 175 | `0xAF` | Set password (newer) |

Complete `s_cmd` → command mapping, generated from the config package:

<!-- GENERATED by generate_reference.py from device_configs (ground truth). Do not edit by hand — edit the config or the generator. -->
Commands whose wire cmd byte is overridden by `s_cmd` (everything else uses the `ops` default: read=1, write=2, writeNR=3).

| s_cmd | hex | commands |
|---|---|---|
| 1 | `0x01` | `rHtgAllSetInfo`, `rHtgBindState`, `rHtgErrorInfo`, `rHtgPN`, `rHtgStartAndTempMode`, `rHtgTempMode` … |
| 2 | `0x02` | `wHtgAppt1`, `wHtgAppt2` |
| 6 | `0x06` | `setBatteryHeat`, `setDVRFBool3Bit`, `setDVRFBoolBit`, `setDashNaviTheme`, `setFL-APLColorEnable1Bit`, `setFL-APLColorEnable2Bit` … |
| 7 | `0x07` | `iapBegin` |
| 8 | `0x08` | `iapWrite` |
| 9 | `0x09` | `iapCRC` |
| 10 | `0x0A` | `firmwareReset` |
| 13 | `0x0D` | `rPowerData` |
| 17 | `0x11` | `playLight`, `playLight2`, `playSound` |
| 40 | `0x28` | `thirdPartsBind`, `thirdPartsPair`, `thirdPartsUnbind` |
| 87 | `0x57` | `active` |
| 99 | `0x63` | `unlock` |
| 100 | `0x64` | `closeAcc`, `closeAcc_os`, `openAcc`, `openAcc_os`, `openTrunk`, `openTrunk_os` |
| 102 | `0x66` | `setPwd` |
| 104 | `0x68` | `writeNfcDelete`, `writeNfcEnter`, `writeNfcExit` |
| 110 | `0x6E` | `clearAllHIDBond`, `clearHIDBond`, `getHIDRSSI`, `resetHID`, `setHIDRSSI`, `triggerHidBond` … |
| 111 | `0x6F` | `getConnectMode`, `getInfo`, `mediaEnable`, `rssiCali`, `rssiGet`, `rssiSet` … |
| 113 | `0x71` | `rAppNaviState`, `setNaviDistance`, `setNaviDriveInfo`, `setNaviExit`, `setNaviInfo`, `setNaviRoad` … |
| 114 | `0x72` | `writeLongString` |
| 118 | `0x76` | `fileInfo` |
| 119 | `0x77` | `fileWrite` |
| 120 | `0x78` | `fileCRC` |
| 129 | `0x81` | `rGearNameM1`, `rGearNameM2`, `rTftTheme1`, `rTftTheme2`, `setGearNameM1`, `setGearNameM2` … |
| 130 | `0x82` | `file_read_begin` |
| 131 | `0x83` | `file_read_data` |
| 132 | `0x84` | `file_read_verify` |
| 137 | `0x89` | `fileDelete` |
| 138 | `0x8A` | `fileRetrieve` |
| 139 | `0x8B` | `fileSet` |
| 144 | `0x90` | `wMediaControlAck`, `wMediaInfo`, `wMediaState` |
| 146 | `0x92` | `rNtfStatus`, `readNtfSwitch`, `sNtfMsg`, `setNtfStatus`, `setNtfSwitch` |
| 147 | `0x93` | `rOPPOFind`, `sOPPOFind` |
| 171 | `0xAB` | `handleCalibrateCheck`, `handleCalibrateEnd`, `handleCalibrateStart` |
| 175 | `0xAF` | `setPassWord` |
| 177 | `0xB1` | `setWhiteList` |

---

## Speed & drive

### Speed limit

<!-- GENERATED by generate_reference.py from device_configs (ground truth). Do not edit by hand — edit the config or the generator. -->
**Speed safety lock** — `setLimitSpeed` / `rLimitSpeed`, DIS register `0x93`. Values are **whole km/h** (the config writes the km/h value directly — *not* 0.1 km/h units).

| Setting | Value written | On-wire payload (u16 LE) |
|---|---|---|
| off / no limit | 0 | `00 00` |
| 25 km/h | 25 | `19 00` |
| 35 km/h | 35 | `23 00` |
| 45 km/h | 45 | `2D 00` |
| 60 km/h | 60 | `3C 00` |

Read back with `rLimitSpeed` (DIS `0x93`, 2 bytes). The rated/factory cap is a *separate*, read-only register `rRatedSpeed`/`rMaxSpeed` (DIS `0x48`, stored ×10 — e.g. `450` = 45.0 km/h). Effective top speed = min(rated, lock).

### Speed readings

| Command | Board | Index | Size | Description |
|---------|-------|-------|------|-------------|
| Current speed | DIS (0x01) | 38 (0x26) | 2B | Speed in 0.1 km/h units |
| Rated max speed | DIS (0x01) | 72 (0x48) | 2B | Factory max speed (0.1 km/h units) |
| Trip max speed | DIS (0x01) | 36 (0x24) | 2B | Trip maximum (x0.1 km/h) |
| Average speed | DIS (0x01) | 39 (0x27) | 2B | Trip average (x0.1 km/h) |

### Riding mode

| Command | Board | Index | Data | Purpose |
|---------|-------|-------|------|---------|
| Read mode | DIS (0x01) | 116 (0x74) | 2B read | Current riding mode |
| Set mode | DIS (0x01) | 116 (0x74) | write | Set riding mode |

### Gear profiles (MCU board)

| Command | Board | Index | Data | Purpose |
|---------|-------|-------|------|---------|
| Read gear 1 | MCU (0x02) | 34 | 32B | Gear profile 1 |
| Write gear 1 | MCU (0x02) | 34 | write | Write gear profile 1 |
| Gear top speed | MCU (0x02) | 49 | write | Set gear top speed |
| Gear acceleration | MCU (0x02) | 45 | write | Set acceleration rate |
| Gear TCS | MCU (0x02) | 47 | write | Set traction control |
| Gear nitro | MCU (0x02) | 48 | write | Set nitro speed |
| Read gear 2 | MCU (0x02) | 58 | 32B | Gear profile 2 |
| Gear 2 top speed | MCU (0x02) | 73 | write | Set gear 2 top speed |
| MCU max speed | MCU (0x02) | 9 | 2B read | MCU max speed |
| Speed safe lock | MCU (0x02) | 83 | 2B | Speed safety lock |

---

## Battery & power

### Battery status

| Command | Board | Index | Size | Description |
|---------|-------|-------|------|-------------|
| Battery % | DIS (0x01) | 181 (0xB5) | 2B | Battery percentage |
| Main power | ECU (0x09) | 3 | 2B | Power status (mask 4 = battery online) |
| Current power | DIS (0x01) | 189 | 2B | Current power draw |
| Max power | DIS (0x01) | 73 | 2B | Maximum power |
| Charge power | DIS (0x01) | 145 | 2B | Charge power setting (read/write) |
| Battery type | DIS (0x01) | 146 | 2B | Battery type identifier |
| VRLA voltage | DIS (0x01) | 177 | 2B | 12V lead-acid voltage |

### Mileage

| Command | Board | Index | Size | Description |
|---------|-------|-------|------|-------------|
| Total mileage | DIS (0x01) | 183 (0xB7) | 4B | Odometer (0.001 km units, i.e. 1 metre precision) |
| Trip mileage | DIS (0x01) | 185 (0xB9) | 4B | Trip distance (0.001 km units) |
| Remaining range | DIS (0x01) | 37 (0x25) | 2B | Estimated range (0.1 km units) |
| Precise range | DIS (0x01) | 175 (0xAF) | 2B | Precise range (0.1 km units) |
| Trip time | DIS (0x01) | 186 | 2B | Current trip duration |

### Per-battery detail

Each battery module has its own board ID. For E-series mopeds: BMS1 = 0x07, BMS2 = 0x06, BMS3 = 0x05.

| Register | Index | Size | Description |
|----------|-------|------|-------------|
| Voltage | 26 | 2B | Battery voltage |
| Status flags | 2 | 4B | Detailed status |
| Remaining capacity | 38 | 2B | Capacity remaining |
| Manufacture date | 32 | 2B | Production date |
| Energy throughput | 39 | 4B | Total energy (Wh) |
| Capacity throughput | 42 | 4B | Total capacity (Ah) |
| Cycle count | 27 | 2B | Charge cycles |
| Deep discharge count | 122 | 2B | Deep discharges |
| State of charge | 50 | 2B | SoC percentage |

---

## Security & auth

### Vehicle actions (cmd 0x64 / 100) {#vehicle-actions}

Vehicle control commands (power on/off, open seat/trunk) use a special command byte and require an **`$ident` authentication token** as the payload. The target board differs by device generation:

| Generation | Target board | Cmd byte | Notes |
|------------|-------------|----------|-------|
| Gen2 (E-series mopeds) | **VCU** (0x09) | 0x64 (100) | E125S, E150S, E250S, E300SE |
| Gen3 (kick scooters) | **BLE** (0x04) | 0x03 (WRITE_NR) | Max G2, GT-series, P-series |

!!! warning "Target board matters"
    Sending vehicle actions to the wrong board (e.g., BLE 0x04 on an E-series moped) silently fails — the device does not respond or act. The E-series requires target **VCU (0x09)**.

#### Action registers

| Action | Index | Hex | Description |
|--------|-------|-----|-------------|
| Open ACC | 78 | 0x4E | Power on the vehicle (turn on ignition) |
| Close ACC | 70 | 0x46 | Power off the vehicle |
| Open trunk | 115 | 0x73 | Open seat/trunk compartment |

#### `$ident` payload

The `$ident` token is a **16-byte authorization secret** issued by the Segway cloud during first-time device pairing. It is sent as the data payload of the command frame. The device verifies this token before executing the action.

```
Frame (Gen2, open ACC):
  Target: VCU (0x09)
  Cmd: 0x64
  Index: 0x4E
  Data: 16 bytes of hex-decoded ident
```

!!! warning "Silent failure on wrong ident"
    Frames with a mismatched ident still decrypt cleanly and pass MAC verification — the device just ignores them. There is no error response. This is the failure mode for an app that has the correct handshake password but the wrong (or missing) ident: handshake succeeds, reads work, but no vehicle action ever fires.

**Wire format.** The value is stored on-device as a 32-character lowercase hex string and decoded to 16 binary bytes before being placed on the wire:

```
Stored (UserDefaults):  "00112233445566778899aabbccddeeff"   (example)
On-wire payload:        00 11 22 33 44 55 66 77 88 99 AA BB CC DD EE FF
```

**Provenance.** In the official Segway/Ninebot app (`cn.ninebot.device.motor.MotorDevice`), the value arrives once via an authenticated cloud API response, is cached in `HttpCacheClient` under the key `"ident"`, and is written to persistent storage so the app continues to work offline:

| Platform | Storage |
|----------|---------|
| iOS | `Library/Preferences/com.ninebot.segway.plist` → UserDefaults key `{serialNumber}_ident` |
| Android | SharedPreferences (analogous) |

**Not to be confused with** the "airlock" proximity-unlock feature (iBeacon → auto-unlock while holding the start button near the scooter). The backup keys `nb_airlock_ident_{sn}` and `nb_airlock_beacon_{sn}` belong to *that* feature; they incidentally hold the same 16-byte value in the reference app, but the code paths are independent.

**Third-party apps** that cannot talk to the Segway cloud must obtain the ident out-of-band — the typical path is to extract it from an iOS backup the user already has. See [Credential QR setup](credentials-qr.md) for the QR/paste flow used by the open-source Flutter client in this repository.

### Other security commands

| Command | Board | Index | Cmd | Purpose |
|---------|-------|-------|-----|---------|
| Unlock | ECU (0x09) | 1 | 99 (0x63) | Unlock vehicle |
| Activate | DIS (0x01) | 0 | 87 (0x57) | Activate vehicle |
| Set NFC pwd | DIS (0x01) | 0 | 102 (0x66) | Set NFC password |

### NFC operations (DIS board, cmd 104)

| Command | Index | Timeout | Purpose |
|---------|-------|---------|---------|
| Enter write mode | 5 | 60s | Enable NFC card writing |
| Delete card | 6 | 10s | Remove NFC card |
| Exit NFC mode | 10 | default | Exit NFC operation mode |

---

## Feature flags

Boolean registers control vehicle features. Each register is a bitmask where individual bits enable/disable features.

### Toggle bits (rFunBool / rCTLBool2 / rWarn / rBool)

Bit → meaning, derived from the app's own UI configs (label = the app's string for that toggle), so it can't drift from the shipped app:

<!-- GENERATED by generate_reference.py from device_configs (ground truth). Do not edit by hand — edit the config or the generator. -->
Feature-flag bits and their meanings, derived from the app's UI configs (the label is the app's own string reference for that toggle).

| Register | Mask | UI label |
|---|---|---|
| `rBool` | `0x0040` | Unlocking Passcode |
| `rCTLBool2` | `0x0002` |  |
| `rCTLBool2` | `0x0008` | Direction indicator sound |
| `rCTLBool2` | `0x0080` | Auto-Park |
| `rCTLBool2` | `0x0400` | Electronic Brake |
| `rCTLBool2` | `0x2000` | Traction Control System (TCS) |
| `rFunBool` | `0x0002` | Always-on; Assist Mode; Enable with Switch |
| `rFunBool` | `0x0004` | Auto Key lock; Walk-away Auto-Lock |
| `rFunBool` | `0x0080` | Extended range with low battery |
| `rFunBool` | `0x0100` | Parking Detection |
| `rFunBool` | `0x0200` | Seat detection |
| `rFunBool` | `0x0400` | Streamline taillight |
| `rFunBool` | `0x0800` | Direction Indicator Auto-Off |
| `rFunBool` | `0x2000` | Reverse |
| `rFunBool` | `0x4000` | Show remaining range |
| `rWarn` | `0x00FF` | Prompt volume |
| `rWarn` | `0xFF00` | Prompt sound effects; Sound 1; Sound 2; Sound 3 |

!!! note "Inverted-logic bits"
    Some bits are stored inverted (e.g. `rCTLBool2 0x0008` direction-indicator sound, `0x0400` electronic brake): a set bit means the feature is *off*. The app's toggle handler negates these.

### rFunAppBool (DIS, index 138 / 0x8A)

This register gates UI feature visibility in the app:

| Bit | Mask | Features gated |
|-----|------|----------------|
| 4 | 0x0010 | Speed safety lock, electric brake, auto park, handlebar calibrate |
| 10 | 0x0400 | Precise mileage support |

### rFunAppBool2 (DIS, index 140 / 0x8C)

| Bit | Mask | Feature |
|-----|------|---------|
| 1 | 0x0002 | TCS support |
| 2 | 0x0004 | Sitting detection (alternate) |

### Other boolean registers

| Register | Index | Purpose |
|----------|-------|---------|
| rCTLBool | 132 (0x84) | Control flags group 2 |
| rFunAppBool3 | 169 (0xA9) | App feature flags 3 |
| rFunAppBool4 | 156 (0x9C) | App feature flags 4 |
| rBool | 178 (0xB2) | General boolean register |
| rBool2 | 170 (0xAA) | Boolean register 2 |
| rInfoBool2 | 55 (0x37) | Info boolean register |

---

## Lights & sound

### Sound (DIS board)

| Command | Index | Description |
|---------|-------|-------------|
| Volume | 117 (0x75) | Mask 0x00FF: volume 0-100% |
| Sound effect | 117 (0x75) | Mask 0xFF00: 0=E1, 256=E2, 512=E3 |
| Alarm volume | 118 | Alarm volume level |
| Alarm sensitivity | 119 | Sensitivity 1-4 (4 = highest) |
| Play sound | — | cmd 17: trigger sound effect |

### Headlights (DIS board)

| Command | Index | Description |
|---------|-------|-------------|
| Brightness | 123 | Headlight brightness level |
| Delay off | 129 | Delay before lights turn off |
| Handle light mode | 141 | Handlebar light mode |
| Handle RGB 1 | 142 | 4-byte RGB color 1 |
| Handle RGB 2 | 157 | 4-byte RGB color 2 |

### HEP lights (HEP board, 0x11)

| Command | Index | Size | Purpose |
|---------|-------|------|---------|
| Mode (power on) | 0 | 8B | Light mode when powered on |
| Mode (power off) | 4 | 8B | Light mode when powered off |
| Current mode | 8 | 8B | Active light mode |
| Park mode | 12 | 8B | Parking light mode |
| Play animation | 1 | cmd 17 | Trigger light animation |

---

## Vehicle information

| Command | Board | Index | Size | Description |
|---------|-------|-------|------|-------------|
| Serial number | DIS (0x01) | 16 | 14B | ASCII serial number |
| CPU ID | DIS (0x01) | 218 | 12B | CPU identifier |
| Dashboard FW | DIS (0x01) | 26 | 2B | Dashboard firmware version |
| MCU FW | DIS (0x01) | 40 | 2B | MCU firmware version |
| BMS1 FW | DIS (0x01) | 48 | 2B | Battery 1 firmware |
| BMS2 FW | DIS (0x01) | 49 | 2B | Battery 2 firmware |
| BMS3 FW | DIS (0x01) | 50 | 2B | Battery 3 firmware |
| ECU FW | DIS (0x01) | 76 | 2B | ECU firmware version |
| BLE FW | BLE (0x04) | 104 | 2B | BLE module firmware |
| ABS FW | DIS (0x01) | 208 | 2B | ABS firmware version |
| Charger FW | DIS (0x01) | 93 | 2B | Charger firmware |
| DIS part number | DIS (0x01) | 80 | 14B | Dashboard part number |
| ECU part number | ECU (0x09) | 40 | 14B | ECU part number |
| MCU part number | MCU (0x02) | 16 | 14B | MCU part number |
| Timezone | DIS (0x01) | 134 | 2B | Timezone setting (read/write) |

---

## Polling schedule

The app polls different registers at different intervals depending on the active screen:

| Period | Register types |
|--------|---------------|
| Once (0) | Static info (serial, firmware versions) |
| 500 ms | Fast-changing: speed, power |
| 1,000 ms | Medium: running time, trip max speed |
| 2,000 ms | Slow: range, battery level, mileage |
| 3,000 ms | Very slow: tire pressure, temperature |


---

<!-- page: board-addressing -->

# Board Addressing & Devices

Each Segway-Ninebot vehicle consists of multiple **boards** (modules), each with its own address. Commands are routed to specific boards using the `TARGET_ID` field in the frame.

---

## Board types

| Board | String ID | Hex | Description |
|-------|-----------|-----|-------------|
| DIS | `dis` | varies | Display / Dashboard controller |
| CTRL | `ctrl` | varies | Main controller |
| BLE | `ble` | varies | Bluetooth module |
| BMS | `bms` | varies | Battery Management System (primary) |
| BMS2 | `bms2` | varies | Battery Management System (secondary) |
| BMS3 | `bms3` | varies | Battery Management System (tertiary) |
| BMS4 | `bms4` | varies | Battery Management System (quaternary) |
| MCU | `mcu` | varies | Microcontroller unit |
| ECU | `ecu` | varies | Electronic Control Unit |
| SUB_CTRL | `sub_ctrl` | varies | Secondary controller |
| DRIVER | `driver` | varies | Motor driver |
| AHRS | `ahrs` | varies | Attitude & Heading Reference System |
| UPC | `upc` | varies | Uninterruptible Power Controller |
| ANCHOR | `anchor` | varies | Anchor/dock module |
| DBOARD | `dboard` | varies | Dashboard board |
| MOTOR1 | `motor1` | varies | Motor 1 |
| MOTOR2 | `motor2` | varies | Motor 2 |
| TAG | `tag` | varies | Tag/tracking module |
| PTZ | `ptz` | varies | Pan-Tilt-Zoom (camera) |
| BFG | `bfg` | varies | BLE Firmware Gateway |

---

## Protocol identifier

The `BT_ID` field (byte position 3 in Encryption2 frames) is always `0x3E` (62). This identifies the Bluetooth protocol layer — it is **not** a board address. Frames with `BT_ID != 0x3E` are silently discarded.

---

## Board ID routing

Each board has two IDs:

- **sendId**: Used as `TARGET_ID` when sending commands **to** this board
- **receiveId**: Expected in response frames **from** this board

These IDs are defined in the device configuration and vary by device model.

---

## Example: Segway eScooter E (E125S) module map

Modules referenced by the **Segway eScooter E** config (`serverId 81`, HW 66 — the
E125S). The E150S / E250S (`serverId 14102`, HW 4102) are a **separate** config
family. The module list is generated from the config package; the numeric target
bytes come from the app's BoardConfig (see `board_ids.json`):

<!-- GENERATED by generate_reference.py from device_configs (ground truth). Do not edit by hand — edit the config or the generator. -->
Modules referenced by this family's config, joined to the numeric BLE target byte (from `board_ids.json` — the numeric IDs are the one thing not carried in the config package).

| Module | Target | In config | Live-confirmed | Note |
|---|---|---|---|---|
| `abs` | `0x1B` | ✓ |  |  |
| `abs-f` | `0x1B` | ✓ |  |  |
| `abs-r` | `0x1C` | ✓ |  |  |
| `ble` | `0x04` | ✓ | ✓ | handshake target |
| `bms-ble1` | `0x0D` | ✓ |  |  |
| `bms-ble2` | `0x0E` | ✓ |  |  |
| `bms-ble3` | `0x0F` | ✓ |  |  |
| `bms1` | `0x07` | ✓ | ✓ | ~232 registers |
| `bms2` | `0x06` | ✓ | ✓ | ~231 registers |
| `bms3` | `0x05` | ✓ |  | absent on 2-battery units |
| `chg` | `0x20` | ✓ | ✓ | 16 registers respond at 0x20 |
| `dis` | `0x01` | ✓ | ✓ | answers every index (256) |
| `dvr-f` | `0x31` | ✓ |  |  |
| `ecu` | `0x09` | ✓ | ✓ | power state + vehicle actions + config block |
| `fl-apl` | `0x22` | ✓ |  |  |
| `gl-apl` | `0x34` | ✓ |  |  |
| `hep` | `0x11` | ✓ |  |  |
| `htg` | `0x35` | ✓ |  |  |
| `light` | `0x15` | ✓ |  |  |
| `mcu` | `0x02` | ✓ | ✓ | E125S: part number only, no gear registers |
| `tft` | `0x23` | ✓ |  |  |

---

## Board availability by power state

Not all boards are accessible when the vehicle is powered off. Only boards with independent power (BLE module, dashboard) respond to register reads when the ignition is off. Commands sent to sleeping boards time out silently with no response.

**Confirmed on E125S (live BLE full-register sweep):**

| Board | Target | Off | On | Notes |
|-------|--------|-----|-----|-------|
| DIS (Dashboard) | 0x01 | yes | yes | Always powered — answers every index; aggregates other boards |
| BLE | 0x04 | yes | yes | Battery-powered radio module |
| ECU / VCU | 0x09 | yes | yes | Power state via `rMainPower` (0x03); config block at 0xDF |
| MCU | 0x02 | **no** | yes\* | \*Even powered on, answers only its part number (0x00/0x10) — this family has no MCU gear registers |
| BMS1 | 0x07 | **no** | yes | ~232 registers when awake |
| BMS2 | 0x06 | **no** | yes | ~231 registers when awake |
| BMS3 | 0x05 | **no** | **no** | Absent on 2-battery units |
| CHG | 0x20 | **no** | charging | 16 registers respond |

!!! warning "Addresses come from the config, not the old 0x20/0x22/0x25 scheme"
    On the E-series the motor controller is **0x02**, the batteries **0x06/0x07**, and the ECU **0x09** — matching this family's config (and live-confirmed). There is no board at **0x25**. Earlier drafts used a different family's `0x20`/`0x22`/`0x23`/`0x25` convention.

!!! info "Reading power state (`rMainPower`, ECU 0x03)"
    Bit **3 (`0x08`) = powered on**. Observed `0x01F7` (503) = off; `0x05FF` (1535) or `0x01FF` (511) = on — bit 3 is the reliable cross-unit indicator. Bit **2 (`0x04`) = main battery present** (set even in standby, so *not* an on/off signal).

!!! tip "Dashboard as proxy"
    When the vehicle is off, read battery level (DIS:0xB5), range (DIS:0x25), and odometer (DIS:0xB7) from the **DIS board** (0x01) rather than directly from BMS. DIS aggregates data from sleeping boards and keeps cached values available.

---

## Supported device families

Every device family in the manifest, with its protocol/encryption values, is
generated from the pulled config packages + app scan config — so it never drifts:

<!-- GENERATED by generate_reference.py from device_configs (ground truth). Do not edit by hand — edit the config or the generator. -->
All **66 device families** from `manifest.json`, joined to the scan-config protocol values (`backup_config`). `ble_protocol` and `encrypt` are the **static** config values; `-` = field absent (runtime default applies).

### Kick scooters

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Ninebot KickScooter Air | 58 | 35 | 55 | 2 | - |  |
| Ninebot KickScooter E | 55 | 39 | 106 | 2 | - |  |
| Ninebot KickScooter ES | 52 | 33 | 84 | 2 | 0 |  |
| Ninebot KickScooter Max | 54 | 36 | 68 | 2 | 0 |  |
| Ninebot Kickscooter C2 Pro | 535 | 124 | 70 | 2 | - |  |
| Ninebot Kickscooter D18 | 525 | 116 | 46 | - | 2 |  |
| Ninebot Kickscooter D28 | 526 | 114 | 47 | - | 2 |  |
| Ninebot Kickscooter D38 | 527 | 115 | 46 | - | 2 |  |
| Ninebot Kickscooter E2/E2 Plus | 536 | 125 | 69 | 2 | - |  |
| Ninebot Kickscooter F | 521 | 44 | 63 | 2 | - |  |
| Ninebot Kickscooter F | 534 | 123 | 55 | 2 | - |  |
| Ninebot Kickscooter F2 | 538 | 127 | 104 | 2 | - |  |
| Ninebot Kickscooter F2 Plus | 539 | 128 | 104 | 2 | - |  |
| Ninebot Kickscooter F2 Pro | 540 | 129 | 104 | 2 | - |  |
| Ninebot Kickscooter F65 | 530 | 45 | 59 | - | 2 |  |
| Ninebot Kickscooter G65 | 531 | 120 | 63 | - | 2 |  |
| Ninebot Kickscooter MAX G2 | 537 | 131 | 121 | - | 2 |  |
| Ninebot Kickscooter UiFi 1 | 532 | 121 | 74 | - | 2 |  |
| Ninebot Kickscooter UiFi 1 Pro | 533 | 122 | 74 | - | 2 |  |
| Ninebot eKickScooter E2 Pro | 541 | 141 | 107 | 2 | - |  |
| Segway  ST2 Pro | 544 | 136 | 83 | - | 2 |  |
| Segway GT1 | 523 | 112 | 86 | - | 2 |  |
| Segway GT2 | 524 | 113 | 83 | - | 2 |  |
| Segway P100S | 529 | 119 | 91 | - | 2 |  |
| Segway P65 | 528 | 118 | 91 | - | 2 |  |
| Segway SuperScooter GT3 | 10257 | 257 | 192 | 2 | 2 |  |
| Segway ZT3 Pro | 10256 | 256 | 191 | 2 | 2 |  |
| Segway eKickscooter Ninebot MAX G3/MAX G3 Plus | 10258 | 258 | 192 | 2 | 2 |  |
| eKickScooter E3 Series | 10261 | 261 | 145 | 2 | - |  |
| eKickScooter F3 | 10259 | 259 | 192 | 2 | 2 |  |

### Mopeds & motorcycles

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| SEGWAY E150S / SEGWAY E250S | 14102 | 4102 | 512 | 2 | 2 |  |
| Segway eMoped B | 110 | 73 | 511 | 2 | - |  |
| Segway eMoped B | 111 | 86 | 511 | 2 | - |  |
| Segway eMoped C | 105 | 67 | 511 | 2 | - |  |
| Segway eScooter E | 81 | 66 | 512 | 2 | - | Enc2/gen2 |
| Segway eScooter N | 820 | 89 | 512 | 2 | - |  |

### Self-balancing

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Ninebot S 2 | 33 | 30 | 98 | 1 | - |  |
| Ninebot S L | 39 | 28 | 96 | 2 | - |  |
| Ninebot S Nano | 37 | 25 | 83 | 2 | - |  |
| Ninebot S Nano | 38 | 27 | 82 | 2 | - |  |
| Ninebot S-Max | 35 | 24 | 85 | 1 | - |  |
| Ninebot S-Max | 351 | 26 | 92 | 1 | - |  |
| Ninebot S-Plus | 6 | 20 | 98 | 2 | - |  |
| Ninebot-S | 3 | 3 | 84 | 1 | - |  |
| Segway miniLITE | 32 | 22 | 73 | 2 | - |  |

### GoKarts

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Ninebot Gokart | 7 | 48 | 88 | 2 | - |  |
| Ninebot Gokart Pro | 72 | 49 | 93 | 2 | - |  |
| Ninebot Gokart Pro Automobili Lamborghini Edition | 73 | 50 | 100 | 2 | - |  |
| Segway Gokart Kit 2 | 77 | 57 | 102 | 2 | - |  |
| Segway Gokart Pro 2 | 76 | 56 | 116 | 2 | - |  |
| Segway Gokart Pro Bumblebee Limited Edition | 74 | 54 | 94 | 2 | - |  |
| Segway Gokart Pro Optimus Prime Limited Edition | 75 | 55 | 95 | 2 | - |  |

### Unicycles

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Ninebot One | 2 | 2 | 52 | 1 | - |  |
| Ninebot One A1 | 4 | 19 | 72 | 1 | - |  |
| Ninebot One Z | 42 | 18 | 69 | 2 | - |  |

### E-bikes

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Segway E-bike Muxi | 27153 | 17153 | 166 | 2 | 2 |  |
| Segway E-bike Myon | 26384 | 16384 | 165 | 2 | 2 |  |
| Segway Xyber | 27152 | 17152 | 166 | 2 | 2 |  |
| Xafari | 26640 | 16640 | 159 | 2 | 2 |  |

### Speakers

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Ninebot Engine Speaker | 1110 | 242 | 5 | 2 | 0 |  |
| Segway-Ninebot Engine Speaker 2 | 1111 | 244 | 5 | 2 | 0 |  |
| 九号引擎音箱II | 27410 | 17410 | 5 | 2 | 0 |  |

### Power stations

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Lumina-500 | 20752 | 10752 | 104 | 2 | 2 |  |
| Segway Portable Power Station Cube | 1112 | 208 | 104 | 2 | 2 |  |

### Armor kits

| Family | serverId | HW id | Commands | ble_protocol | encrypt | Live-confirmed |
|---|---|---|---|---|---|---|
| Ninebot Mecha Kit | 107 | 51 | 104 | 2 | - |  |
| Ninebot Mecha Kit | 1071 | 52 | 104 | 2 | - |  |

!!! note "Encryption is negotiated at runtime"
    The `encrypt` column is the *static* scan-config default. A device can advertise a higher encryption version, which the app honours at connect time. **Segway eScooter E (HW 66 / serverId 81 — the E125S family)** carries no static `encrypt` value yet completes a full **Encryption2/gen2** AES handshake on real hardware. Do not infer the wire encryption from this column alone. Note also that E125S (HW 66) and E150S/E250S (HW 4102 / serverId 14102) are **separate config families**.

## Protocol selection

Each device's configuration specifies two values that determine the BLE protocol class:

- **`ble_protocol`** — frame format: `1` = Protocol 1 (`0x55AA`), `2` = Protocol 2 (`0x5AA5`)
- **`encrypt`** — encryption version: `0` = XOR/none, `2` = Encryption2 (AES-CCM), `3` = Encryption3 (V3Auth)

The app's `DynamicDevice.createBleProtocol()` selects the protocol class:

```
ble_protocol + encrypt → Protocol class

  protocol=2, encrypt=2  →  BleEncryption2Protocol2  (most devices)
  protocol=2, encrypt=3  →  BleEncryption3Protocol2  (newest devices)
  protocol=2, encrypt=0  →  BleProtocol2             (XOR only)
  protocol=1, encrypt=2  →  BleEncryption2Protocol1
  protocol=1, encrypt=0  →  BleProtocol1             (no encryption)
```

!!! info "All BLE protocols use `0x5A 0xA5`"
    Every BLE protocol variant (Protocol 2, Encryption2, Encryption3) uses the same `0x5A 0xA5` header. The `0x5A 0xB5` header is exclusively used by **WiFi v2 transport** (`WifiEncryptionProtocol2`), which supports 2-byte length fields for payloads up to 65,535 bytes.

The `encrypt` value from the config is a *default* — the actual encryption version can also be determined at runtime from BLE advertisement manufacturer data (manufacturer ID `0x4E42` or `0x4E43`).

### Protocol class hierarchy

```
BleProtocol1           — 0x55AA, optional XOR
BleProtocol2           — 0x5AA5, optional XOR
BleEncryption2Protocol — 0x5AA5, AES-128 CTR + CBC-MAC (abstract)
  ├── BleEncryption2Protocol1 — Protocol 1 framing + AES
  ├── BleEncryption2Protocol2 — Protocol 2 framing + AES (most common)
  └── BleEncryption3Protocol2 — Protocol 2 framing + V3Auth
WifiEncryptionProtocol  — 0x5AA5, WiFi transport
WifiEncryptionProtocol2 — 0x5AB5, WiFi v2 (extended length)
```

---

!!! note "Encryption3 / V3Auth"
    No devices in the current scan config have `encrypt=3` set statically. Encryption3 support is determined at runtime from the device's BLE advertisement data (`encryptProtocolVersion == 3`). Devices that support V3Auth use `BleEncryption3Protocol2` with a different handshake flow (`conectV3()` instead of `connectGetSN()`).


---

<!-- page: devices/ekickscooter-e3-series -->

# eKickScooter E3 Series


| Property | Value |
|----------|-------|
| **Model** | scooter |
| **Hardware ID** | 261 (0x105) |
| **Server ID** | 10261 |
| **Commands** | 145 |
| **Default timeout** | 1000 ms |
| **Default retry** | 5 |

### Default command types

| Type | Value |
|------|-------|
| `cmd_read` | 1 (0x01) |
| `cmd_readACK` | 4 (0x04) |
| `cmd_write` | 2 (0x02) |
| `cmd_writeACK` | 5 (0x05) |
| `cmd_writeNR` | 3 (0x03) |

---

## Command reference

### System commands

| Name | Cmd | Index | Ops | Data | Description |
|------|-----|-------|-----|------|-------------|
| `iapBegin` | 7 (0x07) | 0 | cmd 7 | — |  |
| `iapWrite` | 8 (0x08) | 0 | cmd 8 | — |  |
| `iapCRC` | 9 (0x09) | 0 | cmd 9 | — |  |
| `firmwareReset` | 10 (0x0A) | 0 | cmd 10 | 0B | resp idx: 0 |

### ble

| Name | Index | Ops | Data | Resp Index |
|------|-------|-----|------|------------|
| `rAccState` | 77 (0x4D) | read | 2B | 77 |
| `openAcc_timout` | 30 (0x1E) | writeNR | 1B | 30 |
| `rStateBool` | 82 (0x52) | read | 2B | — |
| `wStartBond` | 30 (0x1E) | cmd 110 (0x6E) | — | — |
| `triggerHidBond` | 14 (0x0E) | cmd 110 (0x6E) | — | — |
| `resetHID` | 13 (0x0D) | cmd 110 (0x6E) | — | — |
| `clearHIDBond` | 9 (0x09) | cmd 110 (0x6E) | — | — |
| `clearAllHIDBond` | 12 (0x0C) | cmd 110 (0x6E) | — | — |
| `setHIDRSSI` | 2 (0x02) | cmd 110 (0x6E) | — | — |
| `getHIDRSSI` | 11 (0x0B) | cmd 110 (0x6E) | — | — |
| `rHidBool` | 80 (0x50) | read | 2B | — |
| `rLock` | 28 (0x1C) | read | 2B | 28 |
| `setLock` | 28 (0x1C) | writeNR | — | 28 |
| `rPwd` | 29 (0x1D) | read | 2B | 29 |
| `setPwd` | 29 (0x1D) | writeNR | — | — |
| `clearAllKeys` | 0 | cmd 128 (0x80) | — | 0 |
| `rUUID` | 120 (0x78) | read | 16B | 120 |
| `openFindMyPairBroadcast` | 0 | cmd 122 (0x7A) | — | 0 |
| `unbondFindMy` | 0 | cmd 123 (0x7B) | — | 0 |
| `rFindMyPairBroadcast` | 32 (0x20) | read | 2B | 32 |
| `rFindMyBondStatus` | 23 (0x17) | read | 2B | 23 |
| `rFindMyLocationStatus` | 33 (0x21) | read | 2B | 33 |
| `rBlePn` | 89 (0x59) | read | 14B | 89 |
| `wUnixTime` | 38 (0x26) | writeNR | 4B | — |
| `rLogBool` | 52 (0x34) | read | 2B | 52 |
| `startSyncLog` | 1 (0x01) | cmd 32 (0x20) | — | — |
| `acceptLog` | — | read | 2B | 0 |
| `stopSyncLog` | 2 (0x02) | cmd 32 (0x20) | — | — |
| `rBleBox` | 1024 (0x400) | cmd 5 (0x05) | 4B | 1024 |
| `openAcc` | 1 (0x01) | cmd 106 (0x6A) | 0B | 1 |

### bms

| Name | Index | Ops | Data | Resp Index |
|------|-------|-----|------|------------|
| `rMaxPower` | 130 (0x82) | read | 2B | 130 |
| `setMaxPower` | 63 (0x3F) | writeNR | — | — |
| `rBmsSn` | 2 (0x02) | read | 14B | 2 |
| `rBatterySN` | 2 (0x02) | read | 14B | — |
| `rVoltage` | 140 (0x8C) | read | 4B | — |
| `rBmsTmp` | 150 (0x96) | read | 4B | — |
| `rBmsSOC` | 143 (0x8F) | read | 2B | — |
| `rBmsCapacity` | 90 (0x5A) | read | 2B | — |
| `rBmsRB` | 91 (0x5B) | read | 2B | — |
| `rBmsVer` | 14 (0x0E) | read | 2B | — |
| `rBMSCur` | 141 (0x8D) | read | 2B | — |
| `rBMSVolt` | 140 (0x8C) | read | 2B | — |
| `rBmsMoreInfoLT` | 234 (0xEA) | read | 2B | 234 |
| `rBmsRemainCapacityLT` | 138 (0x8A) | read | 2B | 138 |
| `rBmsManufactureDateLT` | 10 (0x0A) | read | 2B | 10 |
| `rBmsEnergyThroughputLT` | 227 (0xE3) | read | 4B | 227 |
| `rBmsCapacityThroughputLT` | 225 (0xE1) | read | 4B | 225 |
| `rBmsCycleCountLT` | 89 (0x59) | read | 2B | 89 |
| `rBmsDeepDischargeCountLT` | 137 (0x89) | read | 2B | 137 |
| `rBmsExtremeUseTimeLT` | 245 (0xF5) | read | 4B | 245 |
| `rBmsExtremeChargeTimeLT` | 247 (0xF7) | read | 4B | 247 |
| `wSysTime` | 16 (0x10) | cmd 43 (0x2B) | — | 16 |
| `rBmsTmp3` | 249 (0xF9) | read | 4B | — |
| `rBmsTempFrequence` | 150 (0x96) | read | 16B | 150 |
| `rBmsCellVolFrequence` | 160 (0xA0) | read | 0x1A | 160 |

### bms2

| Name | Index | Ops | Data | Resp Index |
|------|-------|-----|------|------------|
| `rBatterySN2` | 2 (0x02) | read | 14B | — |
| `rVoltage2` | 140 (0x8C) | read | 4B | — |
| `rBmsSOC2` | 143 (0x8F) | read | 2B | — |
| `rBmsCapacitys2` | 90 (0x5A) | read | 2B | — |
| `rBmsRB2` | 91 (0x5B) | read | 2B | — |
| `rBmsVer2` | 14 (0x0E) | read | 2B | — |
| `rBms2MoreInfoLT` | 234 (0xEA) | read | 2B | 234 |
| `rBms2RemainCapacityLT` | 138 (0x8A) | read | 2B | 138 |
| `rBms2ManufactureDateLT` | 10 (0x0A) | read | 2B | 10 |
| `rBms2EnergyThroughputLT` | 227 (0xE3) | read | 4B | 227 |
| `rBms2CapacityThroughputLT` | 225 (0xE1) | read | 4B | 225 |
| `rBms2CycleCountLT` | 89 (0x59) | read | 2B | 89 |
| `rBms2DeepDischargeCountLT` | 137 (0x89) | read | 2B | 137 |
| `rBms2ExtremeUseTimeLT` | 245 (0xF5) | read | 4B | 245 |
| `rBms2ExtremeChargeTimeLT` | 247 (0xF7) | read | 4B | 247 |
| `rBmsTmp4` | 249 (0xF9) | read | 4B | — |
| `rBmsTmp2` | 150 (0x96) | read | 4B | — |

### mcu

| Name | Index | Ops | Data | Resp Index |
|------|-------|-----|------|------------|
| `rActDate` | 105 (0x69) | read | 2B | 105 |
| `active` | 0 | cmd 87 (0x57) | — | — |
| `rBool` | 178 (0xB2) | read | 2B | 178 |
| `rFunBool` | 125 (0x7D) | read | 2B | 125 |
| `setFunBool` | 125 (0x7D) | writeNR | — | — |
| `setCruice` | 124 (0x7C) | writeNR | 1B | 124 |
| `readCruice` | 124 (0x7C) | read | 2B | 124 |
| `setDecMode` | 118 (0x76) | writeNR | 2B | 118 |
| `readDecMode` | 118 (0x76) | read | 2B | 118 |
| `lock` | 112 (0x70) | writeNR | 1B | 112 |
| `unlock` | 113 (0x71) | writeNR | 1B | 113 |
| `rLeftMileage` | 37 (0x25) | read | 2B | 37 |
| `rBattery` | 180 (0xB4) | read | 2B | 180 |
| `rSN` | 16 (0x10) | read | 14B | 16 |
| `rMileage` | 183 (0xB7) | read | 4B | 183 |
| `rBodyTemp` | 62 (0x3E) | read | 2B | — |
| `rMCUV` | 26 (0x1A) | read | 2B | — |
| `rCtrlV` | 26 (0x1A) | read | 2B | 26 |
| `rBleV` | 104 (0x68) | read | 2B | 104 |
| `rBmsV` | 103 (0x67) | read | 2B | — |
| `rBms2V` | 102 (0x66) | read | 2B | — |
| `rStartSpeed` | 127 (0x7F) | read | 2B | — |
| `wStartSpeed` | 127 (0x7F) | writeNR | — | — |
| `rPedestrianMode` | 119 (0x77) | read | 2B | — |
| `wPedestrianMode` | 119 (0x77) | writeNR | — | — |
| `setHCali` | 122 (0x7A) | writeNR | 1B | — |
| `rSpeed` | 181 (0xB5) | read | 2B | — |
| `rCPUId` | 218 (0xDA) | read | 12B | 218 |
| `rRand` | 228 (0xE4) | read | 6B | 228 |
| `rFlag` | 231 (0xE7) | read | 2B | 231 |
| `rLightMode` | 122 (0x7A) | read | 2B | 122 |
| `setLightMode` | 122 (0x7A) | writeNR | — | — |
| `setLedModel` | 141 (0x8D) | writeNR | — | 141 |
| `readLedModel` | 141 (0x8D) | read | 2B | 141 |
| `setEGearModel` | 138 (0x8A) | writeNR | — | 138 |
| `readEGearModel` | 138 (0x8A) | read | 2B | 138 |
| `setDGearModel` | 139 (0x8B) | writeNR | — | 139 |
| `readDGearModel` | 139 (0x8B) | read | 2B | 139 |
| `setSGearModel` | 140 (0x8C) | writeNR | — | 140 |
| `readSGearModel` | 140 (0x8C) | read | 2B | 140 |
| `rErrorCode` | 27 (0x1B) | read | 2B | — |
| `rWarnCode` | 28 (0x1C) | read | 2B | — |
| `rTcs` | 243 (0xF3) | read | 2B | 243 |
| `setTcs` | 243 (0xF3) | writeNR | — | 243 |
| `rShowHideBool` | 35 (0x23) | read | 2B | 35 |
| `rSingleMileage` | 185 (0xB9) | read | 2B | — |
| `rRunningTime` | 59 (0x3B) | read | 2B | — |
| `rGearMode` | 117 (0x75) | read | 2B | 117 |
| `setClearTireTips` | 1 (0x01) | cmd 17 (0x11) | — | 1 |
| `rMcuTireTips` | 143 (0x8F) | read | 2B | 143 |
| `rFunDisplayBool3` | 49 (0x31) | read | 2B | 49 |
| `setMaxSpeed` | 148 (0x94) | writeNR | — | 148 |
| `rEncryptionFlag` | 149 (0x95) | read | 2B | 149 |
| `rGearEDMin` | 106 (0x6A) | read | 2B | 106 |
| `rGearEDMax` | 108 (0x6C) | read | 2B | 108 |
| `rGearSRMin` | 107 (0x6B) | read | 2B | 107 |
| `rGearSRMax` | 109 (0x6D) | read | 2B | 109 |
| `rGearED` | 110 (0x6E) | read | 2B | 110 |
| `rGearSR` | 111 (0x6F) | read | 2B | 111 |
| `setGearED` | 110 (0x6E) | writeNR | 2B | 110 |
| `setGearSR` | 111 (0x6F) | writeNR | 2B | 111 |
| `rEGear` | 98 (0x62) | read | 2B | 98 |
| `setEGear` | 98 (0x62) | writeNR | 2B | 98 |
| `rDGear` | 99 (0x63) | read | 2B | 99 |
| `setDGear` | 99 (0x63) | writeNR | 2B | 99 |
| `rSGear` | 100 (0x64) | read | 2B | 100 |
| `setSGear` | 100 (0x64) | writeNR | 2B | 100 |
| `rMaintainCode` | 54 (0x36) | read | 2B | 54 |
| `setMaintainCode` | 54 (0x36) | writeNR | 2B | 54 |
