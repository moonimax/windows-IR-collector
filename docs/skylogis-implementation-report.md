> 이 문서는 6193b21 당시의 역사적 구현 기록이다. 현재 동작과 검증은 [후속 변경 결과](skylogis-follow-up-report.md)와 [시스템 기준 정책](required-evidence.md)을 따른다. 아래 시나리오 요구·미커밋 상태는 당시 기록이다.

# SkyLogis Windows 수집기 변경 결과

기준일: 2026-12-07 KST. 구현 범위는 `windows-ir-collector` 내부이다. 프로젝트 문서는 읽기만 했으며 Linux 수집기와 다른 폴더는 수정하지 않았다. 자동 커밋·푸시·PR·병합은 수행하지 않았다. 구현/정적·모의 검증은 완료했으며 실제 Windows VM 통합 수집은 미검증이다.

## 1. 기존 코드에서 발견한 문제점

- 시작 시 main은 라이브러리 import만 있었고 사건/보고서 모듈 및 실행/인수 문서는 비어 있었다.
- 공통 설정만 있고 PC/DC 선택, 역할 검증, 설정 병합이 없었다. 지원 빌드는 Windows 11 22631/26100에 한정되어 있었다.
- Sysmon/Directory Service가 빠졌고 메일/첨부/결산 원본을 위한 전용 파일 수집이 없었다.
- 메모리 제외 프로젝트에서도 RAM 기반 공간 점검을 수행했고 HGFS 공간 조회 불가를 적절히 구분하지 못했다.
- 결과 경로와 수집기 경로 분리, 외부 공유 강제, 최종 증거 SHA-256 및 독립 검증 절차가 없었다.
- 등록 사용자 프로필을 기본 ProfilesDirectory 바로 아래로 제한하여 다른 볼륨/위치의 도메인 프로필이 제외될 수 있었다.
- File.Exists 선검사는 접근 거부를 미존재로 오인할 수 있었다. CSV 갱신은 HGFS가 지원하지 않을 수 있는 File.Replace에 의존했다.
- PCA를 빌드만으로 제외했고 동일한 모듈 진입 함수 이름을 메인에서 격리할 실행부가 없었다.

## 2. 요구사항과 기존 코드의 차이 및 적용 결정

| 기존 | SkyLogis 적용 |
| --- | --- |
| Windows 11 공통 수집 | 19045 PC/20348 실제 DC 추가, 22631/26100 코드 유지 |
| 단일 설정 | 공통 + PC/DC 최소 차이 병합, 동일 모듈 재사용 |
| WinPmem 우선 | PC/DC는 실행 전 VMware 별도 메모리 계획, WinPmem 제외. Default는 기존 기능 유지 |
| 사용자 활동 위주 | Thunderbird/피싱 ZIP/제한된 Temp/결산/hMail/Finance/확인 필요한 staging 추가 |
| 도구 SHA-256만 | 최종 사본·생성 파일 전체 SHA-256과 호스트 독립 검증 추가 |
| 미구현 main/report | 항목별 실패 후 계속, 메타데이터/필수 누락/봉인/해시 최종화 |

로컬 skylogis-docs의 38개 MD를 읽고 SSOT 자산·결정 로그를 우선했다. 실제 사용자 명칭 충돌은 계정 하드코딩 대신 ProfileList 열거로 처리했다. 피싱 ZIP의 `2025년` 표기는 프로젝트 D-03 그대로 유지했다. Finance의 로컬 경로를 추정하지 않고 DC의 Get-SmbShare로 확인한다. 확인되지 않은 운영 경로는 빈 설정으로 남겼다. 구체 근거는 [변경 계획](skylogis-change-plan.md)에 기록했다.

## 3. 변경/신규 파일 목록

