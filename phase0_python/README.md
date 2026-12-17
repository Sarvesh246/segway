# E3 Pro Phase 0 on Windows

Use Python 3.12 or newer and Git. Run the following from the repository root in PowerShell. The scripts use the pinned upstream Encryption2 implementation directly and use Bleak for Windows BLE.

```powershell
python -m venv .\phase0_python\.venv
$phase0Python = '.\phase0_python\.venv\Scripts\python.exe'
& $phase0Python -m pip install 'bleak==3.0.1' 'pycryptodome==3.23.0' 'qrcode[pil]==8.2'
git clone https://codeberg.org/NootNooot/segway-ninebot-ble-cli.git .\phase0_python\.upstream
git -C .\phase0_python\.upstream checkout --detach bb6f3d325237fa91e683df27f2197f9cb771e841
```

## Export from your backup

Use Apple Devices or iTunes to make a local, unencrypted backup after connecting to your E3 Pro in Segway Mobility. Select the individual backup folder containing `Manifest.db` and `Manifest.plist`. Apple Devices and Microsoft Store iTunes generally use `$env:USERPROFILE\Apple\MobileSync\Backup`. Desktop iTunes can use `$env:APPDATA\Apple Computer\MobileSync\Backup`. [Apple backup location guide](https://support.apple.com/en-us/108809)

```powershell
$phase0Backup = 'C:\path\to\the\device-backup-folder'
& $phase0Python .\phase0_python\extract_segway_creds.py $phase0Backup
```

If the backup contains more than one scooter, add `--serial` followed by the serial shown in Segway Mobility. The script looks up the app container through the backup manifest and searches its preferences and SQLite records. The QR and companion JSON go to `phase0_python/.phase0-private/`. Both contain reusable pairing material and should stay private. [Upstream QR format](https://nootnooot.codeberg.page/segway-ninebot-ble/credentials-qr/)

## Authenticate and capture

Turn the scooter on, leave it parked, and disconnect Segway Mobility from BLE. Enable Bluetooth on Windows and bring the PC within range.

```powershell
& $phase0Python .\phase0_python\verify_auth_and_capture.py --scan
$phase0Address = 'AA:BB:CC:DD:EE:FF' # Replace with your scooter address from the scan.
& $phase0Python .\phase0_python\verify_auth_and_capture.py --address $phase0Address
```

The script checks that `PRE_COMM` reports the expected scooter serial and an existing pairing. It sends `AUTH` with the stored pairing password and then issues four register reads for state of charge, voltage, current, and speed. Its transmit allowlist excludes `SET_PWD` and settings or vehicle-action commands. The identifier remains in the local QR and JSON. [Upstream BLE client](https://codeberg.org/NootNooot/segway-ninebot-ble-cli)

The defaults use the E3 Series BLE board `0x21` and Encryption2's `5A A5` framing. If you have evidence your firmware uses `5A B5`, pass `--gen gen3`. That flag selects framing within Encryption2. The script does not implement V3Auth. `--name` overrides the PRE_COMM key input if the firmware uses a different exact BLE device name.

All four validated replies are required before the script replaces `E3CockpitTests/Fixtures/phase0_test_vectors.json`. Schema 2 includes both directions' raw ciphertext, plaintext, nonce and reference CBC-MAC. Keep real captures local. The fixture excludes credentials, the scooter serial and address, and handshake frames. Values stay as raw bytes until the register layout and scaling have been confirmed on your firmware.

To replay a local Gen2 capture in XCTest, set `E3_PHASE0_SESSION_KEY_HEX` in the local Xcode Test action environment. Its value is the 16-byte AES key in hex, derived locally with the pinned `nb_crypto.derive_key` from the stored pairing password and the fixture's `challenge_hex` bytes. Keep the key out of the fixture, shared schemes and CI logs. The placeholder fixture skips the hardware test, while the independent reference vectors always run.

## Compare registers on your E3 Pro

Keep the scooter parked for settings experiments. Capture A, change one setting in Segway Mobility, disconnect the app from BLE, then capture B using the same options. Use an independent reading or observed setting to confirm which changed address belongs to that metric. Traffic, temperature, and battery drift can change other addresses between snapshots.

```powershell
$phase0Diff = '.\phase0_python\register_diff.py'
& $phase0Python $phase0Diff dump --address $phase0Address --out snapshot_a.json
# Change one setting through Segway Mobility, then disconnect the app from BLE.
& $phase0Python $phase0Diff dump --address $phase0Address --out snapshot_b.json
& $phase0Python $phase0Diff diff snapshot_a.json snapshot_b.json --label start_speed
```

Snapshot keys use `0xBBRR` with the board byte first. The dump sends one read at a time with at least 350 ms between requests. It reports missing replies separately and leaves them out of the snapshot. A diff compares addresses present in both files and displays the raw bytes and their unsigned interpretations. The optional `--range 0x20:0x82-0x87` extends a dump with two-byte reads inside bounded E3 ESC or main BMS configuration windows. Use the same ranges in both captures. [E3 Series command table](../docs/encryption2_spec.md#ekickscooter-e3-series)

Once you have independently confirmed a change, rerun the diff with `--verify` and `--observed`. This example uses the documented candidate for Start Speed. Substitute the address and observation from your own scooter. Repeating `--verify` records multiple confirmed addresses for one metric, such as temperature channels.

```powershell
& $phase0Python $phase0Diff diff snapshot_a.json snapshot_b.json --label start_speed `
    --verify 0x207F --observed 'Replace with your independently observed A and B settings'
& $phase0Python $phase0Diff export-map
```

`export-map` merges the recorded confirmations into `E3Cockpit/Resources/e3pro_registers.json` and lists pending metrics. If a firmware setting exposes no readable change in the probed windows, leave that metric pending. The map keeps raw observations until units, scaling, or bit fields are independently established.
