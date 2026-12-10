#Requires -Version 5.1
# Harmless system-scope fixtures; Windows source-root validation is explicitly mocked for copying.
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
try {
    foreach ($m in 'Log','Tools','Common') {Import-Module (Join-Path $repo "lib\$m.psm1") -Force -DisableNameChecking}
    $pc=Get-IRConfig -Name Collect -RepoRoot $repo -Profile PC
    $dc=Get-IRConfig -Name Collect -RepoRoot $repo -Profile DC
    Assert-True (-not $pc.PSObject.Properties['RegistryValues']) 'Unused RegistryValues switch remains.'
    Assert-True (($pc.ScenarioArtifacts.Targets.Name -join ',') -eq 'thunderbird,downloads,temp,documents') 'PC still uses attack-specific targets.'
    Assert-True (($dc.ScenarioArtifacts.Targets.Name -join ',') -eq 'hmail_logs,hmail_mailstore,finance') 'DC still scans whole volumes for assumed exfiltration files.'
    foreach ($target in $pc.ScenarioArtifacts.Targets) {
        Assert-True ($target.Patterns.Count -eq 1 -and $target.Patterns[0] -eq '*' -and $target.Recurse -and -not $target.PSObject.Properties['RelativePathPatterns']) ('Filename-dependent collection: '+$target.Name)
    }
    Assert-True (($pc.ScenarioArtifacts.Targets | Where-Object Name -eq documents).Path -eq 'Documents') 'Documents limited to an assumed victim subfolder.'
    foreach ($config in $pc,$dc) {
        Assert-True ($config.EvidenceConditions.Count -eq 5 -and @($config.EvidenceConditions | Where-Object Kind -ne File).Count -eq 0) 'Attack-specific required evidence remains.'
        $prefetch=@($config.EvidenceConditions | Where-Object Name -eq prefetch_optional)
        Assert-True ($prefetch.Count -eq 1 -and -not $prefetch[0].Required -and $prefetch[0].OutputPattern -like '*\*.pf') 'Prefetch requires a known executable.'
    }
    $ctx=New-IRContext -OutputPath $work -CaseId 'SYSTEM-SCOPE' -RepoRoot $repo -Config $pc
    . (Join-Path $repo 'modules\23_ScenarioArtifacts.ps1')
    # The actual Windows guard must continue to reject remote shares and volume-wide sources.
    Assert-Throws {Test-SCSourceRoot -Path '\\server\share' -Context $ctx} 'UNC source accepted.'
    Assert-Throws {Test-SCSourceRoot -Path 'C:\' -Context $ctx} 'Volume root accepted.'
    function Test-SCSourceRoot {
        param($Path,$Context)
        [void][IO.File]::GetAttributes($Path)
        return $Path
    }
    $limits=$pc.ScenarioArtifacts
    $root=Join-Path $work 'source';[void][IO.Directory]::CreateDirectory((Join-Path $root 'arbitrary folder'))
    foreach ($name in 'invoice.zip','archive.7z','renamed.bin','ordinary.txt','zero.dat') {
        $text=if ($name -eq 'zero.dat') {''} else {'harmless '+$name}
        [IO.File]::WriteAllText((Join-Path $root ('arbitrary folder/'+$name)),$text)
    }
    $target=[pscustomobject]@{Name='downloads';Scope='Machine';Path=$root;Patterns=@('*');Recurse=$true;PathBasis='native harmless fixture'}
    $manifest=New-Object System.Collections.Generic.List[object]
    Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $manifest
    Assert-True ($manifest.Count -eq 5 -and @($manifest | Where-Object Status -ne SUCCESS).Count -eq 0) 'Arbitrary names/extensions/empty files not copied.'
    foreach ($row in $manifest) {
        Assert-True ((Get-FileHash -LiteralPath (Join-Path $ctx.OutputRoot $row.OutputFile)).Hash -eq $row.SHA256 -and $row.SourcePath.StartsWith($root)) ('Copy/source/hash mismatch: '+$row.FileName)
        Assert-True ($row.ZoneIdentifierStatus -eq 'ABSENT') 'Missing MOTW was not normal absence.'
    }
    # Identical filenames in two real user roots must remain separate copies.
    foreach ($subject in 'alice','bob') {
        $profile=Join-Path $work $subject;[void][IO.Directory]::CreateDirectory((Join-Path $profile 'Downloads'))
        [IO.File]::WriteAllText((Join-Path $profile 'Downloads\same.bin'),$subject)
        $target=[pscustomobject]@{Name='user_downloads';Scope='User';Path='Downloads';Patterns=@('*');Recurse=$true;PathBasis='fixture'}
        $user=[pscustomobject]@{FolderName=$subject;UserName=$subject;ProfilePath=$profile}
        Invoke-SCTarget -Target $target -User $user -Context $ctx -Limits $limits -Manifest $manifest
    }
    $same=@($manifest | Where-Object FileName -eq same.bin)
    Assert-True ($same.Count -eq 2 -and $same[0].OutputFile -ne $same[1].OutputFile -and $same[0].SHA256 -ne $same[1].SHA256) 'User sources merged.'
    # Missing optional folders and empty application data must not manufacture attack evidence failures.
    $empty=Join-Path $work 'empty';[void][IO.Directory]::CreateDirectory($empty)
    foreach ($name in 'thunderbird','empty','missing') {
        $path=if ($name -eq 'missing') {Join-Path $work 'not-present'} else {$empty}
        $target=[pscustomobject]@{Name=$name;Scope='Machine';Path=$path;Patterns=@('*');Recurse=$true;PathBasis='fixture'}
        Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $manifest
    }
    . (Join-Path $repo 'modules\80_Report.ps1')
    $ctx.RequiredEvidence=@()
    $log=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\collection_log.csv'))
    Assert-True ((Get-IRCollectionState $ctx $log) -eq 'COMPLETE') 'Attack-free collection with optional absence not complete.'
    # Real collection errors and bounds must still be visible.
    $limits.MaxFileBytes=1
    $target=[pscustomobject]@{Name='bounded';Scope='Machine';Path=$root;Patterns=@('*');Recurse=$true;PathBasis='fixture'}
    Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $manifest
    $log=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\collection_log.csv'))
    Assert-True ((Get-IRCollectionState $ctx $log) -eq 'PARTIAL') 'Size exclusions hidden.'
    $bounded=@($manifest | Where-Object Target -eq bounded)
    Assert-True ($bounded.Count -eq 5 -and @($bounded | Where-Object Status -eq FAILED).Count -eq 4) 'Size limits did not record actual per-file exclusions.'
    # Simulate an access-denied copy explicitly; POSIX sharing semantics are not Windows locks.
    & {
        function Copy-IRFile {
            param($SourcePath,$RelativeDestination,$ItemId,$MaxBytes,$OriginalName)
            $code=if ($SourcePath.EndsWith(':Zone.Identifier')) {'NotFound'} else {'AccessDenied'}
            [pscustomobject]@{Success=$false;ErrorCode=$code;Message=('mock copy: {0}; {1}; {2}; max={3}; {4}' -f $SourcePath,$RelativeDestination,$ItemId,$MaxBytes,$OriginalName)}
        }
        $limits.MaxFileBytes=1MB
        $target=[pscustomobject]@{Name='denied';Scope='Machine';Path=$root;Patterns=@('*');Recurse=$true;PathBasis='fixture with mocked access error'}
        Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $manifest
        $rows=@($manifest | Where-Object Target -eq denied)
        Assert-True ($rows.Count -eq 5 -and @($rows | Where-Object Status -ne FAILED).Count -eq 0) 'Copy failure hidden.'
        $log=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\collection_log.csv'))
        Assert-True (@($log | Where-Object {$_.ItemName -eq 'scenario:denied' -and $_.Status -eq 'FAILED'}).Count -eq 1) 'Copy failure absent from collection log.'
    }
    # Deep Thunderbird source names must not be repeated in the MOTW destination.
    $longRelative=('Profiles\profile\storage\default\'+('x'*180)+'\idb\data.sqlite')
    $zone=Get-SCZoneRelativePath -TargetName thunderbird -Label alice -RelativePath $longRelative
    Assert-True ($zone.Length -lt 140 -and $zone -match '[0-9a-f]{64}\.Zone\.Identifier$') 'MOTW destination grows with source path.'
    Assert-True ($zone -eq (Get-SCZoneRelativePath thunderbird alice $longRelative)) 'MOTW mapping is unstable.'
    Assert-True ($zone -ne (Get-SCZoneRelativePath thunderbird alice ($longRelative+'2'))) 'Different source paths collide.'
    Assert-True ($zone -ne (Get-SCZoneRelativePath thunderbird bob $longRelative)) 'Different users share a MOTW destination.'
    $key=([regex]::Match($zone,'[0-9a-f]{64}')).Value
    Assert-True ($zone -ne (Get-SCZoneRelativePath thunderbird alice $key)) 'Literal short source name collides with a compact sidecar.'
    & {
        $script:zoneAttempts=0
        function Copy-SCZoneIdentifier {
            param($Source,$RelativeDestination)
            $script:zoneAttempts++
            if ($script:zoneAttempts -eq 1) {throw [IO.IOException]'fixture sidecar directory failure'}
            return @{Status='ABSENT';OutputFile='';Reason='';ErrorCode='TargetAbsent'}
        }
        $target=[pscustomobject]@{Name='sidecar_failure';Scope='Machine';Path=$root;Patterns=@('*');Recurse=$true;PathBasis='fixture'}
        Invoke-SCTarget -Target $target -User $null -Context $ctx -Limits $limits -Manifest $manifest
        $rows=@($manifest | Where-Object Target -eq sidecar_failure)
        Assert-True ($rows.Count -eq 5 -and $script:zoneAttempts -eq 5) 'MOTW failure aborted remaining source files.'
        Assert-True (@($rows | Where-Object {$_.Status -eq 'PARTIAL' -and $_.ZoneIdentifierStatus -eq 'FAILED'}).Count -eq 1) 'MOTW failure hidden from manifest.'
        Assert-True (@($rows | Where-Object Status -eq SUCCESS).Count -eq 4) 'Later source files did not complete.'
        $log=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\collection_log.csv'))
        Assert-True (@($log | Where-Object {$_.ItemName -eq 'scenario:sidecar_failure' -and $_.Status -eq 'PARTIAL' -and $_.RecordCount -eq 5}).Count -eq 1) 'Copied count lost on MOTW failure.'
    }
    # Entire configured EVTX channels must be exported without filename, ID or time filters.
    . (Join-Path $repo 'modules\20_EventAutorun.ps1')
    [void](New-IROutputDirectory -RelativePath '20_event_autorun\evtx')
    $script:exportArguments=@()
    function Invoke-EAWevtutil {
        param($ArgumentList)
        if ($ArgumentList[0] -eq 'epl') {$script:exportArguments=@($ArgumentList);[IO.File]::WriteAllText($ArgumentList[2],'mock evtx')}
        return [pscustomobject]@{ExitCode=0;Output='numberOfLogRecords: 1'}
    }
    $result=Export-EAEventLog -Channel 'System' -Config ([pscustomobject]@{ExitCode=0;Output='enabled: true'}) -FileName 'System.evtx'
    Assert-True ($result.Status -eq 'SUCCESS' -and $script:exportArguments.Count -eq 3 -and $script:exportArguments[1] -eq 'System') 'EVTX export filtered or failed.'
    "PASS: $script:assertions system-scope assertions; native fixture copy/hash, Windows paths/EVTX mocked. Windows VM validation not performed."
} finally {Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop}
