# SkyLogis Windows VM 인수 검증

## 현재 검증 상태

2026-12-07 KST: macOS ARM64 / PowerShell 7.4.6에서 정적 구문 및 무해한 모의 회귀 검증을 수행했다. **Windows 10 19045 / Server 2022 20348 / Windows 11 22631·26100에서 실제 수집은 수행하지 않았다.** 아래는 실행해야 할 절차와 합격 기준이며 합격 결과가 아니다. 외부 도구 실행/라이브 증거는 macOS 시험에 포함하지 않았다.

## 공통 준비

1. 정상 상태의 격리된 시험 VM을 사용한다. PC는 SKY-PC01(19045), DC는 AD DS/DNS가 구성된 SKY-DC01(20348)이어야 한다. 빌드/역할/시간/타임존/VMware Tools 버전을 기록한다.
2. 일반 Run.cmd 경로에서 VMware 스냅샷 없이 라이브 RAM을 수집하는지 시험한다. 별도 VMware/디스크 증거가 있으면 독립적으로 보존하고 호스트에서 해시한다.
3. 수집기 읽기 전용 공유와 결과 쓰기 공유를 분리한다. 결과 경로에 한글/공백을 포함하고 호스트 여유 공간과 대용량 파일 지원을 확인한다. 관리자 창에서 UNC를 직접 확인한다. 호스트에서 tools/Get-Tools.ps1과 tools/Get-Tools.ps1 -VerifyOnly를 이름 필터 없이 실행해 고정된 WinPmem과 RawCopy 도구 역할 전체를 준비·검증한다. Run.cmd의 결과 공유 이름은 IR-Windows-Evidence다.
4. 메일/사용자 폴더의 실제 리디렉션은 확인한 경로만 설정한다. 공격 파일의 위치나 이름을 미리 입력하지 않는다.
5. `Test-Static.ps1`, `Test-Core.ps1`, `Test-RequiredEvidence.ps1`, `Test-SystemScope.ps1`, `Test-RunStatus.ps1`을 **Windows PowerShell 5.1**에서도 실행한다. 쓰기 가능한 시험용 수집기 사본에서만 Test-Core를 실행한다(tests/.work 사용). 실제 수집은 읽기 전용 사본으로 실행한다.
6. PC/Finance의 시험 자료는 운영 증거와 분리한 정상 문서·일반 텍스트로 준비한다. 파일 이름과 확장자를 임의로 정하며 공격 코드·암호화·실제 자료 전송은 실행하지 않는다. 시험 생성·정리는 격리된 시험 사본에서만 한다.

## 업무 PC: Windows 10 22H2

```powershell
& "$repo\Run.cmd" -CaseId 'LAB-PC-001'
$LASTEXITCODE
```

| 확인 | 합격 기준 |
| --- | --- |
| 사전 점검/출력 | Desktop 5.1 x64·관리자·ProductType=1 확인. 결과는 지정 공유에만 생성. 읽기 전용 수집기에서 정상 시작 |
| 라이브 RAM | 사건 메타데이터 직후 FR-03 실행. 공유 30_memory/memory.raw, Completed=true, physical_memory_image=COLLECTED, 최종 SHA-256 호스트 대조 성공 |
| 휘발성 | 기존 11개 CSV 열/순서 유지. SMB 0건은 EMPTY 허용, 권한/조회 오류는 별도 기록. netstat.txt/tasklist.txt/get_process.txt 생성 |
| 이벤트 | Security/System/Application/Sysmon/두 PowerShell 및 기존 채널을 전체 EVTX로 확보. Get-WinEvent -Path로 읽을 수 있음. 빈 export는 파일/EMPTY 기록으로 확인 |
| NTFS | 승인 RawCopy가 C:의 MFT/LogFile/USN J·Max/SDS를 직접 UNC에 확보. 각 실패 사유 확인. 결과 볼륨은 대상에서 제외 |
| 레지스트리 | 시스템 5개 하이브 및 실제 로컬/도메인 사용자 NTUSER/UsrClass와 존재하는 로그 확보. 잠금/RegSave 대체는 로그에서 구별 |
| 활동 | Prefetch/Amcache/SRUM/LNK/JumpList/브라우저/휴지통/MOTW가 존재 여부에 맞는 상태. PCA는 폴더 존재 기준 |
| 시스템 파일 | Thunderbird·Downloads·Temp·Documents의 임의 이름 파일을 상한 내 복사. 다른 확장자·빈 파일도 포함. 특정 피해 하위 폴더를 요구하지 않음 |
| MOTW | 시험 파일의 Zone.Identifier 원문이 _motw의 별도 파일에 있음. ADS 없는 파일은 ABSENT, 거부는 FAILED |
| 보고/무결성 | 사건/담당자/OS/시간/프로파일 정확. 메모리 및 다른 필수 결과 확인. 호스트 Verify-Evidence 통과 |

