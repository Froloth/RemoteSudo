# RemoteSudo — Design Environment

## Chosen Direction: 하드웨어 금고 · 보안 실드 (`hardware-vault-shield`)
- **Tagline**: 무광 티타늄 슬레이트 금고판 + 하단 에메랄드 열쇠 방패 배지 (에이전트 보안·Zero-Plaintext 강조)
- **Reference Metaphor**: 아노다이즈드 티타늄 하드웨어 보안 키 + 물리 금고 방패 계측기
- **Rationale**: 무광 티타늄-슬레이트 금고와 에메랄드 강조 톤을 기반으로 RemoteSudo 본질(원격 sudo 권한 승격·Zero-Plaintext 승인·Mac 원격 제어)에 집중한 순수 브랜드 체계를 구축합니다. (`rv_90a98afa300b` 승인: `biometric-relay-key`, 후보 B)

## Plain-Language Dial Summary
- **Density**: 58/100
- **Warmth**: 36/100
- **Border Clarity**: 82/100
- **Roundness**: 28/100
- **Motion**: 24/100

## Owner Co-Design Notes
- 2026-12-08 (Round 1 UI 토큰 확정, `rv_eee845d4b340`): `#1C9262` / `#3DD68C` 에메랄드 + `#0E1419` / `#EEF2F0` 티타늄-슬레이트 Apple 디자인 토큰(`hardware-vault-shield`) 확정.
- 2026-12-11 (`rv_90a98afa300b` 승인 — `biometric-relay-key`, 후보 B): 팀 아바타를 제거한 3안 비교 결과 기계식 티타늄 보안 키 + 에메랄드 원격 릴레이 아크(`biometric-relay-key`)가 최종 승인되어 정본 `.icon`(`Apps/RemoteSudo/Brand/RemoteSudo.icon`) 및 macOS·iOS·watchOS 에셋 카탈로그에 반영 완료.

## Explicitly Rejected Patterns
- `흔한 보라·인디고 SaaS 그라데이션(#6366F1/#8B5CF6) 및 과한 네온 발광`
- `앱 아이콘 내부의 작은 텍스트(REMOTESUDO, SUDO, FROLOTH, REMOTE 등 글자)`
- `팀 마스코트(아바타) 기반 앱 아이콘 — RemoteSudo 브랜드 개편에서 제외`

## Generated Platform Artifacts
- SwiftUI Tokens: `.design-env/generated/apple/DesignTokens.swift`
- Xcode Color Sets: `.design-env/generated/apple/Assets.xcassets/`

## Locked Design Tokens

<!-- design-workbench:tokens:start -->
> Single Source of Truth synced from `.design-env/tokens.json`.

### Semantic Color Tokens

| Token | Light | Dark | High-Contrast Light | High-Contrast Dark |
| --- | --- | --- | --- | --- |
| `color.canvas` | `#EFF4F2` | `#0F161A` | `#FFFFFF` | `#050608` |
| `color.surface` | `#F8FCFB` | `#172228` | `#F5F6F8` | `#0E1014` |
| `color.surfaceElevated` | `#FEFFFF` | `#202D35` | `#FFFFFF` | `#181C22` |
| `color.textPrimary` | `#132022` | `#ECF4F0` | `#0A0A0B` | `#FFFFFF` |
| `color.textSecondary` | `#4B6160` | `#98AEA8` | `#272A30` | `#E2E6EC` |
| `color.border` | `#89C7AE` | `#2C845E` | `#4A4F59` | `#8E96A4` |
| `color.borderStrong` | `#288963` | `#56DA9B` | `#0A0A0B` | `#FFFFFF` |
| `color.accent` | `#1C9262` | `#3DD68C` | `#156F4A` | `#6CE0A8` |
| `color.accentForeground` | `#FFFFFF` | `#0A1410` | `#FFFFFF` | `#050608` |
| `color.danger` | `#C93B32` | `#F06A61` | `#991B1B` | `#FF6B6B` |
| `color.success` | `#1C9262` | `#3DD68C` | `#14532D` | `#4ADE80` |
| `color.warning` | `#B57114` | `#E8A643` | `#854D0E` | `#FACC15` |

### Typography, Spacing, Radius & Motion

| Category | Token | Value |
| --- | --- | --- |
| Typography | `displayFont` | `'SF Pro Rounded', 'Pretendard Variable', -apple-system, sans-serif` |
| Typography | `bodyFont` | `'SF Pro Text', 'Pretendard Variable', -apple-system, sans-serif` |
| Typography | `monoFont` | `'SF Mono', ui-monospace, Menlo, monospace` |
| Typography | `appleDesign` | `rounded` |
| Typography | `size.body / title / display` | `15px / 23px / 29px` |
| Spacing | `xs / sm / md / lg / xl / panelPadding` | `4px / 9px / 15px / 21px / 30px / 19px` |
| Radius | `sm / md / lg / pill` | `4px / 7px / 11px / 999px` |
| Border | `width / strongWidth / focusRingWidth` | `1px / 2px / 2px` |
| Motion | `durationFast / Base / Slow` | `99ms / 171ms / 277ms` |
| Motion | `easing / spring` | `cubic-bezier(0.2, 0, 0, 1)` (response `0.27`, damping `0.87`) |
| Motion | `reducedMotionPolicy` | `respect-system-instant-fade` |
<!-- design-workbench:tokens:end -->

## Verification Commands
- Drift check: `design-workbench sync-check --project .`
- Deterministic lint: `design-workbench lint --project .`
