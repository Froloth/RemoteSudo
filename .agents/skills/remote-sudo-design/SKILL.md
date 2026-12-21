---
name: remote-sudo-design
description: Apply the locked RemoteSudo (후보 C · 메뉴바 중심 + 미니멀 금고 창) design environment tokens, anti-slop guardrails, and platform contracts when building or modifying UI and 3D scenes in this repository.
---

# RemoteSudo Design Environment Skill

Use this project-specific design environment for every UI or 3D change in **RemoteSudo**.

## Locked Identity
- **Direction**: 후보 C · 메뉴바 중심 + 미니멀 금고 창 (`mac-menubar-utility`)
- **Metaphor**: Raycast·1Password Mini 감각의 경량 Apple 네이티브 메뉴바 유틸리티
- **Layout Architecture**: `floating-toolbar` · `single-column` · `elevated-cards` · `editorial-index`
- **Key Accent**: `#1C9262` (Light) / `#3DD68C` (Dark)
- **Source of Truth**: `.design-env/tokens.json` + `DESIGN.md`

## Platform Consumption Rules
- **Apple Native**: Use `DesignTokens.Colors`, `DesignTokens.Typography` (Dynamic Type), `DesignTokens.Spacing`, and `DesignTokens.Motion.standard(reduceMotion:)`. Load colors from `.design-env/generated/apple/Assets.xcassets`. Never hardcode `Color(hex:)`, `.font(.system(size:))`, or magic fixed `.frame(width:height:)`.

## Explicitly Rejected Patterns
- Avoid generic AI SaaS clichés (purple hero gradients, unrequested cream/terracotta combos, decorative 01/02/03 badges).

## Mandatory Verification Before Finishing UI/3D Changes
1. Run `design-workbench sync-check --project .` to verify `DESIGN.md` matches `.design-env/tokens.json`.
2. Run `design-workbench lint --project .` and resolve all hard-blocking errors.
3. If a legitimate exception is required, record `{ "ruleId", "path", "reason" }` in `.design-env/allowlist.json` and prune unused entries.
