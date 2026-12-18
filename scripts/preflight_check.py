#!/usr/bin/env python3
"""Deterministic guardrail check for E3Cockpit Swift files."""
import pathlib, re, sys

ROOTS = (pathlib.Path("E3Cockpit"), pathlib.Path("E3CockpitTests"))
MAX_LINES = 250
errors = []

for path in (path for root in ROOTS for path in root.rglob("*.swift")):
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()
    rel = path.as_posix()

    if len(lines) > MAX_LINES:
        errors.append(f"[LINE CAP] {rel}: {len(lines)} lines (max {MAX_LINES})")

    # Native map rendering and destination lookup are isolated from the Google SDK and shared engines.
    for module in re.findall(r"^\s*(?:@\w+\s+)*import\s+(MapKit|WeatherKit)\b", text, re.MULTILINE):
        if module == "WeatherKit" or rel not in {"E3Cockpit/Views/RideMap.swift", "E3Cockpit/Views/AppleMapBridgeView.swift", "E3Cockpit/Views/DestinationSearch.swift", "E3Cockpit/Views/DestinationSearchHelper.swift", "E3CockpitTests/MapBehaviorTests.swift"}:
            errors.append(f"[MAPS/WEATHER] {rel}: unexpected {module} import")

    if "BLE/" in rel and "import CryptoKit" in text:
        errors.append(f"[CRYPTO] {rel}: CryptoKit forbidden in BLE/ â€” use CommonCrypto AES-128 ECB")

    if "SET_PWD" in text and path.name not in {"HandshakeManager.swift", "RegisterLabView.swift", "ScooterBLEConstants.swift"}:
        errors.append(f"[BLE SAFETY] {rel}: unauthorized SET_PWD reference")

    if "Views/" in rel and re.search(r"Color\s*\(\s*(hex:|red:)", text):
        errors.append(f"[DESIGN] {rel}: hardcoded Color() found â€” use DesignSystem.swift tokens")

if errors:
    print("\n".join(errors))
    sys.exit(1)
print("Preflight passed: all E3Cockpit invariants clean.")