Thunderbird 실제 저장소를 앱에서 확인하고 profiles.ini와 prefs.js를 대조한다. IMAP 원격 본문이 동기화되지 않았다면 전체 메일 확보로 판정하지 않는다. 리디렉션된 프로필과 표준 외부 위치는 별도 Target 설정 후 시험한다.

## DC: Windows Server 2022

```powershell
& "$repo\Run.cmd" -CaseId 'LAB-DC-001'
$LASTEXITCODE
```

PC 공통 항목 외에 다음을 확인한다.

| 확인 | 합격 기준 |
| --- | --- |
| 실제 DC 역할 | ProductType=2, DomainRole=4/5, NTDS 존재. 멤버 서버는 DC로 통과하지 않음 |
| 이벤트 | Directory Service 전체 EVTX, DNS 서비스 존재 시 DNS Server, DFSR 존재 시 DFS Replication. 서비스 없음은 UNSUPPORTED 후 계속 |
| SMB/사용자 | 세션/공유/열린 파일이 정상 조회됨. 도메인 사용자 SID/실제 프로필 경로를 확인, 기본 C:\Users 밖의 등록 프로필도 포함 |
| hMailServer | 문서의 Logs 및 운영 확인한 Data의 무해한 메일 원문을 사본/메타데이터/해시로 확보 |
| Finance | Get-SmbShare Finance의 실제 로컬 Path 아래 임의 이름의 정상 문서 사본·원본 경로·해시 비교. 원본 변경 없음 |
| 미지원 자료 | Prefetch 미생성/브라우저 미설치/PCA 미존재가 전체 중단을 일으키지 않음 |
| 메모리/해시 | PC와 동일한 라이브 RAM 판정 기준 적용. Directory Service 등 시스템 필수 결과와 호스트 독립 검증 확인 |

### PC/DC 라이브 RAM 인수 기록

각 VM의 실제 Run.cmd 실행에서 아래 항목을 확인하고 결과와 로그 경로를 별도로 기록한다. 두 VM의 실제 시험은 미실행이다.

1. 사건 메타데이터 파일이 먼저 생성되고 FR-03이 다른 수집 모듈보다 먼저 실행되었는지 로그 시각을 대조한다.
2. 결과 공유에서 30_memory/memory.raw와 memory_meta.json을 확인한다. WinPmem 자식 TEMP/TMP의 로컬 Windows Temp 사용은 드라이버 임시 파일에 한정하고, 실제 이미지 출력이 지정 공유에 있는지 확인한다.
3. memory_meta.json의 Completed=true, system.json의 MemoryAcquisition.Completed=true와 RequiredEvidence의 physical_memory_image=COLLECTED를 확인한다. 도구 완료 여부와 보고된 메모리 주소 구간에 대응하는 파일 길이를 확인한다.
4. evidence_hashes.csv에서 30_memory/memory.raw의 SHA-256을 찾고 호스트에서 Verify-Evidence로 실제 사본 바이트를 대조한다. Run.cmd의 종료 코드와 호스트 검증 결과를 함께 기록한다.
5. 별도 격리 시험에서 WinPmem 도구 누락 또는 불완전 이미지가 전체 상태에 반영되는지 확인한다. 두 경우 모두 다른 실질 증거가 있으면 PARTIAL/2이고, 실질 증거가 없으면 FAILED/1이다. 드라이버가 보안 정책에 의해 차단되면 정책을 유지하고 실패 사유를 기록한다.

