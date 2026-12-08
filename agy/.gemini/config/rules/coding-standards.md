---
trigger: always_on
description: "Human-maintainable coding standards: named helpers over magic math, simplicity, appropriate data placement, and zero LLM comment smells."
---

# Human-Maintainable Coding Standards

Follow these principles whenever writing, modifying, or reviewing code:

1. **Self-Documenting Code Over Magic Math**:
   - Replace unexplained magic numbers, raw bitmasks, and unnamed constants with named constants, `constexpr` values, enum variants, or externalized config fields.
   - Extract inline math formulas, coordinate/crop/tile projections, bit-packing expressions, color manipulations, and compound boolean conditions into small, descriptively named helper functions so call sites read clearly at a glance.
2. **Simplicity Over Cleverness**:
   - Prefer straightforward, human-readable control flow and data structures over dense, "cute", or overly clever code, even if it costs a tiny bit of performance.
   - Keep functions, classes, and modules focused and single-responsibility. Decompose monolithic routines into well-named helpers.
3. **Appropriate Data Placement**:
   - Avoid embedding bulky runtime data blobs (such as levels, tracks, palettes, or large tuning tables) inside implementation logic when external data/config files (`.json`, `.toml`, `.png`) are cleaner.
   - Small compile-time lookup tables (`const` / `constexpr`), SQL macro definitions, and focused unit-test fixtures are fine inline.
4. **No LLM Code Smells**:
   - Never add numbered section banner comments (e.g., `// --- 1. ... ---` or `// === ... ===`).
   - Do not write promotional or exclamation-mark comments (`!`) or speculative docstrings claiming unimplemented behavior.
   - Do not over-comment or restate what the code already says. Preserve existing copyright/license headers and unrelated docstrings, and add concise comments only when explaining *why* a non-obvious decision, invariant, hardware quirk, or locking constraint exists.
