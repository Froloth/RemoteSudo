# RemoteSudo — Product Specification

> Compiled by `design-workbench` on 2026-12-13T23:08:08.575Z.

## 30-Second Value Proposition
macOS 보관함·실시간 승인·APNs Dynamic Island 발송·원격 제어를 통합한 RemoteSudo Mac 앱 레이아웃 개편 (Round 2)

## Target Audience & Platforms
- **Audience**: 에이전트 CLI·MCP와 Mac 원격 화면 제어를 함께 쓰는 시니어 엔지니어 (macOS 중심)
- **Platforms**: apple
- **Slug**: `remote-sudo`

## Everyday Feel References
- 후보 A: macOS 네이티브 사이드바 커맨드 센터 + 분리된 설정(⌘,) 창
- 후보 B: 상단 4-노드 하드웨어 계측 리본 + 우측 실시간 승인/임대 관제 콘솔
- 후보 C: 중복 버튼을 없앤 메뉴바 팝오버 중심 + 미니멀 보관함 창

## Non-Negotiable Product Constraints
- Round 1에서 확정된 hardware-vault-shield 에메랄드(#1C9262/#3DD68C)·티타늄 슬레이트 톤 유지
- 흔한 보라·인디고 SaaS 그라데이션(#6366F1/#8B5CF6) 및 과한 네온 발광 절대 배제
- 다크 모드 중립 카드 테두리는 과한 초록 대신 차분한 슬레이트(#26363F) 유지
- 중복 상단바·카드 3중 중첩·중복 잠금 해제/동기화 버튼 제거
- APNs Dynamic Island .p8 설정과 Design Studio 페어링 정책이 찾기 쉬운 정보 구조 확보

## Real Domain Copy & Stress Cases
- **Primary Action**: Touch ID 승인
- **Secondary Action**: 테스트 Dynamic Island 보내기
- **Navigation**: 보관함 · 승인 대기 · 원격 제어 · 기기 · 임대 · 활동 기록
- **Long String Stress Test**: `oozoofrog-macmini.taild65e84.ts.net:5900 · dev.oozoofrog.RemoteSudoIOS.push-type.liveactivity`
- **Empty State**: 대기 중인 승인 요청이 없습니다 — Mac CLI·MCP 도구나 페어링 요청이 들어오면 이곳과 iPhone Dynamic Island에 동시에 표시됩니다.
- **Error State**: APNs 키(.p8)가 등록되지 않았습니다 — 설정(⌘,) → APNs · Dynamic Island에서 Apple .p8 키를 로컬 키체인에 등록하면 잠긴 iPhone에도 Dynamic Island를 바로 띄울 수 있습니다.
