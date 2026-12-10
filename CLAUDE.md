# CLAUDE.md

## 프로젝트 개요

- Windows 11 침해사고 초동대응 자료 수집 스크립트 (발주처 명세서 기반 팀 프로젝트)
- 대상: Windows 11 23H2, 24H2 (x64), 로컬 계정 환경, 로컬 관리자 권한으로 로컬 실행
- 범위: 자료 자동 수집, 로컬 저장, 수집 결과 기록. 사고 판단, 악성코드 제거, 복구, 취약점 진단은 하지 않는다.

## 기준 문서

- `docs/output-structure.md`: 결과 폴더 구조, 파일명, CSV 열 이름·순서, 필수 열, 상태 코드, ErrorReason 코드, 시각 형식. **모든 결과물은 이 문서와 정확히 일치해야 한다.**
- 문서에 없는 결정이 필요하면 임의로 정하지 말고 사용자에게 질문한다.

## 저장소 구조와 역할

- `Invoke-IRCollect.ps1`: 메인. 사전 점검 → 모듈 실행 → 리포트. 수집 순서는 여기서 명시한다.
- `lib/`: 공통 모듈. 결과 저장, 시각 처리, 로그·상태 기록, 사전 점검, 외부 도구 실행은 반드시 여기 함수를 쓴다.
  - `Common.psm1`: 결과 폴더 생성, 시각 처리, 사용자\_SID 폴더명, 긴 경로 처리, CSV·JSON 저장
  - `Log.psm1`: collection_log, acquisition 기록, 상태 6종
  - `Precheck.psm1`: OS 빌드·관리자 권한·저장 경로·가용 공간 점검
  - `Tools.psm1`: 승인 도구 해시 확인 → 실행 → 로그
  - lib는 `Log → Tools → Common → Precheck` 순서로 불러온다. lib 모듈은 서로를 자동으로 불러오지 않으며, 모듈 하나만 시험할 때도 네 개를 이 순서로 불러온다.
- `modules/`: 수집 모듈. 파일 번호와 결과 폴더 번호가 1:1이다(`20_EventAutorun.ps1` → `20_event_autorun\`).
- `config/collect.json`: 수집 범위 설정. `config/tools.json`: 승인 도구 대장.
- 각 모듈은 담당자가 있다. **작업 요청을 받은 파일 외에는 수정하지 않는다.** 다른 파일 수정이 필요하면 무엇을 왜 바꿔야 하는지 먼저 설명하고 허락을 받는다.
- `lib/`에 필요한 함수가 없으면 모듈 안에 임시로 만들지 말고, 필요한 함수의 이름·매개변수·반환값을 정리해 사용자에게 보여 준다.

## 수집 순서 (발주처 답변 Q10)

1. 시스템 시각·식별 정보 (00)
2. 물리 메모리 (30)
3. 네트워크 연결(TCP/UDP)·SMB 세션 → 프로세스 → 로그인 세션 → ARP·DNS 캐시·NetBIOS·라우팅 (10)
4. 비휘발성: 이벤트·자동 실행 (20) → NTFS·레지스트리 (21) → 사용자 활동 (22)
5. 리포트 (80)

## 코드 작성 규칙

- PowerShell 5.1 호환 필수. PowerShell 7 전용 문법(`??`, `?.`, 삼항 연산자, `ForEach-Object -Parallel` 등)을 쓰지 않는다.
- 소스 파일 인코딩: UTF-8 with BOM. 줄바꿈: CRLF.
- PSScriptAnalyzer 경고가 나지 않게 작성한다.
- 함수 이름은 승인된 동사-명사 형식(`Get-`, `Export-`, `Invoke-` 등)을 쓴다.
- 모든 파일 경로는 따옴표로 감싼다. EVTX 파일명에 공백과 `%`가 들어간다.
- 경로는 전체 경로를 쓴다. 상대 경로에 의존하지 않는다.
- 각 함수에 짧은 주석(목적, 입력, 출력)을 단다.

## 수집 원칙 (TR-03)

- 금지: 재부팅, 로그 삭제, 서비스 중단·변경, 보안 설정 변경(Defender 끄기 포함), 레지스트리 쓰기, `reg load`.
- 대상 시스템에 파일을 쓰지 않는다. 결과는 `-OutputPath`로 지정한 경로에만 저장한다.
- 한 항목이 실패해도 예외를 밖으로 던지지 않고, 상태를 기록한 뒤 다음 항목으로 넘어간다.
- 외부 도구는 `Tools.psm1`을 통해서만 실행한다. `config/tools.json`에 없는 도구는 실행하지 않는다.
- 대상 사용자: `C:\Users\*` 중 Default, Public, Default User 등 기본 계정 제외.
- 사용자별 레지스트리는 현재 로드된 하이브(HKU)만 읽는다.

## 결과 기록 규칙 (상세는 output-structure.md)

- 상태 6종: `SUCCESS`, `EMPTY`, `ABSENT`, `UNSUPPORTED`, `PARTIAL`, `FAILED`
- CSV: 공통 저장 함수로만 저장. UTF-8 BOM. 열 이름·순서는 문서 그대로. 맨 끝 두 열은 `ObservedTime_UTC`, `ErrorReason`(80_report 제외).
- JSON: UTF-8 BOM 없음. `ConvertTo-Json -Depth 10`.
- 시각: UTC, `yyyy-MM-ddTHH:mm:ss.fffZ`.
- ErrorReason: 문서에 정의된 코드만 쓴다. 상세 오류 메시지는 collection_log의 Reason에 남긴다.
- ABSENT·UNSUPPORTED·FAILED는 열 제목 + 상태 표시 행 한 줄. EMPTY는 열 제목만.
- 항목마다 collection_log에 상태와 RecordCount를 남긴다. 파일을 복사·내보낸 항목은 acquisition에도 남긴다.
- 원본 파일은 원래 이름 그대로 저장한다. 파일명에 쓸 수 없는 이름만 문서에 정한 이름으로 바꾸고 원래 이름은 acquisition에 기록한다.

## 작업 방식

1. 구현 전에 계획을 먼저 보여 준다: 항목별 사용 명령/API, 출력 파일, 예상 실패 상황과 상태 코드. 불명확한 점은 질문 목록으로 따로 적는다.
2. 사용자가 승인하면 **항목 하나씩** 구현한다. 여러 항목을 한 번에 몰아서 만들지 않는다.
3. 항목마다 시험 방법을 함께 제시한다: 시험용 흔적을 만드는 명령, 결과에서 확인할 값, 실패 상황 재현 방법. `tests/New-TestArtifacts.ps1`, `tests/Remove-TestArtifacts.ps1`에 넣을 수 있는 형태로 쓴다.
4. 시험용 흔적 생성 코드는 tests/ 에만 둔다. 수집 모듈에는 넣지 않는다.

## Git

- `main`에 직접 커밋하지 않는다. 작업 브랜치: `feature/<번호>-<이름>` (예: `feature/20-event-autorun`)
- 작업 브랜치 예외: 여러 모듈에 걸친 수정은 `fix/<이름>`, `docs/<이름>`도 쓴다.
- 커밋 메시지: Conventional Commits 접두사(`feat`, `fix`, `docs`, `refactor`, `test`, `chore`)를 쓴다. 명세서 항목 번호는 범위로 붙인다.
  - 예: `feat(FR-04): services 수집 추가`, `fix(main): 80_Report 실패를 collection_log에 WARNING으로 기록`, `docs: 출력 구조 문서 보완`
- 수집 결과, 도구 바이너리, 메모리 이미지는 커밋하지 않는다.
