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