## 예외 및 저장 매체 검증

격리 시험 사본/공유만 사용한다. 정상 증거를 변조하거나 시스템 정책을 바꾸지 않는다.

| 조건 | 기대 결과 |
| --- | --- |
| 일반 사용자 / x86 / pwsh | 수집 전 Stop, 결과 폴더 없음(출력 점검 임시 probe는 정리) |
| -Profile Typo | ValidateSet 오류, 수집 시작 안 함 |
| PC에 DC / DC에 PC | 실제 역할 불일치 Stop |
| 공유 해제/없는 경로/읽기 전용 | 명확한 Stop, 시스템 디스크 폴백 없음 |
| 출력=수집기 폴더 | Stop, 읽기 전용 코드 영역에 결과 없음 |
| PC/DC에 C:\결과 또는 로컬 드라이브 | 외부 네트워크 매체 필요 오류 |
| 관리자에게 안 보이는 매핑 | Stop. 관리자 창에서 보이는 UNC로 재시도 |
| 알려진 여유 공간 < MinimumFreeBytes | Stop. 공유 여유 공간을 줄이는 대신 시험용 설정에서 최소치를 실제보다 높여 안전하게 검증 |
| 여유 공간 조회 불가(HGFS) 또는 RAM + 2 GiB 미만 | 공유 최소치 점검에서 중단되는 경우를 제외하면 메모리 생략과 사유 기록 후 비메모리 수집 계속. 다른 실질 증거가 있으면 PARTIAL/2. 호스트에서 실제 용량 직접 확인 |
| WinPmem 누락·해시 불일치·드라이버 차단·불완전 이미지 | 다른 수집 계속. physical_memory_image 미충족. 다른 실질 증거가 있으면 PARTIAL/2. 보안 설정 유지 |
| RawCopy 없음/해시 불일치 | 실행 거부/경고, 관련 항목 실패, 다른 항목 계속. 시험용 도구 사본만 사용 |
| 채널 없음/비활성 | ABSENT 또는 명확한 사유 기록, 나머지 EVTX 계속. 운영 감사 정책을 변경하지 말고 모의/정상 미존재 채널로 시험 |
| 원본 폴더/파일 없음 | ABSENT/EMPTY 또는 미설정 UNSUPPORTED. 접근 거부는 FAILED/PARTIAL과 AccessDenied |
| 파일 잠김 | 21/22 기존 RawCopy/RegSave 예외 경로 확인. 23은 상한 보장을 위해 RawCopy 우회 없이 실패 기록 |
| 파일 수/깊이/용량 상한 | 한도 내 확보, 초과/탐색 생략 명시, PARTIAL/FAILED 표시 |
| junction/symlink | 설정 폴더 탐색 시 제외/오류, 출력 재분석 지점은 해시 최종화 거부 |
| 중복/동시 실행 | 같은 사건·호스트·초 경로를 재사용하지 않고 중단, 기존 파일 변경 없음 |
| 일부 항목 예외 | 실패 로그 후 다음 항목/모듈 실행, 필수 누락 표시 |
| 결과 해시 검증 | 정상 사본 PASS. 별도 시험 복제본에서 파일 한 바이트 변경/추가/삭제 시 verifier 실패 |
| 대용량/UNC 외부 도구 | 4 GiB 초과 무해한 파일과 실제 USN 논리 크기를 직접 출력할 수 있음. FAT32/용량/공유 제한 실패를 성공으로 간주하지 않음 |
| 수집기 디렉터리 읽기 전용 | 전체 실행 완료. 출력 runtime 정리됨, 코드 폴더에 도구 임시파일 없음 |

