---
name: e3-swiftui-craft
description: Build or refine E3Cockpit SwiftUI views with Tesla-OS daylight precision and zero AI-slop styling. Use when creating or editing any file in E3Cockpit/Views/. Do NOT use for BLE, physics, or SwiftData logic.
---

# E3Cockpit SwiftUI Craft Workflow

1. Read `E3Cockpit/App/DesignSystem.swift` and `PROJECT_STATE.md` before writing any view code.
2. Enforce canvas and surface hierarchy: `#090A0D` obsidian background, 1pt hairline card borders, zero drop shadows, semantic telemetry colors only (power draw, regen, steep grade >12%, reserve alert, stale).
3. Enforce legibility and glanceability:
   - Apply `.monospacedDigit()` to every speed, voltage, wattage, percentage, and ETA readout.
   - Display explicit `DataProvenance` indicators (subtle `Live` vs. `Last Known` pill) on every telemetry surface.
   - Enforce minimum 56x56pt touch targets on all Cockpit HUD controls and lock complex menus/Copilot browsing whenever speed > 0 mph.
   - Cap Parked Mode contextual cards to a maximum of 2 visible at once.
4. Keep every view file under ~350 lines by extracting focused subviews.
5. Run `python scripts/preflight_check.py` after saving.
