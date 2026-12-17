---
trigger: glob
globs: "**/BLE/**"
description: BLE and Encryption2 safety rules for scooter communication code.
---

# BLE Safety

- Encryption2 uses `CommonCrypto` AES-128 ECB. Never import `CryptoKit` in `BLE/`.
- All BLE I/O goes through the `ScooterBLEActor` FIFO queue. No direct `CBPeripheral` writes elsewhere.
- `SET_PWD` is emitted only from the explicit two-step Force Re-Pair confirmation flow.
  Only `HandshakeManager.swift`, `RegisterLabView.swift` and `ScooterBLEConstants.swift` may reference it.
- RGB underglow writes: minimum 30s cooldown, write only on change.
- Decode only registers listed in `e3pro_registers.json`; check byte layouts against
  `docs/encryption2_spec.md` instead of recalling them.
- Never log or commit the session password or device ident.
- A value that was not read from the scooter is `estimated`, `stale` or `unavailable`, never `measured`.