수정(18): `.gitignore`, `Invoke-IRCollect.ps1`, `README.md`, `config/collect.json`, `config/tools.json`, `lib/Common.psm1`, `lib/Log.psm1`, `lib/Precheck.psm1`, `modules/00_Case.ps1`, `modules/10_Volatile.ps1`, `modules/20_EventAutorun.ps1`, `modules/21_NtfsRegistry.ps1`, `modules/22_Activity.ps1`, `modules/80_Report.ps1`, `docs/output-structure.md`, `docs/실행안내서.md`, `tests/README.md`, `tests/acceptance.md`.

신규(9): `config/collect-pc.json`, `config/collect-dc.json`, `modules/23_ScenarioArtifacts.ps1`, `tests/Test-Static.ps1`, `tests/Test-Core.ps1`, `tests/Verify-Evidence.ps1`, `tests/PSScriptAnalyzerSettings.psd1`, `docs/skylogis-change-plan.md`, 본 보고서.

`lib/Tools.psm1`, `modules/30_Memory.ps1`, 외부 도구 인수/승인 해시, 기존 tests/artifacts 및 기존 11종 CSV 스키마는 유지했다. JSON tools 파일은 BOM만 제거했다.

## 4. 파일별 수정 내용과 이유

| 파일 | 내용/이유 |
| --- | --- |
| Invoke-IRCollect | 사건/담당자/Profile/출력 입력, 사전 점검 후 실행, 자식 스코프 모듈 호출, 실패 격리, 출력 내부 TEMP 및 최종 보고/해시 |
| collect.json | Sysmon, TXT 교차 자료, 출력/메모리 정책, 필수 증거, 시나리오 상한의 공통 기본값 |
| collect-pc/dc | 공통 중복 없이 채널/원본 경로/VMware 제외 정책만 관리 |
| tools.json | 기존 내용 유지, JSON BOM 없음 규칙 적용 |
| Common | 프로파일 재귀 병합, 실제 등록 프로필, 컨텍스트 확장, 동시 실행 표식, 접근 오류 구분, 용량 제한 스트리밍 복사/해시, 공통 보고서 저장 |
| Precheck | Desktop 5.1 x64/관리자/실제 OS·역할, NTDS, 공유 쓰기·이동, 공간 미상 및 비메모리 기준, 도구 실행 없는 무결성 확인 |
| Log | 기존 스키마 유지, 기록 손실 추적, 해시 전 봉인으로 뒤늦은 로그 변경 방지 |
| 00_Case | system.json 생성/종료 갱신, 담당자/역할/프로파일/시간/도구/외부 메모리 미검증/필수 누락 |
| 10_Volatile | 기존 11 CSV 유지, HGFS Replace 대체 처리, netstat/tasklist/Get-Process TXT 추가 |
| 20_EventAutorun | 기존 gl/gli/epl 원형 export 재사용, DNS/DFSR 기능 존재 확인, 5.1 native stderr를 채널별 종료 코드로 보존 |
| 21_NtfsRegistry | 결과 저장 볼륨은 시스템 볼륨일 때도 제외. RawCopy/USN/하이브 로직 유지 |
| 22_Activity | PCA 실제 경로를 빌드보다 우선, 미존재/읽기 오류 구별 |
| 23_ScenarioArtifacts | 한정 원본/패턴/상한, 원본 메타데이터와 사본 SHA-256, 메일 저장소 원형 및 MOTW sidecar, 수집 파일 실행 없음 |
| 80_Report | 상태 집계/필수 누락/메모리 이유, 마지막 manifest 생성, 자신 제외, 실패 해시 행/재최종화 거부 |
| Test-Static/설정 | 구문/인코딩/JSON/PS7 AST/선택적 Desktop 5.1 카탈로그 검사 |
| Test-Core | 무해한 파일 및 모의 Windows 응답을 사용하는 48개 회귀 검증 |
| Verify-Evidence | 수집 라이브러리와 독립적으로 크기/SHA-256 및 누락/추가/변조 검사 |
| README/산출물/안내/테스트 문서 | 실제 명령, 설정 필요 경로, 산출물 계약, 상태/해시, VM 인수 절차 반영 |
| .gitignore | 개발용 임시 런타임/회귀 fixture가 증거와 함께 Git에 들어가지 않도록 제외 |

