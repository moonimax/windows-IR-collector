#Requires -Version 5.1
# Run the real entry point/report in child processes with OS collection replaced by harmless stubs.
[CmdletBinding()]
param()
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$work=Join-Path $PSScriptRoot ('.work\'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$script:assertions=0
function Assert-True {param([bool]$Condition,[string]$Message) if (-not $Condition) {throw $Message};$script:assertions++}
function Write-TestScript {param([string]$Relative,[string]$Text) $path=Join-Path $work $Relative;[IO.File]::WriteAllText($path,$Text,(New-Object Text.UTF8Encoding $true))}
try {
    foreach ($dir in 'lib','modules','config','output') {[void][IO.Directory]::CreateDirectory((Join-Path $work $dir))}
    Copy-Item -LiteralPath (Join-Path $repo 'Invoke-IRCollect.ps1') -Destination $work
    foreach ($m in 'Common','Log','Tools') {Copy-Item -LiteralPath (Join-Path $repo "lib\$m.psm1") -Destination (Join-Path $work 'lib')}
    Copy-Item -LiteralPath (Join-Path $repo 'modules\80_Report.ps1') -Destination (Join-Path $work 'modules')
    Copy-Item -LiteralPath (Join-Path $repo 'config\tools.json') -Destination (Join-Path $work 'config')
    Write-TestScript 'lib\Precheck.psm1' @'
function Test-IRPrerequisite {
    param($OutputPath,$Profile,$Config,$ToolsConfig,$RepoRoot)
    [pscustomobject]@{CanContinue=($Config.FixtureMode -ne 'PRECHECK');SkipMemory=$false;Results=@();Environment=[pscustomobject]@{HostRole='Mock'}}
}
function Write-IRPrecheckLog {param($Precheck)}
Export-ModuleMember -Function Test-IRPrerequisite,Write-IRPrecheckLog
'@
    Write-TestScript 'modules\00_Case.ps1' @'
function Export-IRCaseInfo {
    param($Context)
    [void](Export-IRJson -RelativePath '00_case\system.json' -InputObject ([pscustomobject]@{CollectionStatus=$Context.CollectionStatus;CollectionExitCode=$Context.ExitCode;RequiredEvidence=$Context.RequiredEvidence}))
}
function Invoke-IRModule {param($Context) Export-IRCaseInfo $Context}
'@
    Write-TestScript 'modules\10_Volatile.ps1' @'
function Invoke-IRVolatile {
    param($OutputPath)
    $ctx=Get-IRContext
    if ($ctx.Config.FixtureMode -eq 'FAILED') {throw 'mock: no evidence collected'}
    [void](Export-IRText -RelativePath '10_volatile\fixture.txt' -Text 'harmless fixture')
    $now=Get-IRUtcNow
    Write-IRCollectionLog -ItemId FR-02 -ItemName fixture -Source mock -StartTime_UTC $now -EndTime_UTC $now -Status SUCCESS -RecordCount 1 -OutputFile '10_volatile\fixture.txt'
    if ($ctx.Config.FixtureMode -eq 'HASHFAIL') {
        $global:TestLock=New-Object IO.FileStream ((Join-Path $ctx.OutputRoot '10_volatile\fixture.txt'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    }
}
'@
    Write-TestScript 'modules\20_EventAutorun.ps1' @'
function Invoke-IRModule {param($Context) if ($Context.Config.FixtureMode -eq 'MODULEFAIL') {throw 'mock: module failure'}}
'@
    foreach ($name in '21_NtfsRegistry','22_Activity','23_ScenarioArtifacts','30_Memory') {Write-TestScript ("modules\$name.ps1") 'function Invoke-IRModule {param($Context)}'}
    $engine=(Get-Process -Id $PID).Path
    foreach ($mode in 'COMPLETE','MISSING','MODULEFAIL','FAILED','HASHFAIL','PRECHECK') {
        $config=[ordered]@{
            FixtureMode=$mode;Modules=[ordered]@{'00_Case'=$true;'30_Memory'=$false;'10_Volatile'=$true;'20_EventAutorun'=$true;'21_NtfsRegistry'=$true;'22_Activity'=$true;'23_ScenarioArtifacts'=$true}
            Memory=@{ExternalAcquisition=$true;Reason='Planned external VMware fixture, never verified'}
            RequiredEvidence=@('fixture');EventChannels=@();EvidenceConditions=@()
        }
        $base=[IO.File]::ReadAllText((Join-Path $repo 'config\collect.json')) | ConvertFrom-Json
        foreach ($property in $base.PSObject.Properties) {if (-not $config.Contains($property.Name)) {$config[$property.Name]=$property.Value}}
        if ($mode -eq 'MISSING') {$config.RequiredEvidence=@('fixture','missing_evidence')}
        [IO.File]::WriteAllText((Join-Path $work 'config\collect.json'),($config | ConvertTo-Json -Depth 10))
        $priorPreference=$ErrorActionPreference
        try {
            $ErrorActionPreference='Continue'
            $console=(& $engine -NoLogo -NoProfile -File (Join-Path $work 'Invoke-IRCollect.ps1') -CaseId $mode -Operator tester -OutputPath (Join-Path $work 'output') 2>&1 | Out-String)
            $code=$LASTEXITCODE
        } finally {$ErrorActionPreference=$priorPreference}
        $expected=if ($mode -eq 'COMPLETE') {0} elseif ($mode -in 'MISSING','MODULEFAIL') {2} else {1}
        $expectedStatus=if ($expected -eq 0) {'COMPLETE'} elseif ($expected -eq 2) {'PARTIAL'} else {'FAILED'}
        Assert-True ($code -eq $expected -and $console -match ('OverallStatus='+$expectedStatus+'; ExitCode='+$expected)) ("$mode returned $code, expected $expected.`n"+$console)
        $runs=@(Get-ChildItem -LiteralPath (Join-Path $work 'output') -Directory | Where-Object {$_.Name -like ($mode+'_*')})
        if ($mode -eq 'PRECHECK') {Assert-True ($runs.Count -eq 0) 'Precheck failure started collection.';continue}
        Assert-True ($runs.Count -eq 1) ('Unexpected output run count: '+$mode)
        $root=$runs[0].FullName
        if ($mode -ne 'HASHFAIL') {
            & (Join-Path $repo 'tests\Verify-Evidence.ps1') -Root $root
            $system=[IO.File]::ReadAllText((Join-Path $root '00_case\system.json')) | ConvertFrom-Json
            Assert-True ($system.CollectionStatus -eq $expectedStatus -and $system.CollectionExitCode -eq $expected) ('Frozen report status differs: '+$mode)
        } else {
            $hashes=@(Import-Csv -LiteralPath (Join-Path $root '80_report\evidence_hashes.csv'))
            Assert-True (@($hashes | Where-Object {$_.Status -eq 'FAILED' -and $_.OutputFile -eq '10_volatile\fixture.txt'}).Count -eq 1) 'Real locked-file hash failure not preserved.'
            foreach ($hash in @($hashes | Where-Object Status -eq SUCCESS)) {
                $actual=(Get-FileHash -LiteralPath (Join-Path $root $hash.OutputFile) -Algorithm SHA256).Hash
                Assert-True ($actual -eq $hash.SHA256) ('A frozen file changed after hash failure: '+$hash.OutputFile)
            }
            $summary=[IO.File]::ReadAllText((Join-Path $root '80_report\summary.txt'))
            Assert-True ($summary -match 'pre-hash; any finalization/hash failure overrides overall status') 'Frozen summary failed to qualify pre-hash status.'
        }
    }
    "PASS: $script:assertions entry-point/finalization regression assertions; OS/precheck/collection mocked. Windows VM validation not performed."
} finally {Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}
