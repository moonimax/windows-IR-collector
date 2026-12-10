#Requires -Version 5.1
<#
    Invoke-IRCollect.ps1
    메인: 사전 점검 → 모듈 실행 → 리포트. 수집 순서는 이 파일에서 명시한다.
#>

# lib 불러오기: 순서 고정(Log → Tools → Common → Precheck). lib 모듈은 서로를 자동으로 불러오지 않는다.
foreach ($m in 'Log', 'Tools', 'Common', 'Precheck') { Import-Module (Join-Path $PSScriptRoot "lib\$m.psm1") -Force -DisableNameChecking }
