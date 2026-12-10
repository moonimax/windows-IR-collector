#Requires -Version 5.1
# Harmless acquired-file fixtures only; no Windows collection, malware or external tools.
[CmdletBinding()]
param()
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$work=Join-Path $PSScriptRoot ('.work\'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$script:assertions=0
function Assert-True {param([bool]$Condition,[string]$Message) if (-not $Condition) {throw $Message};$script:assertions++}
function Assert-Throws {param([scriptblock]$Action,[string]$Message) $threw=$false;try {& $Action | Out-Null} catch {$threw=$true};Assert-True $threw $Message}
function New-TestFile {param([string]$Path,[string]$Text='fixture') $full=Join-Path $work $Path;[void][IO.Directory]::CreateDirectory((Split-Path $full -Parent));[IO.File]::WriteAllText($full,$Text)}
function New-TestLog {param($ItemId,$Name,$Source,$Output,$Status='SUCCESS') [pscustomobject]@{ItemId=$ItemId;ItemName=$Name;Source=$Source;OutputFile=$Output;Status=$Status;RecordCount=1}}
function New-TestAcquisition {param($Source,$Output,$ItemId='FR-07',$Status='SUCCESS') [pscustomobject]@{ItemId=$ItemId;SourcePath=$Source;OutputFile=$Output;Status=$Status}}
try {
    foreach ($m in 'Log','Tools','Common') {Import-Module (Join-Path $repo "lib\$m.psm1") -Force -DisableNameChecking}
    . (Join-Path $repo 'modules\80_Report.ps1')
    $pc=Get-IRConfig -Name Collect -RepoRoot $repo -Profile PC
    $dc=Get-IRConfig -Name Collect -RepoRoot $repo -Profile DC
    Assert-True ($pc.EvidenceConditions.Count -eq 5 -and $dc.EvidenceConditions.Count -eq 5) 'System evidence conditions lost profile/base settings.'
    Assert-True ($dc.RequiredEvidence -contains 'netstat_txt' -and $dc.RequiredEvidence -contains 'get_process_txt' -and $pc.RequiredEvidence -contains 'tasklist_txt') 'Mandatory volatile outputs lost.'
    Assert-True (-not ($dc.EvidenceConditions | Where-Object Name -eq prefetch_optional).Required -and -not ($pc.EvidenceConditions | Where-Object Name -eq prefetch_optional).Required) 'Normal Prefetch absence counted as failure.'
    $ctx=[pscustomobject]@{OutputRoot=$work;Config=[pscustomobject]@{RequiredEvidence=@();EventChannels=@();EvidenceConditions=@()};RequiredEvidence=@();DisabledModules=@()}
    # Raw NTFS legacy requirement must show failed D: alongside successful C:.
    $ctx.Config.RequiredEvidence=@('MFT.bin')
    New-TestFile '21_ntfs_registry\C\MFT.bin'
    $raw=@(New-TestLog FR-05 MFT 'C:\$MFT' '21_ntfs_registry\C\MFT.bin';New-TestLog FR-05 MFT 'D:\$MFT' '' FAILED)
    $result=@(Get-IRRequiredEvidenceResult $ctx $raw)
    Assert-True ($result.Count -eq 2 -and $result[0].Status -eq 'COLLECTED' -and $result[1].Status -eq 'MISSING' -and $result[1].SourcePath -eq 'D:\$MFT') 'Successful volume hid missing volume.'
    # Only each user's main hive is acceptable, not its LOG1 sibling or a different user's hive.
    $hive=$pc.EvidenceConditions | Where-Object Name -eq ntuser_main_per_user
    $hiveOut='21_ntfs_registry\users\alice\NTUSER.DAT';$hiveSource='C:\Users\alice\NTUSER.DAT'
    $hiveLog=@(New-TestLog FR-05 'NTUSER.DAT (alice)' $hiveSource '21_ntfs_registry\users\alice';New-TestLog FR-05 'NTUSER.DAT (bob)' 'D:\Profiles\bob\NTUSER.DAT' '21_ntfs_registry\users\bob' ABSENT)
    New-TestFile ($hiveOut+'.LOG1')
    $hiveAcq=@(New-TestAcquisition ($hiveSource+'.LOG1') ($hiveOut+'.LOG1') FR-05)
    Assert-True ((@(Get-IRFileConditionResult $ctx $hive $hiveLog $hiveAcq))[0].Status -eq 'MISSING') 'LOG1 alone satisfied main hive.'
    New-TestFile $hiveOut;$hiveLog[0].OutputFile=$hiveOut;$hiveLog[0].Status='PARTIAL'
    $hiveAcq=@(New-TestAcquisition 'HKEY_USERS\S-1-5-21-test' $hiveOut FR-05 PARTIAL)
    $result=@(Get-IRFileConditionResult $ctx $hive $hiveLog $hiveAcq)
    Assert-True ($result[0].Status -eq 'REVIEW' -and $result[1].Status -eq 'MISSING') 'RegSave/source fallback or per-user distinction failed.'
    $hiveLog[0].Status='SUCCESS';$hiveAcq[0].Status='SUCCESS';$hiveAcq[0].SourcePath=$hiveSource
    Assert-True ((@(Get-IRFileConditionResult $ctx $hive $hiveLog $hiveAcq))[0].Status -eq 'COLLECTED') 'Actual main hive not recognized.'
    Remove-Item -LiteralPath (Join-Path $work $hiveOut)
    Assert-True ((@(Get-IRFileConditionResult $ctx $hive $hiveLog $hiveAcq))[0].Status -eq 'MISSING') 'Acquisition without an actual main hive accepted.'
    New-TestFile $hiveOut ''
    Assert-True ((@(Get-IRFileConditionResult $ctx $hive $hiveLog $hiveAcq))[0].Status -eq 'MISSING') 'Empty main hive accepted.'
    New-TestFile $hiveOut
    $hiveLog[0].OutputFile='21_ntfs_registry\users\alice'
    $hiveAcq[0].SourcePath='D:\Profiles\bob\NTUSER.DAT'
    Assert-True ((@(Get-IRFileConditionResult $ctx $hive $hiveLog $hiveAcq))[0].Status -eq 'MISSING') 'Other user source satisfied main hive.'
    $hiveAcq[0].SourcePath=$hiveSource
    Assert-True ((@(Get-IRFileConditionResult $ctx $hive $hiveLog @()))[0].Status -eq 'MISSING') 'Main hive without acquisition accepted.'
    $amcache=$pc.EvidenceConditions | Where-Object Name -eq amcache_main
    $amLog=@(New-TestLog FR-06 amcache 'C:\Windows\AppCompat\Programs\Amcache.hve' '22_activity\system\amcache')
    $amOut='22_activity\system\amcache\Amcache.hve.LOG1';New-TestFile $amOut
    Assert-True ((@(Get-IRFileConditionResult $ctx $amcache $amLog @(New-TestAcquisition ($amLog[0].Source+'.LOG1') $amOut FR-06)))[0].Status -eq 'MISSING') 'Amcache LOG1 satisfied main hive.'
    # Overall status excludes planned external memory/optional absence but includes real failure.
    New-TestFile '10_volatile\fixture.csv'
    $clean=@(New-TestLog FR-02 fixture query '10_volatile\fixture.csv')
    $ctx.RequiredEvidence=@([pscustomobject]@{Required=$true;Status='COLLECTED'})
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'COMPLETE') 'Clean run not complete.'
    $optional=@(New-TestLog FR-03 physical_memory external '' UNSUPPORTED;New-TestLog FR-06 prefetch optional '' ABSENT)
    Assert-True ((Get-IRCollectionState $ctx ($clean+$optional)) -eq 'COMPLETE') 'External memory or optional absence counted as failure.'
    $ctx.RequiredEvidence+=@([pscustomobject]@{Required=$false;Status='MISSING'})
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'COMPLETE') 'Optional evidence absence counted as failure.'
    $ctx.RequiredEvidence[0].Status='MISSING'
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'PARTIAL') 'Mandatory missing evidence hidden.'
    $ctx.RequiredEvidence[0].Status='REVIEW'
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'PARTIAL') 'Mandatory review hidden.'
    $ctx.RequiredEvidence=@()
    Assert-True ((Get-IRCollectionState $ctx ($clean+@(New-TestLog TR-03 module_failure mock '' FAILED))) -eq 'PARTIAL') 'Module exception hidden.'
    Assert-True ((Get-IRCollectionState $ctx ($clean+@(New-TestLog FR-06 incomplete mock '' PARTIAL))) -eq 'PARTIAL') 'Partial artifact failure hidden.'
    $ctx.DisabledModules=@('22_Activity')
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'PARTIAL') 'Disabled collection module hidden.'
    $ctx.Config | Add-Member ScenarioArtifacts ([pscustomobject]@{Targets=@()})
    $ctx.DisabledModules=@('23_ScenarioArtifacts')
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'COMPLETE') 'Intentionally empty Default scenario module counted as failure.'
    $ctx.Config.ScenarioArtifacts.Targets=@([pscustomobject]@{Name='configured'})
    Assert-True ((Get-IRCollectionState $ctx $clean) -eq 'PARTIAL') 'Disabled configured scenario module hidden.'
    $ctx.DisabledModules=@()
    Assert-True ((Get-IRCollectionState $ctx $optional) -eq 'FAILED') 'Reports without substantive evidence were complete.'
    Assert-True (-not (Test-IREvidenceFile $ctx '..\escape') -and -not (Test-IREvidenceFile $ctx $work)) 'Output path containment failed.'
    # Configuration errors cannot silently downgrade a mandatory condition to optional.
    $ctx.Config.RequiredEvidence=@()
    [void][IO.Directory]::CreateDirectory((Join-Path $work '80_report'))
    [IO.File]::WriteAllText((Join-Path $work '80_report\acquisition.csv'),'"ItemId","SourcePath","OutputFile","Status"')
    $ctx.Config.EvidenceConditions=@([pscustomobject]@{Name='bad';Kind='Unknown';Required=$true})
    Assert-Throws {Get-IREvidenceConditionResult $ctx @()} 'Unknown condition kind accepted.'
    $ctx.Config.EvidenceConditions=@([pscustomobject]@{Name='bad';Kind='File';Required=$true})
    Assert-Throws {Get-IREvidenceConditionResult $ctx @()} 'Missing condition fields accepted.'
    $ctx.Config.EvidenceConditions=@([pscustomobject]@{Name='bad';Kind='File';Required='false';ItemId='FR-05';LogItemPattern='*';OutputPattern='*'})
    Assert-Throws {Get-IREvidenceConditionResult $ctx @()} 'String Required accepted as boolean.'
    $ctx.Config.EvidenceConditions=@([pscustomobject]@{Name='removed';Kind='Scenario';Required=$true;Target='downloads'})
    Assert-Throws {Get-IREvidenceConditionResult $ctx @()} 'Removed attack-file condition silently accepted.'
    $ctx.Config.EvidenceConditions=@($hive,$hive)
    Assert-Throws {Get-IREvidenceConditionResult $ctx @()} 'Duplicate condition name accepted.'
    "PASS: $script:assertions required-evidence/status regression assertions; runtime=$($PSVersionTable.PSVersion). Windows VM validation not performed."
} finally {Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}
