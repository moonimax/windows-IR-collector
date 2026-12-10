# 모듈 단독 시험 절차

수집 모듈 하나를 메인(Invoke-IRCollect.ps1) 없이 시험하는 방법입니다. **시험용 흔적은 VM에서만 만듭니다.**

## 1. 관리자 64비트 PowerShell 열기

1. 시작 메뉴에서 `Windows PowerShell`을 찾습니다.
2. **`Windows PowerShell (x86)`이 아닌** `Windows PowerShell`을 마우스 오른쪽 단추로 눌러 **[관리자 권한으로 실행]**을 선택합니다.
   - (x86) 창에서는 `HKLM\SOFTWARE` 쓰기가 `WOW6432Node`로, `System32`가 `SysWOW64`로 리디렉션되어 흔적과 수집 결과가 엉뚱한 곳을 가리킵니다.
   - 또는 실행 창(Win+R)에 `C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe`를 입력하고 Ctrl+Shift+Enter로 실행합니다.
3. 창이 맞는지 확인합니다. 둘 다 `True`여야 합니다.

```powershell
[Environment]::Is64BitProcess
([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
```

## 2. 실행 정책(이 창에만 적용)

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
```

`-Scope Process`는 이 창을 닫으면 원래대로 돌아갑니다. 시스템 설정은 바꾸지 않습니다.

## 3. 시험용 흔적 만들기(VM 전용)

```powershell
$repo = 'C:\...\windows-ir-collector'                      # 저장소 경로로 바꾸기
& "$repo\tests\New-TestArtifacts.ps1" -Module 20_EventAutorun   # 모듈 폴더 이름. 생략하면 전체
```

64비트·관리자 창이 아니면 이유를 출력하고 아무것도 바꾸지 않고 끝납니다. 확인할 값은 `tests\artifacts\<모듈>\New.ps1`의 각 영역 주석에 있습니다.

## 4. lib 불러오기와 컨텍스트 만들기

```powershell
foreach ($m in 'Log', 'Tools', 'Common', 'Precheck') { Import-Module "$repo\lib\$m.psm1" -Force -DisableNameChecking }

$out = 'D:\ir_test'                                          # 결과를 저장할 폴더
New-Item -ItemType Directory -Path $out -Force | Out-Null    # OutputPath 폴더는 미리 만들어야 함(없으면 New-IRContext가 오류)
$ctx = New-IRContext -OutputPath $out -CaseId 'TEST01' -RepoRoot $repo
$ctx.OutputRoot                                              # 결과 루트: <CaseId>_<PC명>_<시각>
```

- lib는 반드시 `Log → Tools → Common → Precheck` 순서로 불러옵니다.
- RawCopy를 쓰는 항목을 시험하려면 먼저 `& "$repo\tools\Get-Tools.ps1"`으로 `tools\bin`에 도구를 받아 둡니다.

## 5. 모듈 실행

```powershell
& { param($f, $c) . $f; Invoke-IRModule -Context $c } "$repo\modules\20_EventAutorun.ps1" $ctx
```

모듈 파일을 자식 범위에서 dot-source한 뒤 진입 함수 `Invoke-IRModule`을 부릅니다. 모듈 내부 함수는 이 범위가 끝나면 사라집니다.

## 6. 결과 확인

```powershell
# 항목별 상태
Import-Csv "$($ctx.OutputRoot)\80_report\collection_log.csv" | Format-Table ItemId, ItemName, Status, RecordCount, Reason -AutoSize
# 파일 확보 기록
Import-Csv "$($ctx.OutputRoot)\80_report\acquisition.csv" | Format-Table OriginalName, OutputFile, Method, Status -AutoSize
# 결과 파일 목록
Get-ChildItem $ctx.OutputRoot -Recurse -File | Select-Object FullName, Length
```

- CSV는 엑셀에서 바로 열지 말고 [데이터] → [텍스트/CSV에서 가져오기]로 모든 열을 텍스트로 지정해 엽니다(`docs/output-structure.md` 2.3).
- 필수 열이 모두 빈 칸이고 ErrorReason만 있는 행은 상태 표시 행이며 데이터가 아닙니다.

## 7. 시험용 흔적 정리(VM 전용)

```powershell
& "$repo\tests\Remove-TestArtifacts.ps1" -Module 20_EventAutorun
```

모듈마다 `Remove.ps1`이 `New.ps1`이 만든 흔적만 되돌립니다(이벤트 로그 자체는 지우지 않음).

## 실패 상황 재현(선택)

모듈을 dot-source한 범위 안에서 lib 함수를 같은 이름으로 덮어쓰면, 시스템을 바꾸지 않고 실패 경로를 시험할 수 있습니다. 원래 함수는 `Common\Get-IRRegistryValue`처럼 모듈 이름을 붙여 부릅니다.

```powershell
& { param($f, $c) . $f
    function Get-CimInstance { throw [UnauthorizedAccessException]'simulated' }   # 예: WMI 조회 실패
    Invoke-IRModule -Context $c } "$repo\modules\20_EventAutorun.ps1" $ctx