## 5. PC/DC 수집 비교

| 구분 | PC | DC |
| --- | --- | --- |
| 메모리 | VMware 별도 계획, WinPmem 기본 끔 | 동일 |
| 휘발성 | 11 CSV + 3 TXT | 동일, SMB/로그온 정보 중요 |
| 공통 EVTX | Security/System/Application/Sysmon/두 PowerShell 및 기존 4개 채널 | 동일 |
| 추가 EVTX | 없음 | Directory Service, DNS/DFSR 서비스 존재 시 해당 채널 |
| NTFS/레지스트리 | 기존 MFT/LogFile/USN/SDS/시스템·사용자 하이브 | 동일, 실제 도메인 프로필 포함 |
| 사용자 활동 | Prefetch/Amcache/SRUM/PCA/LNK/JumpList/브라우저/휴지통/MOTW | 동일 코드, 미존재/미지원 상태 허용 |
| 시나리오 | Thunderbird 후보 저장소, Downloads 지정 ZIP/EML/피해 표식, Rar$DI* Temp/marker, Documents\결산 | hMail 로그, 확인 필요 메일 저장소, Finance 실제 로컬 폴더, 확인 필요 덤프 staging |
| 결과/해시 | 지정 외부 공유/같은 산출물 규칙 | 동일 |

## 6. 최종 실행 명령

관리자 **Windows PowerShell 5.1 x64**에서 실행한다. 공유/도구 준비와 경로 확인은 [실행 안내서](실행안내서.md)를 따른다.

```powershell
.\Invoke-IRCollect.ps1 -Profile PC -CaseId 'SKY-IR-001' -Operator 'analyst01' `
    -OutputPath '\\vmware-host\Shared Folders\IR-Evidence'

.\Invoke-IRCollect.ps1 -Profile DC -CaseId 'SKY-IR-001' -Operator 'analyst01' `
    -OutputPath '\\vmware-host\Shared Folders\IR-Evidence'
```

`-Profile`은 자동 변수 충돌 방지를 위한 CollectionProfile 별칭이다. Default는 기존 Windows 11/WinPmem 경로, `-SkipMemory`는 명시적 옵션 제외이다. PC/DC 공유 실패 시 로컬 폴백은 없다.

## 7. 최종 수집 결과 구조

```text
<CaseId>_<실제HostName>_<UTC yyyyMMddTHHmmssZ>/
├── .ir-run-id
├── 00_case/system.json
├── 10_volatile/{기존 11 CSV, netstat.txt, tasklist.txt, get_process.txt}
├── 20_event_autorun/{evtx, autorun, users}
├── 21_ntfs_registry/{volumes, hives, users}
├── 22_activity/{system, users}
├── 23_scenario_artifacts/
│   ├── scenario_files.csv
│   ├── <target>/<user 또는 machine>/<원본 상대 경로>
│   └── _motw/<target>/<user 또는 machine>/<상대 경로>.Zone.Identifier
├── 30_memory/                         Default에서 실행한 경우만
└── 80_report/
    ├── collection_log.csv
    ├── acquisition.csv
    ├── summary.txt
    └── evidence_hashes.csv            마지막 생성, 자신 제외
```

실제 생성 파일은 존재/권한/성공 여부에 따른다. 해시는 모든 최종 파일 및 숨김 표식을 포함한다. 상세 열/인코딩/시간 계약은 [산출물 명세](output-structure.md)를 따른다.

## 8. 실제 수행한 테스트와 결과

개발 환경: macOS ARM64, 임시 portable PowerShell **7.4.6**, PSScriptAnalyzer **1.23.0**. 임시 도구/원본 비교 사본/fixture는 저장소 내부의 제외 디렉터리를 사용하고 작업 종료 시 제거한다. 실제 Windows 수집/외부 도구는 실행하지 않았다.

