---
name: e3-module-scaffold
description: Four-step workflow for creating any new E3Cockpit Swift module or file. Use whenever adding a new .swift file. Do NOT use for edits to existing files.
---

# E3 Module Scaffold

1. Create the file in the matching folder under `E3Cockpit/`, under 250 lines.
2. Verify single-target membership in `project.yml`: files under `E3Cockpit/` belong to the one
   `E3Cockpit` app target automatically. Add no new targets or extensions, and never hand-edit a
   `.xcodeproj`.
3. Add a matching XCTest in `E3CockpitTests/` named `<Type>Tests.swift`.
4. Update `PROJECT_STATE.md`, then run `python scripts/preflight_check.py`.
