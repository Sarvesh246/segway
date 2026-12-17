---
trigger: glob
globs: "**/Views/**"
description: Visual and interaction rules for SwiftUI views.
---

# SwiftUI Craft

- Every view takes its tokens from `App/DesignSystem.swift`. No hardcoded colors, shadows or gradients.
- `.monospacedDigit()` on all numeric telemetry.
- Every telemetry surface shows a provenance pill (`Live` vs. `Last Known`).
- Cockpit HUD touch targets are at least 56x56pt.
- Above 0 mph, complex menus and Copilot browsing are locked.
- Parked Mode shows at most 2 contextual cards.
- Keep view files under ~250 lines.
- For building or polishing a view, follow the `e3-swiftui-craft` skill.