| 검증 | 결과 |
| --- | --- |
| 변경 전 구문 기준 | 기존 PowerShell 22개 파싱, JSON 유효 |
| 최종 Test-Static | PowerShell 25개 파싱, JSON 4개 유효, 소스 UTF-8 BOM/CRLF 및 JSON BOM 없음, 감지 가능한 PS7 전용 AST 없음 |
| PSScriptAnalyzer 호환성 | collector/상위 테스트 스크립트의 PS5.1 구문·명령 규칙 0건. Windows 17763 Desktop 5.1 대용 카탈로그이며 19045/20348 증명이 아님 |
| 일반 Error/Warning 분석 | 기존 기준 13건 → 변경 후 12건, 새 구현의 경고/오류 추가 없음. 기존 WTS 명칭/unused 변수/closure 매개변수 및 ShouldProcess 권고는 범위 외로 유지 |
| Test-Core | 48개 assertion PASS. 프로파일/역할 모의/함수 격리/경로/CSV/파일 복사/상한/MOTW/도구 해시 차단/로그 봉인/보고서/해시/변조 탐지 |
| 독립 호스트 검증기 | 회귀 fixture 결과 10개 및 보고서 결과 5개 파일의 크기/해시/누락·추가 검사 PASS. 의도적 변조는 실패함 |
| diff/계약 | 기존 휘발성 CSV 열 및 이벤트/NTFS/활동의 본래 수집 경로 유지 확인, git diff --check 통과 |
| 작업 경계 | target 저장소에서만 수정, 별도 커밋/원격 변경 없음 |

전체 호환성 분석을 기존 흔적 생성기까지 확장하면 Registry provider의 동적 `Set-ItemProperty -Type` 8건이 정적 카탈로그 경고로 나타난다. 기존 tests/artifacts는 호환성 명령 분석에서 제외했지만 구문/인코딩 검사에는 포함했다. 0건이라는 결과를 모든 파일/모든 분석 규칙 통과로 해석하지 않는다.

## 9. 수행하지 못한 테스트 및 이유

이 개발 세션에는 실제 Windows/VMware 시험 VM과 승인된 외부 도구 실행 환경이 없다. 따라서 Windows PowerShell 5.1 실행, 관리자/UAC·도메인 프로필·NTDS/DNS/DFSR, 실제 EVTX/SMB, RawCopy 잠긴 NTFS/하이브, ADS, HGFS create/move/긴 경로/4 GiB 초과/USN 희소 논리 크기, 읽기 전용 UNC 도구 실행을 확인하지 못했다. Windows 11 실제 회귀 및 Default WinPmem도 미수행이다. VMware 스냅샷/디스크 획득 완료는 확인하지 않는다.

## 10. Windows VM에서 직접 수행할 검증

[tests/acceptance.md](../tests/acceptance.md)에 두 VM의 준비, 정상 수집과 예외 20여 조건의 합격 기준을 기록했다.

1. 정상 시험 VM에서 시간/OS/역할/도구 해시/읽기 전용 코드 공유와 쓰기 결과 공유를 확인한다.
2. 실제 5.1에서 Test-Static/Test-Core를 실행하고 PC/DC를 각각 한 번의 메인 명령으로 수집한다.
3. 11 CSV/EVTX/NTFS/하이브/메일/MOTW/결산·Finance의 무해한 파일과 상태를 확인한다. 알려진 누락도 실제 파일 목록과 대조한다.
4. 일반 권한/역할 불일치/공유 권한/공간/도구 불일치/미존재/잠김/상한/일부 실패 후 계속/덮어쓰기 거부를 시험한다.
5. 호스트에서 Verify-Evidence와 manifest 자체 SHA-256을 별도 보관하고 공유를 해제한다. 큰 파일 및 실제 RawCopy UNC 직접 출력을 별도 확인한다.