RawCopy 실행 직후 원래 파일명과 정규화된 결과명, USN/SDS ADS 추출 잔여 파일 및 acquisition 기록을 점검한다. 모의 검증만으로 UNC 직접 쓰기와 sparse journal 크기를 보증하지 않는다. 호스트의 manifest 검증 후 공유를 해제한다. 최종 결과와 manifest 별도 해시를 인수 기록에 보존하며 분석은 복제본으로 수행한다.

Windows 11 회귀는 22631/26100 VM에서도 같은 Default/PC 절차를 수행한다. Default WinPmem 검증은 별도 승인된 시험 환경에서만 수행하며 이번 프로젝트 인수 조건과 분리한다.

## 6193b21 후속 보완: 실행·증거 조건의 집중 시험

**아래 모든 VM 항목은 미실행**이다. macOS PS7 모의 시험의 PASS를 이 표에 전사하지 않는다. Windows 10 22H2/19045와 Server 2022/20348 각각에서 결과를 별도로 기록한다. 표의 빈 결과는 미수행이며, 미지원/차단은 원인과 수동 보완 방법을 남긴다.

| ID | 조건과 실제 확인 방법 | 합격 기준 | PC 결과 | DC 결과 |
| --- | --- | --- | --- | --- |
| V-01 | UNC의 읽기 전용 수집기와 별도 쓰기 UNC. 아래 프로세스 명령으로 실행 | 관리자 Desktop 5.1 x64, 원본 수집기/시스템 디스크 폴백 없음. 실제 시작 경로/Tools 버전/공유 종류 기록 | 미실행 | 미실행 |
| V-02 | RawCopy 실행 파일 경로도 UNC인지 확인. 실제 C: MFT 및 USN을 수집 | tools.json 승인 해시 일치, UNC exe 시작 및 UNC 직접 출력 모두 성공. exit=0만으로 통과시키지 않음 | 미실행 | 미실행 |
| V-03 | EVTX를 최종 UNC에서 Get-WinEvent로 열기 | 전체 export 파일이 읽힘. 실제 로그 있음/빈 로그/없는 채널을 구분, 비활성 정책 변경 없음 | 미실행 | 미실행 |
| V-04 | ADS 보유 무해한 파일과 ADS 없는 파일을 설정 폴더에서 복사 | 원본 ADS와 `_motw` 바이트 일치, sidecar/acquisition 연결. ADS 정상 미존재만으로 실패하지 않음 | 미실행 | 미실행 |
| V-05 | 기존 USN의 논리 크기를 조회한 뒤 공유 수집 | `$J/$Max`가 따로 확보되고 RawCopy /AllAttr 잔여물/크기 확인. 4 GiB 초과 미시험이면 해당 하위 시험은 미실행 유지 | 미실행 | 미실행 |
| V-06 | 260자 초과 원본·출력 경로 및 한글/공백. 복제 시험 VM의 무해한 파일만 사용 | 복사·manifest·필수 판정·호스트 verifier까지 전 과정 검증. 예외/잘림을 성공으로 기록하지 않음 | 미실행 | 미실행 |
| V-07 | 알려진 여유 공간 부족, HGFS 여유 공간 미조회, 실행 중 공유 출력 오류를 각각 시험 | 부족은 사전 Stop/1, 미조회는 경고와 호스트 확인, 수집 중 오류는 PARTIAL/2 또는 FAILED/1. 로컬 폴백 없음 | 미실행 | 미실행 |
| V-08 | 공격 없는 정상 VM, 사용자별 임의 이름·다른 확장자·빈 파일 및 미사용 메일 프로필 | 설정 범위의 사본/원본 연결 보존. 공격 결과물이나 특정 실행 파일 Prefetch 미존재만으로 PARTIAL이 되지 않음 | 미실행 | 미실행 |
| V-09 | C: 성공·추가 시험 볼륨 실패, 사용자 A 성공·B 주 하이브 없음 | 원본별 결과 분리. 성공한 다른 볼륨/사용자가 누락을 가리지 않음 | 미실행 | 미실행 |
| V-10 | 선택적 정상 미존재 / 필수 MISSING / 모듈 FAILED / 최종화 실패 | 아래 상태/코드 표와 일치. PC/DC에서 메모리 필수 누락은 전체 상태에 반영. 해시 이후 기존 파일 수정 없음 | 미실행 | 미실행 |

