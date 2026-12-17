---
name: e3-ble-protocol
description: Encryption2 BLE and crypto workflow for the E3 Pro - frame layout, handshake, and adding register decoders with hex parity tests. Use when editing E3Cockpit/BLE/ or phase0_python/. Do NOT use for UI, navigation, or SwiftData logic.
---

# E3 BLE Protocol Workflow

References (read only what the task needs):
- `references/encryption2_spec.md`: transport UUIDs, frame formats, encryption, nonce, CBC-MAC,
  handshake, command registers, E3 series command table. Search by heading; do not load it whole.
- `references/e3pro_registers.json`: registers verified on our scooter. This is the only list to decode from.

Never state a byte offset, nonce rule or MAC detail from memory.

## Adding a register decoder

1. Find the register in `references/e3pro_registers.json`. If it is absent, stop: verify it on hardware
   first (Phase 0), then add it to that file and to `E3Cockpit/Resources/e3pro_registers.json`.
2. Write the decoder in `E3Cockpit/BLE/`, returning `ProvenancedValue<T>`.
3. Add an XCTest that checks hex parity against `E3CockpitTests/Fixtures/phase0_test_vectors.json`.
   With no matching vector, the decoder is unverified; say so.
4. Run `python scripts/preflight_check.py`.

## Safety

- AES-128 ECB via `CommonCrypto`, never `CryptoKit`.
- All I/O through the `ScooterBLEActor` FIFO.
- `SET_PWD` only from the two-step Force Re-Pair flow. It can replace the pairing password.
- RGB writes: change-only, 30s cooldown.
- Sanitize captures: no session password or device ident in the repo.
