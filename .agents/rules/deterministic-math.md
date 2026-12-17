---
trigger: glob
globs: "**/Navigation/**, **/Intelligence/**, **/Copilot/**"
description: Keep routing, energy, parking, scheduling and learning math deterministic and shared.
---

# Deterministic Math

- Routing, energy, parking, scheduling and learning math live in one engine each.
  Screens and Copilot tools call the engine; they never re-implement it.
- Engines are pure: inputs in, result out. Inject time, location and randomness so XCTests can fix them.
- Outputs for range, ETA and schedule use `ProvenancedValue<T>`.
- A language model may explain or select; it never computes or invents a number.
- Missing inputs produce `unavailable`, not a plausible default.
- Every engine change ships with an XCTest.