### 실행 상태와 종료 코드 확보

부모 관리자 5.1 창에서 별도 64비트 powershell.exe 프로세스를 사용한다. `$repo`, `$out`은 공통 준비에서 확인한 실제 UNC다. 출력 공유를 채우기 전에 용량을 확보한다.

```powershell
$ps51 = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
& $ps51 -NoLogo -NoProfile -File "$repo\Invoke-IRCollect.ps1" `
    -Profile PC -CaseId 'LAB-PC-STATUS-001' -Operator 'tester' -OutputPath $out
$runExitCode = $LASTEXITCODE
$runExitCode
# DC VM은 -Profile DC 및 별도 CaseId 사용
```

콘솔 `OverallStatus`, `$runExitCode`, 실제 결과 루트를 인수 기록에 남긴다. 별도 화면 기록은 수집기가 해시한 파일 안에 추가하지 않는다.

| 상황 | 전체 상태/코드 |
| --- | --- |
| 실질 증거 확보, 필수 조건 모두 COLLECTED, 수집 FAILED/PARTIAL 없음 | COMPLETE / 0 |
| 일부 실질 증거 확보 + 모듈 실패/부분 수집/필수 MISSING 또는 REVIEW | PARTIAL / 2 |
| 실질 증거 없음(보고서만 있음), 사전 점검·최종화·해시 오류 | FAILED / 1 |
| 선택 Prefetch/PCA/브라우저 등의 정상 ABSENT/UNSUPPORTED만 있음 | 이 사유만으로 상태 하락 없음 |

PC/DC의 누락된 메모리나 Completed=false는 필수 증거 누락으로 처리한다. Windows Server의 Prefetch 미존재를 재현하기 위해 SysMain/정책을 켜지 않는다. 선택 항목이라도 실제 접근/복사 오류 FAILED/PARTIAL은 정상 미존재와 구별한다. 공격 전 정상 VM도 시스템 필수 자료를 정상 확보하면 COMPLETE가 가능하다. 필수 하이브 등 실제 시스템 자료 누락은 원본별로 확인하며, 통과를 위해 앱·공격 코드를 실행하거나 흔적을 생성하지 않는다.

### RawCopy UNC 실행과 직접 출력 (V-02)

1. 호스트의 실행 공유를 읽기 전용으로 제공하고 승인된 `tools\bin\RawCopy...exe`도 그 공유에 둔다. **게스트로 exe를 복사하지 않는다.** 관리자 창에서 실제 UNC 파일의 SHA-256과 tools.json을 대조한다.
2. 전체 실행의 `system.json` Tools/ToolPrechecks 및 acquisition.Method=RawCopy를 확인한다. FileCopy 대체 성공을 RawCopy 통과로 보지 않는다. 실행 중 프로세스의 실제 ExecutablePath/CommandLine을 별도 관리자 창에서 읽을 수 있다.

```powershell
Get-CimInstance Win32_Process -Filter "Name LIKE 'RawCopy%'" |
    Select-Object ProcessId,ExecutablePath,CommandLine
