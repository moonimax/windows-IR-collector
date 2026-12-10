#Requires -Version 5.1
<# Harmless regression tests, no Windows collection commands or external executables.
   Fixtures are restricted to tests/.work and are removed in finally. Run with PS5.1 and/or pwsh.
#>
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$work=Join-Path $PSScriptRoot ('.work\'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$originalComputerName=$env:COMPUTERNAME
$env:COMPUTERNAME='TEST-HOST'
$script:assertions=0
function Assert-True {param([bool]$Condition,[string]$Message) if (-not $Condition) {throw $Message};$script:assertions++}
function Assert-Throws {param([scriptblock]$Action,[string]$Message) $threw=$false;try {& $Action | Out-Null} catch {$threw=$true};Assert-True $threw $Message}
try {
    foreach ($module in 'Log','Tools','Common','Precheck') {Import-Module (Join-Path $repo "lib\$module.psm1") -Force -DisableNameChecking}
    $pc=Get-IRConfig -Name Collect -RepoRoot $repo -Profile PC
    $dc=Get-IRConfig -Name Collect -RepoRoot $repo -Profile DC
    $default=Get-IRConfig -Name Collect -RepoRoot $repo
    Assert-True ($pc.Modules.'30_Memory' -and $dc.Modules.'30_Memory' -and -not $pc.Memory.ExternalAcquisition -and -not $dc.Memory.ExternalAcquisition -and $default.Modules.'30_Memory') 'Profile memory policy merged incorrectly.'
    Assert-True ($pc.Modules.'21_NtfsRegistry' -and $dc.Modules.'22_Activity' -and $pc.Modules.'23_ScenarioArtifacts') 'Nested Modules override lost base settings.'
    Assert-True ($pc.Output.RequireNetworkPath -and $dc.Output.RequireNetworkPath -and -not $default.Output.RequireNetworkPath) 'Output policy merge failed.'
    Assert-True ($pc.EventChannels -contains 'Microsoft-Windows-Sysmon/Operational' -and $dc.EventChannels -contains 'Security' -and $dc.EventChannels -contains 'Directory Service') 'Event channels lost during merge.'
    Assert-True (@($dc.EventChannels | Select-Object -Unique).Count -eq $dc.EventChannels.Count) 'Duplicate event channels.'
    Assert-True ($pc.ScenarioArtifacts.MaxFiles -gt 0 -and $pc.ScenarioArtifacts.Targets.Count -eq 4) 'Scenario settings not merged.'
    Assert-True ($dc.RequiredEvidence -notcontains 'scenario:thunderbird') 'PC requirements leaked into DC.'
    Assert-Throws {Get-IRConfig -Name Collect -RepoRoot $repo -Profile Invalid} 'Invalid profile accepted.'
    # Preserve established six statuses and column order, including empty/status rows.
    $ctx=New-IRContext -OutputPath $work -CaseId 'TEST-001' -Operator tester -Profile PC -RepoRoot $repo -Config $pc
    Assert-True ($ctx.Profile -eq 'PC' -and $ctx.Operator -eq 'tester') 'Context metadata not propagated.'
    Assert-Throws {Resolve-IROutputPath '..\escape'} 'Path traversal accepted.'
    Assert-Throws {Resolve-IROutputPath $work} 'Absolute output subpath accepted.'
    [void](Export-IRCsv -RelativePath '10_volatile\empty.csv' -Columns @('PID','Name') -Status EMPTY)
    [void](Export-IRCsv -RelativePath '10_volatile\absent.csv' -Columns @('PID','Name') -Status ABSENT -ErrorReason TargetAbsent)
    $empty=[IO.File]::ReadAllText((Resolve-IROutputPath '10_volatile\empty.csv'))
    Assert-True ($empty.Trim() -eq '"PID","Name","ObservedTime_UTC","ErrorReason"') 'Existing collection CSV schema changed.'
    Assert-True (@(Import-Csv -LiteralPath (Resolve-IROutputPath '10_volatile\absent.csv')).Count -eq 1) 'ABSENT marker row missing.'
    # Copy unicode/spaces/literal wildcard filename; source permissions are evaluated by open, not Exists.
    $source=Join-Path $work '원본 [메일] 파일.txt'
    [IO.File]::WriteAllText($source,'harmless fixture')
    $copy=Copy-IRFile -SourcePath $source -RelativeDestination '23_scenario_artifacts\복사 [메일].txt' -ItemId FR-07
    Assert-True $copy.Success 'Shared copy failed for unicode/spaces/literal brackets.'
    Assert-True ($copy.Method -eq 'FileCopy') 'Unexpected copy method.'
    Assert-True (-not (Copy-IRFile -SourcePath $source -RelativeDestination $copy.OutputFile -ItemId FR-07).Success) 'Existing evidence overwritten.'
    $missing=Copy-IRFile -SourcePath (Join-Path $work 'missing.file') -RelativeDestination '23_scenario_artifacts\missing' -ItemId FR-07
    Assert-True (-not $missing.Success -and $missing.ErrorCode -eq 'NotFound') 'Missing source classification changed.'
    # A failed item must not stop the next item.
    Invoke-IRCollectionItem -ItemId FR-07 -ItemName simulated_failure -Source mock -ScriptBlock {throw [UnauthorizedAccessException]'mock denied'}
    Invoke-IRCollectionItem -ItemId FR-07 -ItemName simulated_success -Source mock -ScriptBlock {@{Status='SUCCESS';RecordCount=1}}
    $log=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\collection_log.csv'))
    Assert-True (@($log | Where-Object {$_.ItemName -eq 'simulated_failure' -and $_.Status -eq 'FAILED'}).Count -eq 1 -and $log[-1].ItemName -eq 'simulated_success') 'Failure stopped subsequent collection.'
    # Import each same-named entry point into a separate child scope.
    function Invoke-IRModule {return 'sentinel'}
    foreach ($name in '00_Case','20_EventAutorun','21_NtfsRegistry','22_Activity','23_ScenarioArtifacts','80_Report') {
        & {param($file) . $file; if (-not (Get-Command Invoke-IRModule)) {throw 'Missing module entry'}} (Join-Path $repo "modules\$name.ps1")
        Assert-True ((Invoke-IRModule) -eq 'sentinel') ('Entry point leaked from '+$name)
    }
    # Mock a missing/disabled event channel without calling Windows executables.
    & {
        . (Join-Path $repo 'modules\20_EventAutorun.ps1')
        $absent=Export-EAEventLog -Channel absent -Config ([pscustomobject]@{ExitCode=15007;Output='mock channel missing'}) -FileName absent.evtx
        Assert-True ($absent.Status -eq 'ABSENT') 'Missing channel was not ABSENT.'
        function Invoke-EAWevtutil {param($ArgumentList) [pscustomobject]@{ExitCode=2;Output='mock no log file'}}
        $disabled=Export-EAEventLog -Channel disabled -Config ([pscustomobject]@{ExitCode=0;Output='enabled: false'}) -FileName disabled.evtx
        Assert-True ($disabled.Status -eq 'ABSENT' -and $disabled.Reason -match 'channel disabled') 'Disabled/missing channel reason lost.'
    }
    # Exercise bounded enumeration with harmless fixtures on any OS. No Windows paths or ADS claims.
    & {
        . (Join-Path $repo 'modules\23_ScenarioArtifacts.ps1')
        $tree=Join-Path $work 'tree';[void][IO.Directory]::CreateDirectory($tree)
        foreach ($i in 1..5) {[IO.File]::WriteAllText((Join-Path $tree "file$i.txt"),'test')}
        $target=[pscustomobject]@{Patterns=@('*.txt');Recurse=$true}
        $limits=[pscustomobject]@{MaxScannedEntries=20;MaxDepth=2;MaxFiles=2}
        $set=Get-SCFileSet -Root $tree -Target $target -Limits $limits
        Assert-True ($set.Files.Count -eq 2 -and $set.Problems.Count -gt 0) 'Scenario MaxFiles bound failed.'
        $limits.MaxFiles=10;$limits.MaxScannedEntries=1
        $set=Get-SCFileSet -Root $tree -Target $target -Limits $limits
        Assert-True ($set.Files.Count -le 1 -and $set.Problems.Count -gt 0) 'Scenario scan bound failed.'
         # Long output paths are redirected under _long with a stable hash name; short ones keep the original layout.
        $shortRoot='C:\IR\case'
        $short=Get-SCOutputRelativePath -TargetName thunderbird -Label 'EMP-014_1122' -RelativePath 'Profiles\a\prefs.js' -OutputRoot $shortRoot
        Assert-True ($short -notmatch '_long' -and $short -match 'prefs\.js$') 'Short scenario path was redirected.'
        $longRoot='\\vmware-host\Shared Folders\IR-Windows-Evidence\LAB-PC-20261210T034041Z-2b635049_SKY-PC01_20261210T034043Z'
        $deep='Profiles\fytdegbg.default-release\storage\default\moz-extension+++6f1df20c-af0c-4e3a-a406-4de14164226b^userContextId=4294967295\idb\3647222921wleabcEoxlt-eengsairo.sqlite-wal'
        $first=Get-SCOutputRelativePath -TargetName thunderbird -Label 'EMP-014_1122' -RelativePath $deep -OutputRoot $longRoot
        $again=Get-SCOutputRelativePath -TargetName thunderbird -Label 'EMP-014_1122' -RelativePath $deep -OutputRoot $longRoot
        $other=Get-SCOutputRelativePath -TargetName thunderbird -Label 'EMP-014_1122' -RelativePath ($deep+'2') -OutputRoot $longRoot
        Assert-True (($first -replace '/','\').StartsWith('23_scenario_artifacts\_long\thunderbird\EMP-014_1122') -and $first -eq $again -and $first -ne $other) 'Long scenario path redirect is not stable/unique.'
        Assert-True ($longRoot.Length+1+$first.Length -le 240) 'Redirected scenario path still exceeds the limit.'
    }
    # Runtime-independent role checks: only CIM/service responses are simulated, never OS success.
    & (Get-Module Precheck) {
        param($pcConfig,$dcConfig)
        function Get-CimInstance {
            param($ClassName,$Filter)
            if ($ClassName -eq 'Win32_OperatingSystem') {return $script:MockOS}
            if ($ClassName -eq 'Win32_ComputerSystem') {return $script:MockCS}
            if ($ClassName -eq 'Win32_LogicalDisk') {return [pscustomobject]@{DriveType=4;ProviderName='\\vmware-host\Shared Folders'}}
        }
        function Get-Service {param($Name) if ($script:MockNTDS) {[pscustomobject]@{Name='NTDS'}}}
        $script:MockNTDS=$false
        $script:MockOS=[pscustomobject]@{BuildNumber='19045';ProductType=1;Caption='Mock Windows 10';OSArchitecture='64-bit'}
        $script:MockCS=[pscustomobject]@{DomainRole=1;TotalPhysicalMemory=6GB}
        $r=Test-IRPrerequisite -OutputPath '' -Profile PC -Config $pcConfig
        if (-not @($r.Results | Where-Object {$_.Check -eq 'host_role' -and $_.Passed}).Count) {throw 'Mock PC role check failed.'}
        $r=Test-IRPrerequisite -OutputPath '' -Profile DC -Config $dcConfig
        if (-not @($r.Results | Where-Object {$_.Check -eq 'host_role' -and -not $_.Passed -and $_.Action -eq 'Stop'}).Count) {throw 'Role mismatch did not stop.'}
        $script:MockOS.ProductType=2;$script:MockOS.BuildNumber='20348';$script:MockCS.DomainRole=5;$script:MockNTDS=$true
        $r=Test-IRPrerequisite -OutputPath '' -Profile DC -Config $dcConfig
        if (-not @($r.Results | Where-Object {$_.Check -eq 'host_role' -and $_.Passed}).Count) {throw 'Mock DC role check failed.'}
        $filesOnly=$dcConfig | ConvertTo-Json -Depth 10 | ConvertFrom-Json
        $filesOnly.Modules.'21_NtfsRegistry'=$false;$filesOnly.Modules.'22_Activity'=$false
        $r=Test-IRPrerequisite -OutputPath '' -Profile DC -Config $filesOnly -ToolsConfig ([pscustomobject]@{Tools=@()}) -RepoRoot 'C:\collector'
        if (@($r.Results | Where-Object {$_.Check -like 'tool_Raw*'}).Count) {throw 'Bounded file collection unnecessarily requires RawCopy.'}
        $filesOnly.Modules.'21_NtfsRegistry'=$true
        $r=Test-IRPrerequisite -OutputPath '' -Profile DC -Config $filesOnly -ToolsConfig ([pscustomobject]@{Tools=@()}) -RepoRoot 'C:\collector'
        if (@($r.Results | Where-Object {$_.Check -like 'tool_Raw*' -and -not $_.Passed}).Count -ne 2) {throw 'NTFS RawCopy precheck removed.'}
        $mapped=Get-IRNetworkOutputPath 'Z:\한글 경로'
        if ($mapped -ne '\\vmware-host\Shared Folders\한글 경로') {throw 'Mapped output resolution failed.'}
    } $pc $dc
    $script:assertions+=6
    # Tool integrity guards are exercised with harmless text, never executed.
    $approved=[pscustomobject]@{Tools=@([pscustomobject]@{Name='Mock';Role='RawFileCopy';FileName='원본 [메일] 파일.txt';Sha256=('0'*64);Version='test';Method='RawCopy';Arguments=@()})}
    Initialize-IRToolSet -ToolsConfig $approved -ToolsDir $work -WorkingDirectory $ctx.OutputRoot
    $toolResult=Invoke-IRTool -Role RawFileCopy
    Assert-True (-not $toolResult.Executed -and $toolResult.Message -match 'SHA|해시') 'Mismatched tool was executed.'
    $absentTool=Test-IRToolHash -Path (Join-Path $work 'not-a-tool.exe') -Expected ('0'*64)
    Assert-True (-not $absentTool.Match) 'Missing tool passed verification.'
    Initialize-IRToolSet -ToolsConfig $ctx.Tools -ToolsDir (Join-Path $repo 'tools\bin') -WorkingDirectory $ctx.OutputRoot
    # Scenario copy integration with a native fixture root. The Windows source-root guard is explicitly
    # mocked, so this proves copy/metadata/byte bounds/sidecar handling, not HGFS/NTFS/Windows access.
    & {
        . (Join-Path $repo 'modules\23_ScenarioArtifacts.ps1')
        function Test-SCSourceRoot {param($Path,$Context) return $Path}
        $scenarioRoot=Join-Path $work 'scenario';[void][IO.Directory]::CreateDirectory($scenarioRoot)
        $file=Join-Path $scenarioRoot '결산 [1].txt';[IO.File]::WriteAllText($file,'benign settlement')
        [IO.File]::WriteAllText(($file+':Zone.Identifier'),"[ZoneTransfer]`r`nZoneId=3`r`n")
        $target=[pscustomobject]@{Name='fixture';Scope='Machine';Path=$scenarioRoot;PathBasis='test fixture';Patterns=@('*.txt');Recurse=$true}
        $limits=[pscustomobject]@{MaxFiles=5;MaxScannedEntries=30;MaxDepth=3;MaxFileBytes=1MB;MaxTotalBytes=2MB}
        $records=New-Object System.Collections.Generic.List[object]
        Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $records
        Assert-True ($records.Count -eq 1 -and $records[0].Status -eq 'SUCCESS' -and $records[0].SHA256.Length -eq 64) 'Scenario copy/metadata/hash failed.'
        Assert-True ($records[0].ZoneIdentifierStatus -eq 'SUCCESS' -and [IO.File]::ReadAllText((Resolve-IROutputPath $records[0].ZoneIdentifierFile)) -match 'ZoneId=3') 'MOTW sidecar lost content.'
        $target.Name='size_bound';$limits.MaxFileBytes=1
        $records=New-Object System.Collections.Generic.List[object]
        Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $records
        Assert-True ($records.Count -eq 1 -and $records[0].Status -eq 'FAILED' -and $records[0].ErrorReason -eq 'NotSupported') 'Oversized scenario file copied.'
        $bounded=Copy-IRFile -SourcePath $file -RelativeDestination '23_scenario_artifacts\bounded.txt' -ItemId FR-07 -MaxBytes 1
        Assert-True (-not $bounded.Success -and -not [IO.File]::Exists((Resolve-IROutputPath '23_scenario_artifacts\bounded.txt'))) 'Bounded shared copy retained oversize output.'
    }
    # Event System and SYSTEM hive must remain distinct required evidence (case-sensitive identities).
    & {
        . (Join-Path $repo 'modules\80_Report.ps1')
        $probe=[pscustomobject]@{OutputRoot=$ctx.OutputRoot;Config=[pscustomobject]@{RequiredEvidence=@('System','SYSTEM');EventChannels=@('System')}}
        $fake=@([pscustomobject]@{ItemId='FR-05';ItemName='SYSTEM hive';Source='C:\Windows\SYSTEM';OutputFile='21_ntfs_registry\hives\SYSTEM';Status='SUCCESS';RecordCount=1})
        [void](Export-IRText -RelativePath '21_ntfs_registry\hives\SYSTEM' -Text 'mock hive')
        $required=@(Get-IRRequiredEvidenceResult -Context $probe -Log $fake)
        Assert-True ($required[0].Status -eq 'MISSING' -and $required[1].Status -eq 'COLLECTED') 'Hive incorrectly satisfied missing System event log.'
        $emptyLog=@([pscustomobject]@{ItemId='FR-04';ItemName='System';Source='System';Status='EMPTY';RecordCount=0;OutputFile='20_event_autorun\evtx\System.evtx'})
        [void](Export-IRText -RelativePath '20_event_autorun\evtx\System.evtx' -Text '')
        $emptyRequired=@(Get-IRRequiredEvidenceResult -Context $probe -Log $emptyLog)
        Assert-True ($emptyRequired[0].Status -eq 'COLLECTED') 'Successfully exported empty EVTX was reported missing.'

    }
    # Hash report and logs only after sealing; independent verification catches tampering/additions.
    & {
        . (Join-Path $repo 'modules\80_Report.ps1')
        [void](Export-IRJson -RelativePath '00_case\system.json' -InputObject @{CaseId=$ctx.CaseId})
        [void](Export-IRText -RelativePath '80_report\summary.txt' -Text 'test summary')
        Complete-IRLog
        Assert-Throws {Write-IRCollectionLog -ItemId FR-01 -ItemName late -Source mock -StartTime_UTC (Get-IRUtcNow) -EndTime_UTC (Get-IRUtcNow) -Status SUCCESS -RecordCount 0} 'Sealed log accepted a write.'
        Export-IREvidenceHash -Context $ctx
        & (Join-Path $PSScriptRoot 'Verify-Evidence.ps1') -Root $ctx.OutputRoot
        $hashes=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\evidence_hashes.csv'))
        Assert-True (@($hashes | Where-Object {$_.OutputFile -like '*collection_log.csv'}).Count -eq 1) 'Collection log was not hashed.'
        Assert-True (@($hashes | Where-Object {$_.OutputFile -like '*evidence_hashes.csv'}).Count -eq 0) 'Manifest hashed itself.'
        Assert-True (@($hashes | Where-Object {$_.SourcePath -eq $source}).Count -eq 1) 'Acquisition source mapping lost.'
        Assert-Throws {Export-IREvidenceHash -Context $ctx} 'Finalized hash manifest overwritten.'
        [IO.File]::AppendAllText((Resolve-IROutputPath $copy.OutputFile),'tamper')
        Assert-Throws {& (Join-Path $PSScriptRoot 'Verify-Evidence.ps1') -Root $ctx.OutputRoot} 'Tampered evidence passed verification.'
    }
    # Final report integration; Windows metadata calls are simulated, while all writes/hashes are real.
    $reportContext=New-IRContext -OutputPath $work -CaseId 'REPORT-001' -Operator tester -Profile DC -RepoRoot $repo -Config $dc
    $reportContext.MemoryReason=$dc.Memory.Reason
    & {
        . (Join-Path $repo 'modules\00_Case.ps1')
        function Get-CimInstance {return [pscustomobject]@{Caption='Mock Server';BuildNumber='20348';LastBootUpTime=[DateTime]::UtcNow}}
        function Get-ItemProperty {return [pscustomobject]@{EditionID='ServerStandard';DisplayVersion='21H2';UBR=1}}
        Invoke-IRModule -Context $reportContext
    }
    & { . (Join-Path $repo 'modules\80_Report.ps1');Invoke-IRModule -Context $reportContext }
    & (Join-Path $PSScriptRoot 'Verify-Evidence.ps1') -Root $reportContext.OutputRoot
    $system=[IO.File]::ReadAllText((Resolve-IROutputPath '00_case\system.json')) | ConvertFrom-Json
    Assert-True ($system.CollectEnd_UTC -and $system.Profile -eq 'DC' -and -not $system.MemoryAcquisition.ExternalVerified -and -not $system.MemoryAcquisition.Completed) 'Final metadata claimed unverified VMware completion.'
    Assert-True ($system.CollectionStatus -eq 'FAILED' -and $system.CollectionExitCode -eq 1 -and $system.IntegrityStatus -eq 'REQUIRES_FINAL_MANIFEST_VERIFICATION') 'Reports-only run or pre-hash status qualification incorrect.'
    Assert-True ($system.RequiredEvidence.Count -gt 0 -and @($system.RequiredEvidence | Where-Object {$_.Status -eq 'MISSING'}).Count -gt 0) 'Required evidence omissions were not reported.'
    "PASS: $script:assertions core regression assertions; runtime=$($PSVersionTable.PSVersion). Windows integration is a separate VM gate."
} finally {
    $env:COMPUTERNAME=$originalComputerName
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop
}