## 11. 프로젝트에서 추가로 확인할 사항

- Thunderbird의 실제 profiles.ini/prefs.js 리디렉션, Mail/ImapMail 저장 위치와 오프라인 본문 동기화 여부.
- hMailServer Data 및 덤프/ZIP staging의 실제 로컬 경로. 빈 경로를 추정하여 채우지 않았다.
- 리디렉션된 Documents/Downloads/Temp 및 다른 피해/랜섬노트 폴더, 실제 Finance 공유 소유 호스트/경로와 파일 범위.
- SSOT EMP-014와 운영 Administrator의 관계, 시나리오 ZIP의 2025년 이름을 실제 자료와 대조.
- 외부 VMware 증거 파일/의존 체인, 중앙 Wazuh 원본 및 별도 DB/API/클라우드 로그의 획득 책임/시각/완전성.

## 12. 남은 제한과 보완사항

- 실제 Windows VM 통합 검증이 배포 전 남아 있다. 명령 카탈로그 검사만으로 OS/드라이버/도구/공유 동작을 확정하지 않는다.
- 공간 미상 HGFS는 경고 후 진행한다. 1 GiB는 최소치이며 USN의 논리 크기와 기타 증거를 모두 수용할 용량을 별도로 계산해야 한다.
- 상한은 대상/사용자 단위이고 MOTW는 별도 1 MiB/파일 상한이다. 초과·잠김·미설정 파일은 다른 디스크/메일 증거에서 보완해야 한다.
- 원본이 라이브라서 시각/크기/내용이 바뀔 수 있다. 사본 SHA-256만 기록하며 원본 동일성을 보증하지 않는다. 재분석 지점은 제외하지만 획득 중 악의적 파일 교체를 원자적으로 봉쇄하는 포렌식 이미저는 아니다.
- 필수 증거 판정은 항목과 확보 파일 유무를 요약한다. 특정 메일/첨부/변조 파일의 완전성이나 침해 여부는 후속 분석에서 판단한다.
- manifest 자신은 해시하지 않으므로 신뢰할 수 있는 별도 해시/인수 기록을 보관해야 한다. 인증 서명 기능은 추가하지 않았다.
- 긴 경로는 기존 확장 경로 API를 재사용/보완했지만 외부 도구와 호스트 검증기의 5.1 경로 제한은 VM 시험이 필요하다.
- 기존 WinPmem 라이선스 TBD/드라이버 제약과 기존 정적 경고는 남아 있다. PC/DC는 실행하지 않으며 보안 기능을 자동 완화하지 않는다.

## 13. Git diff 및 변경 요약

작업 시작은 깨끗한 `main`, HEAD `af6dedeceeb93f4ae6cea8a2e406c75684f23d58`였다. origin은 요청서 upstream과 다른 `fkrdud1125/windows-ir-collector`이며 읽기 전용 원격 조회 시 origin과 protruser/main이 같은 HEAD였다. pull/merge/rebase는 하지 않았다.

최종 변경은 수정 18개/신규 9개, 총 27개 파일이다. 대부분의 신규 코드는 비어 있던 실행/사건/보고서와 새 시나리오 모듈/검증/문서에 집중했다. 기존 10/20/21/22는 저장 매체·조건 분기만 보완했고 Tools/30 및 기존 시험 생성기는 유지했다. 변경 내용은 커밋하지 않은 작업 트리에 남겨 두었다. 검토 명령은 다음과 같다.

```text
git status --short
git diff --stat
git diff --check
git diff -- Invoke-IRCollect.ps1 lib config modules docs tests README.md .gitignore
```

신규 파일은 git diff에 자동 포함되지 않으므로 위 신규 목록도 함께 검토한다. 임시 검증 런타임·모의 증거를 최종 변경 목록에 포함하지 않았다.