```

3. 짧은 실행으로 포착하지 못했다면 그것을 PASS로 적지 않는다. 이미 구성된 프로세스 이벤트 또는 큰 USN 복사 중 재확인한다. 원본 코드/도구 작업 디렉터리의 변경이 없고 `80_report\runtime`이 정리됐는지 확인한다.
4. 실제 RawCopy의 `/OutputPath`가 결과 UNC 하위인지, 원래 파일명에서 MFT.bin 등의 정규화까지 성공했는지 확인한다. ADS는 `/AllAttr:1`으로 `$J`, `$Max`, `$SDS`가 별도로 남는지 확인한다. exit=0이더라도 기대 파일·크기·acquisition이 없으면 실패다.
5. HGFS가 UNC 실행 또는 직접 쓰기를 지원하지 않으면 플랫폼/버전·오류를 기록하고 해당 조합은 미통과로 둔다. 로컬 임시 출력으로 우회한 결과를 이 시험의 통과로 표시하지 않는다. 다른 승인된 네트워크 공유로 재시험한 경우 별도 결과로 기록한다.

### EVTX 공유폴더 출력 (V-03)

전체 실행에서 `20_event_autorun\evtx`의 실제 파일명을 먼저 확인한다. Security/System/Application, Sysmon, 양 PowerShell, DC의 Directory Service 및 존재하는 DNS/DFSR 각각에서 export 로그와 사본을 대조한다.

```powershell
Get-ChildItem -LiteralPath "$root\20_event_autorun\evtx" -File | Select-Object Name,Length
Get-WinEvent -Path "$root\20_event_autorun\evtx\System.evtx" -MaxEvents 1
```

빈 로그는 파일을 읽을 수 있는지와 EMPTY 기록을 별도로 확인한다. 위 MaxEvents 명령의 '이벤트 없음'만으로 손상 판정을 내리지 않는다. 라이브 로그는 계속 변하므로 읽은 이벤트 수가 뒤의 원본 조회와 완전히 같은지는 보증하지 않는다. 공유 export 오류는 다른 채널을 중단하지 않되 전체 상태에 반영돼야 한다.

### MOTW, 긴 경로 및 대용량 (V-04~06)

- 격리 VM의 무해한 시험 파일을 사용한다. 원본 ADS는 `Get-Content -LiteralPath '<시험 파일>' -Stream Zone.Identifier -Raw`로 읽고, `_motw` 사본과 **바이트/해시**를 대조한다. HGFS ADS 지원 대신 일반 sidecar로 보존되는지 확인한다. ADS 없음과 읽기 거부를 별개로 시험하고 정상 미존재는 전체 실패 사유가 아니며 읽기 거부는 오류로 남아야 한다.
- 대용량 수집 전 `fsutil usn queryjournal C:`를 읽기 전용으로 실행해 USN 상태/범위를 기록한다. 이는 원본 `$J` 전체 스트림 길이와 같은 값이라고 단정할 수 없다. RawCopy의 논리 출력 길이, 호스트 파일 길이, acquisition, 최종 해시 크기를 대조한다. 출력이 sparse로 유지되지 않을 수 있으므로 VM 디스크의 '실제 사용량'만큼만 공간을 예약하지 않는다.
- **저널 크기를 늘리거나 저널을 재생성하지 않는다.** 이미 4 GiB를 초과하는 시험 저널이 없으면 해당 큰 USN 시험은 미실행으로 남긴다. 별도의 무해한 4 GiB 초과 파일 쓰기 성공은 매체 제한의 증거일 뿐, RawCopy USN 처리의 증거가 아니다.
- 긴 경로는 시험 사본에서만 만든 한정 원본 Target과 긴 출력 UNC 각각으로 시험한다. 파일당/깊이 상한 내에 두고 출력 경로 전체 길이를 기록한다. PS5.1의 cmdlet/공유/도구별 제약으로 실패할 수 있으므로 최종 호스트 Verify-Evidence까지 확인해야 한다. 실패 시 짧은 새 출력 경로로 재수집하고 실패 결과도 보존한다. 정책·레지스트리를 바꿔 시험을 통과시키지 않는다.

### 여유 공간과 공유 오류 (V-07)

호스트의 실제 여유 공간을 소모해 시험하지 않는다. 수집기 **시험용 설정 사본**에서 MinimumFreeBytes를 알려진 실제 공간보다 크게 지정하면 사전 Stop/1을 안전하게 확인할 수 있다. 이 시험은 '공간 사전 점검'이며 실제 파일 시스템 disk-full 시험을 했다고 기록하지 않는다.

HGFS가 여유 공간을 반환하지 않으면 precheck_free_space 경고와 호스트에서 확인한 실제 여유 공간을 남긴다. 미조회로 메모리가 생략되면 필수 조건 미충족을 표시한다. 나머지 수집과 실행 중 쓰기 오류의 상태를 별도로 확인한다. 실행 중 오류는 별도의 제한된 시험 공유/쿼터 또는 호스트에서 준비한 실패 공유로만 시험하며 정상 증거 공유를 끊지 않는다. 최종 보고서/로그/manifest 저장까지 실패하면 FAILED/1일 수 있으며 manifest 없음도 실패 증거로 보존한다.

### 필수 조건 및 해시 최종화 확인 (V-08~10)

- `system.json.RequiredEvidence`의 Requirement/Target/SourcePath/OutputFiles/Required를 비교한다. COLLECTED는 시스템 자료 조건 충족이며 침해 판정이 아니다. 메일 설정만으로 원격 메일 전체 확보를 주장하지 않는다.
- 사용자별 주 하이브의 실제 사본/원본 경로를 대조한다. 다른 사용자의 성공이나 LOG1 사본으로 주 하이브 누락을 가리지 않아야 한다.
- 해시 실패는 macOS에서 실제 파일 잠금으로 모의 검증했다. Windows에서 재시험할 때는 별도 시험 결과만 사용한다. 최종 해시 후 JSON/summary/log를 고쳐 FAILED를 써넣지 않는다. 파일 안의 CollectionStatus는 **해시 직전 수집 상태**, 콘솔/종료 코드와 manifest/독립 verifier가 최종화 성공의 근거다.
- 인수 시 콘솔 종료 코드, 필수 조건 결과, FAILED 해시 행 여부, 독립 Verify-Evidence, 별도 보존한 manifest 해시를 함께 확인한다. PARTIAL/2도 파일 무결성 검증이 PASS일 수 있으므로 verifier PASS를 전체 COMPLETE와 혼동하지 않는다.

## 시스템 기준 수집 회귀 (V-08 보완)

아래 실제 Windows 시험은 모두 미실행이다. macOS Test-SystemScope의 파일 복사/해시 시험과 구분한다.

1. 격리 PC의 설정된 Downloads/Temp/Documents와 DC의 Finance에 임의 이름의 텍스트·일반 ZIP·7z 이름·확장자 없는 파일·0바이트 파일을 준비한다. 이름/확장자가 알려진 공격과 같을 필요가 없다. 다른 폴더를 전 볼륨에서 찾아 복사하는 시험이 아니다.
2. 가능한 경우 두 사용자 폴더에 같은 이름·서로 다른 내용의 파일을 두고 실제 사용자별 경로를 기록한다. 수집 후 scenario_files.csv와 acquisition.csv에서 원본·사용자 출력 경로·사본 SHA-256을 대조한다.
3. 메일을 사용하지 않는 프로필의 Thunderbird 폴더 미존재/빈 폴더 및 MOTW 없는 파일은 정상 미존재로 기록해야 한다. 실제 접근 거부·잠금·크기/개수/깊이 상한은 FAILED/PARTIAL로 보여야 한다.
4. 감사 설정을 변경하지 않고 Sysmon·PowerShell 등 설정 채널의 전체 보존분을 EVTX로 확보했는지 확인한다. 특정 이름·ID·기간만 필터링한 결과로 대체하지 않는다. 기록되지 않았거나 이미 회전된 과거 이벤트까지 확보한 것으로 기록하지 않는다.
5. 프로세스 종료 코드, 시스템 필수 결과, 최종 manifest와 독립 Verify-Evidence를 함께 기록한다. 공격 흔적 부재만으로 전체 상태가 낮아지지 않아야 한다. 선택 대상이라도 실제 수집 오류가 있으면 PARTIAL/FAILED를 유지한다.
6. 시험 후 직접 만든 무해한 파일만 정리한다. 최종화된 수집 결과는 수정하지 않는다.


## 1.2.1 DC 재시험 — 미실행

운영자 LAB-DC-002에서 보고된 빈 MAC의 ARP PARTIAL, 모듈23 MOTW 경로 오류, free_space [ulong] 경고에 대한 수정본 시험이다. 기존 증거를 보존하고 새 CaseId로 실행한다.

1. 공유 코드가 1.2.1-skylogis인지 확인한다. 호스트 개발 사본에서 Test-VMRegression도 실행한다.
2. GetDiskFreeSpaceEx가 반환한 용량과 호스트 여유 공간을 대조한다. 타입 해석 오류가 없어야 한다. HGFS의 unknown 반환은 별도 경고·수동 확인으로 구분한다.
3. arp.csv의 빈 MAC을 원본 Get-NetNeighbor의 LinkLayerAddress/State와 대조한다. 원본 속성이 있지만 비어 있는 경우 NotApplicable로 보존하며, 조회 오류·속성 누락은 숨기지 않는다.
4. 무해한 ADS 보유/미보유 파일과 기존 hMail/Finance를 확인한다. 본체와 MOTW 상태를 구분하고 sidecar 원문 바이트·해시, 1MiB 상한, 접근 거부를 검증한다. 실제 접근 거부를 재현하지 못하면 미실행으로 남긴다.
5. 최종 상태/종료 코드와 필수 증거 판정, 호스트 Verify-Evidence를 확인한다. 이 수정본에 대한 실제 DC 결과는 아직 기록하지 않았다.


### 1.2.2 PC 재시험 — 대기

운영자 LAB-PC-001(1.2.1)은 PARTIAL/2였고 Thunderbird 57개 이후 MOTW 폴더 생성 오류로 대상 수집이 중단됐다. 제공 ZIP의 해시 대상 531개는 전부 일치했다. 이는 수정본 통과 결과가 아니다.

수정본은 LAB-PC-002 등 새 CaseId로 PC 전체 수집을 실행한다. Thunderbird 깊은 storage 경로 뒤쪽 파일까지 scenario_files.csv에 원본 경로와 상태가 남는지 확인한다. 긴 상대 경로의 MOTW 출력은 `_motw/<대상>/<사용자>/_long/<경로 SHA256>.Zone.Identifier`이고 CSV에서 원본을 추적한다. 실제 ADS가 존재하는 무해한 시험 파일도 별도로 확인한다. 오류 주입 시 한 파일의 MOTW 실패가 PARTIAL로 기록되고 다음 파일이 계속 수집되어야 한다. 최종 evidence_hashes.csv와 ZIP 바이트를 다시 검증한다.

미로드 localadmin 하이브의 실시간 값 조회 및 Documents reparse point 건너뛰기는 이번 수정 범위가 아니며 PARTIAL로 계속 표시될 수 있다. 오프라인 하이브 사본 확보와 실시간 값 조회 완료는 구분한다. 재분석 지점을 따라가거나 원본 하이브를 reg load하지 않는다.

macOS PS7.4.6: 144개 회귀 assertion, 29개 소스 구문/인코딩 및 기존 ADS/ARP/UInt64 fixture 검증 통과. Windows 5.1/HGFS/실제 깊은 경로·ADS 재시험은 미실행이다.