```

## SkyLogis: 무해한 회귀 검증과 전체 진입점

앞의 기존 흔적 생성기는 레지스트리/예약 작업 등 시험용 시스템 상태를 변경합니다. 이번 회귀 검증에서는 실행하지 않았습니다. 정상 시스템과 무해한 파일로 먼저 검증하려면 다음을 사용합니다.

```powershell
.\tests\Test-Static.ps1
.\tests\Test-Core.ps1
.\tests\Test-RequiredEvidence.ps1
.\tests\Test-SystemScope.ps1
.\tests\Test-RunStatus.ps1
# 준비용 호스트에 PSScriptAnalyzer가 설치되어 있을 때만 실행
.\tests\Test-Static.ps1 -CompatibilityAnalyzer
```

Test-RequiredEvidence는 주 하이브 사본·acquisition·원본별 분리·전체 상태를 검증합니다. Test-RunStatus는 실제 메인/최종 보고서를 별도 PowerShell 프로세스로 실행하되 사전 점검과 OS 수집 모듈을 stub으로 바꾸어 종료 코드와 잠금 파일의 해시 실패를 검증합니다. tests/.work에만 fixture를 만들고 정리하며 Windows API/RawCopy/VMware 시험이 아닙니다.

Test-SystemScope는 중립적인 기본 설정, 임의 파일명·확장자·빈 파일 복사, 두 사용자 원본 분리, 빈/미존재 메일 폴더·MOTW 정상 부재, 용량 초과, 필터 없는 EVTX 호출을 검증합니다. 실제 파일 복사/해시를 사용하지만 Windows 원본 경로 검사와 EVTX 응답은 모의이며 HGFS/Windows 검증을 대체하지 않습니다.

Test-Core는 tests/.work에만 짧은 텍스트/가상 메일·MOTW와 모의 도구 설정을 만들고 finally에서 정리합니다. 실제 수집기, 공격 코드, 외부 실행파일, 서비스/레지스트리 변경을 실행하지 않습니다. 역할/서비스/EVTX 응답과 시나리오 원본 루트 검사는 모의 처리하므로 실제 Windows 권한/ADS/HGFS 검증을 대신하지 않습니다. PSScriptAnalyzer는 선택적 개발 도구이며 수집기에 설치할 의존성이 아닙니다. 호환성 검사는 번들 Windows 17763 Desktop 5.1 카탈로그 대용입니다. 기존 tests/artifacts의 Registry provider 동적 매개변수(Type) 8건은 정적 카탈로그에 없어서 호환성 분석에서 제외하며, 구문 검사에는 포함합니다.

전체 수집은 개별 모듈 시험 대신 메인에서 실행해야 사전 점검, 프로파일, 최종 보고서와 해시가 적용됩니다.

```powershell
.\Run.cmd -CaseId 'LAB-PC-001'
$LASTEXITCODE
# DC에서는 CaseId LAB-DC-001 사용
```

호스트 사전 준비 단계에서 tools/Get-Tools.ps1을 이름 필터 없이 실행하여 WinPmem과 RawCopy의 모든 등록 역할을 받습니다. tools/Get-Tools.ps1 -VerifyOnly로 승인 해시를 확인합니다. 기존 단독 모듈 시험은 Context가 있으나 사전 점검을 생략하는 개발용 경로입니다. 단독 시험 결과가 전체 수집 성공을 뜻하지 않습니다.

호스트에서 최종 증거를 검증합니다.

```powershell
.\tests\Verify-Evidence.ps1 -Root 'D:\IR-Evidence\LAB-PC-001_SKY-PC01_<UTC>'
```

VM별 성공/예외 조건은 [acceptance.md](acceptance.md), 실행/경로 설정은 [실행 안내서](../docs/실행안내서.md)를 따릅니다. 인수 테스트에서 생성한 증거/민감정보는 저장소에 추가하지 않습니다.


## DC 현장 오류 회귀 검사

`Test-VMRegression.ps1`은 일반 개발 호스트에서도 무해한 임시 결과만 사용한다. 기존 Static/Core/RequiredEvidence/SystemScope/RunStatus와 함께 실행한다. ADS provider·native 여유 공간 호출은 모의하며 실제 Windows5.1/HGFS 시험을 대체하지 않는다. 수정 내역과 실제 DC 재시험 항목은 [후속 보고](../docs/skylogis-follow-up-report.md)의 1.2.1 절을 따른다.

```powershell
.\tests\Test-VMRegression.ps1
```

`Test-Memory.ps1`은 PC/DC 각각 15개 모의 WinPmem 결과로 이미지·메타데이터·필수 증거·종합 상태와 정상 이미지의 SHA-256을 확인합니다. 실제 드라이버와 HGFS는 VM 인수 시험에서 확인합니다.
