#Requires -Version 5.1
# Final report owns the last writes. evidence_hashes.csv is created after every hashed file is frozen.
# Optional condition settings keep legacy string requirements compatible.
function Get-IRConditionSetting {
    param($Condition,[string]$Name,$Default=$null)
    if ($Condition -and $Condition.PSObject.Properties[$Name]) {return $Condition.$Name}
    return $Default
}
# Only an existing acquired file inside this case can satisfy a requirement.
function Test-IREvidenceFile {
    param($Context,[string]$RelativePath,[long]$MinimumBytes=0)
    try {
        if (-not $RelativePath -or [IO.Path]::IsPathRooted($RelativePath) -or $RelativePath -match ':' -or @($RelativePath -split '[\\/]') -contains '..') {return $false}
        $path=ConvertTo-IRLongPath (Join-Path $Context.OutputRoot $RelativePath)
        $file=New-Object IO.FileInfo $path
        return $file.Exists -and -not ($file.Attributes -band ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)) -and $file.Length -ge $MinimumBytes
    } catch {return $false}
}
# Keep established fields and add subject/source details without changing existing CSV schemas.
function ConvertTo-IREvidenceResult {
    param([string]$Name,[bool]$Required,[string]$Target,[string]$Source,[string]$Status,[object[]]$matched,[object[]]$Acquired,[string]$Reason)
    [pscustomobject]@{Requirement=$Name;Required=$Required;Target=$Target;SourcePath=$Source;Status=$Status
        MatchingItems=@($matched).Count;AcquiredItems=@($Acquired).Count
        OutputFiles=@($Acquired | ForEach-Object {$_.OutputFile} | Select-Object -Unique);Reason=$Reason}
}
# Source identity or the exact source log's output binds RegSave/query exports to their original target.
function Test-IRAcquisitionBinding {
    param($Row,[string]$Source,[object[]]$SourceLog)
    if ($Row.SourcePath -ieq $Source -or $Row.SourcePath.StartsWith($Source.TrimEnd('\','/')+'\',[StringComparison]::OrdinalIgnoreCase) -or $Row.SourcePath.StartsWith($Source.TrimEnd('\','/')+'/',[StringComparison]::OrdinalIgnoreCase)) {return $true}
    return [bool]@($SourceLog | Where-Object {$_.OutputFile -and $_.OutputFile -ieq $Row.OutputFile}).Count
}
# Legacy requirements now retain one result per original source, including failed volumes.
function Get-IRRequiredEvidenceResult {
    param([pscustomobject]$Context,[object[]]$Log)
    $ntfs=@{'MFT.bin'='?:\$MFT';'LogFile.bin'='?:\$LogFile';'UsnJrnl_J.bin'='?:\$Extend\$UsnJrnl:$J';'UsnJrnl_Max.bin'='?:\$Extend\$UsnJrnl:$Max';'Secure_SDS.bin'='?:\$Secure:$SDS'}
    foreach ($name in @($Context.Config.RequiredEvidence)) {
        if ($ntfs.ContainsKey($name)) {$found=@($Log | Where-Object {$_.ItemId -eq 'FR-05' -and $_.Source -like $ntfs[$name]})}
        elseif (@($Context.Config.EventChannels) -ccontains $name) {$found=@($Log | Where-Object {$_.ItemId -eq 'FR-04' -and $_.Source -ceq $name})}
        else {$found=@($Log | Where-Object {$_.ItemName -ceq $name -or ($_.OutputFile -and (Split-Path -Path $_.OutputFile -Leaf) -ceq $name)})}
        if (-not $found.Count) {ConvertTo-IREvidenceResult $name $true 'host' '' MISSING @() @() 'No matching collection target.';continue}
        foreach ($group in @($found | Group-Object Source)) {
            $usable=@($group.Group | Where-Object {
                (($_.Status -in 'SUCCESS','PARTIAL' -and [long]$_.RecordCount -gt 0) -or $_.Status -eq 'EMPTY') -and (Test-IREvidenceFile $Context $_.OutputFile)
            })
            $status=if (-not $usable.Count) {'MISSING'} elseif (@($group.Group | Where-Object {$_.Status -notin 'SUCCESS','EMPTY'}).Count) {'REVIEW'} else {'COLLECTED'}
            ConvertTo-IREvidenceResult $name $true $group.Name $group.Name $status $group.Group $usable 'Legacy item evaluated separately for this source; actual output file required.'
        }
    }
}
# Evaluate acquired-file conditions per original log source; a sibling hive log is insufficient.
function Get-IRFileConditionResult {
    param($Context,$Condition,[object[]]$Log,[object[]]$Acquisition)
    $name=[string]$Condition.Name;$required=[bool]$Condition.Required
    $itemId=[string]$Condition.ItemId;$itemPattern=[string]$Condition.LogItemPattern
    $sourcePattern=[string](Get-IRConditionSetting $Condition SourcePattern '*')
    $outputPattern=[string]$Condition.OutputPattern
    $minimum=[int](Get-IRConditionSetting $Condition MinimumCount 1)
    $minBytes=[long](Get-IRConditionSetting $Condition MinimumBytes 1)
    if ($minimum -lt 1 -or $minBytes -lt 0) {throw ('Invalid evidence bound: '+$name)}
    $found=@($Log | Where-Object {$_.ItemId -eq $itemId -and $_.ItemName -like $itemPattern -and $_.Source -like $sourcePattern})
    if (-not $found.Count) {ConvertTo-IREvidenceResult $name $required 'host' $sourcePattern MISSING @() @() 'No matching source collection item.';return}
    foreach ($group in @($found | Group-Object Source)) {
        $matched=@($Acquisition | Where-Object {$_.ItemId -eq $itemId -and $_.OutputFile -like $outputPattern -and (Test-IRAcquisitionBinding $_ $group.Name $group.Group)})
        $usable=@($matched | Where-Object {$_.Status -in 'SUCCESS','PARTIAL' -and (Test-IREvidenceFile $Context $_.OutputFile $minBytes)} | Sort-Object OutputFile -Unique)
        $status=if ($usable.Count -lt $minimum) {'MISSING'} elseif (@($usable | Where-Object {$_.Status -eq 'PARTIAL'}).Count -or @($group.Group | Where-Object {$_.Status -notin 'SUCCESS','EMPTY'}).Count) {'REVIEW'} else {'COLLECTED'}
        ConvertTo-IREvidenceResult $name $required $group.Name $group.Name $status $matched $usable ('Expected output='+$outputPattern+'; minimum files='+$minimum+'; minimum bytes='+$minBytes)
    }
}
# Combine item requirements with source-bound acquired-file conditions.
function Get-IREvidenceConditionResult {
    param($Context,[object[]]$Log)
    Get-IRRequiredEvidenceResult -Context $Context -Log $Log
    if (-not $Context.Config.PSObject.Properties['EvidenceConditions']) {return}
    $acquisition=@(Import-Csv -LiteralPath (Join-Path $Context.OutputRoot '80_report\acquisition.csv'))
    $seen=@{}
    foreach ($condition in @($Context.Config.EvidenceConditions)) {
        if (-not $condition.Name -or $seen.ContainsKey($condition.Name)) {throw 'Evidence condition names must be nonempty and unique.'};$seen[$condition.Name]=$true
        if ($condition.Required -isnot [bool]) {throw ('Required must be a JSON boolean: '+$condition.Name)}
        if ($condition.Kind -ne 'File') {throw ('Unsupported evidence condition Kind: '+$condition.Kind)}
        $fields=@('ItemId','LogItemPattern','OutputPattern')
        foreach ($field in $fields) {
            if (-not $condition.PSObject.Properties[$field] -or [string]::IsNullOrWhiteSpace([string]$condition.$field)) {throw ('Missing evidence setting '+$field+': '+$condition.Name)}
        }
        Get-IRFileConditionResult $Context $condition $Log $acquisition
    }
}
# Collection status is frozen before hashing; finalization failure always overrides it at the entry point.
function Get-IRCollectionState {
    param($Context,[object[]]$Log)
    $usable=@($Log | Where-Object {
        $_.ItemId -match '^FR-0[2-7]$' -and $_.Status -in 'SUCCESS','EMPTY','PARTIAL' -and $_.OutputFile -and
        ((Test-IREvidenceFile $Context $_.OutputFile) -or ([long]$_.RecordCount -gt 0 -and [IO.Directory]::Exists((Join-Path $Context.OutputRoot $_.OutputFile))))
    })
    if (-not $usable.Count) {return 'FAILED'}
    # Default has no scenario targets; its intentionally disabled empty module is optional.
    $disabled=@($Context.DisabledModules | Where-Object {
        $_ -ne '23_ScenarioArtifacts' -or -not $Context.Config.PSObject.Properties['ScenarioArtifacts'] -or @($Context.Config.ScenarioArtifacts.Targets).Count -gt 0
    })
    if (@($Log | Where-Object {$_.Status -in 'FAILED','PARTIAL'}).Count -or $disabled.Count -or @($Context.RequiredEvidence | Where-Object {$_.Required -and $_.Status -in 'MISSING','REVIEW'}).Count) {return 'PARTIAL'}
    return 'COMPLETE'
}

# Enumerate only the output tree; unexpected junctions are fatal rather than silently un-hashed.
function Get-IRFinalFile {
    param([string]$Root)
    $stack=New-Object System.Collections.Generic.Stack[string];$stack.Push($Root)
    while ($stack.Count) {
        $directory=New-Object IO.DirectoryInfo ((ConvertTo-IRLongPath -Path $stack.Pop()))
        foreach ($entry in $directory.GetFileSystemInfos()) {
            if (($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {throw ('Reparse point in evidence output: '+$entry.FullName)}
            if ($entry -is [IO.DirectoryInfo]) {$stack.Push($entry.FullName)} else {$entry}
        }
    }
}
# Hash acquired copies and generated files, never imply source/copy equality for live exports.
function Export-IREvidenceHash {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][pscustomobject]$Context)
    $root=$Context.OutputRoot.TrimEnd('\','/')
    $manifest=Resolve-IROutputPath -RelativePath '80_report\evidence_hashes.csv'
    if ([IO.File]::Exists($manifest)) {throw 'Hash manifest already exists; finalized evidence cannot be overwritten.'}
    $acquisition=@(Import-Csv -LiteralPath (Resolve-IROutputPath '80_report\acquisition.csv'))
    $sources=@{};foreach ($row in $acquisition) {$sources[$row.OutputFile]=[string]$row.SourcePath}
    $rows=New-Object System.Collections.Generic.List[object];$sequence=0;$failed=0
    foreach ($file in @(Get-IRFinalFile -Root $root | Sort-Object FullName)) {
        if ($file.FullName -eq $manifest) {continue}
        $relative=(ConvertFrom-IRLongPath $file.FullName).Substring($root.Length+1).Replace('/','\')
        $source=if ($sources.ContainsKey($relative)) {$sources[$relative]} else {'Generated:'+ $relative}
        $sequence++;$status='SUCCESS';$hash='';$size=0
        try {
            $digest=Get-IRFileDigest -Path $file.FullName
            $size=$digest.SizeBytes;$hash=$digest.SHA256
        } catch {$status='FAILED';$failed++;$size=$file.Length;Write-Warning ('Hash failed: '+$relative+' / '+$_.Exception.Message)}
        $rows.Add([pscustomobject][ordered]@{
            EvidenceId=('EV-{0}-{1}-{2}-{3:D6}' -f $Context.StartTime.ToString('yyyyMMdd'),$Context.HostName,($Context.RunId -split '_')[-1],$sequence)
            CaseId=$Context.CaseId;HostName=$Context.HostName;Operator=$Context.Operator;SourcePath=$source
            OutputFile=$relative;SizeBytes=$size;SHA256=$hash;HashTime_UTC=(Get-IRUtcNow);Status=$status
        })
    }
    [void](Export-IRReportCsv -RelativePath '80_report\evidence_hashes.csv' -Columns @('EvidenceId','CaseId','HostName','Operator','SourcePath','OutputFile','SizeBytes','SHA256','HashTime_UTC','Status') -Rows $rows.ToArray())
    if ($failed) {throw "$failed evidence files could not be hashed. See FAILED rows in evidence_hashes.csv; do not treat the run as integrity-complete."}
}
function Invoke-IRModule {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][pscustomobject]$Context)
    $start=Get-IRUtcNow
    $logPath=Resolve-IROutputPath '80_report\collection_log.csv'
    $log=@(Import-Csv -LiteralPath $logPath)
    $memory=@($log | Where-Object {$_.ItemName -eq 'physical_memory'})
    if (-not $Context.MemoryReason -and $memory.Count) {$Context.MemoryReason=($memory | ForEach-Object {"$($_.Status): $($_.Reason)"}) -join ' / '}
    $Context.RequiredEvidence=@(Get-IREvidenceConditionResult -Context $Context -Log $log)
    $Context.CollectionStatus=Get-IRCollectionState -Context $Context -Log $log
    $Context.ExitCode=@{COMPLETE=0;PARTIAL=2;FAILED=1}[$Context.CollectionStatus]
    $Context.EndTime_UTC=Get-IRUtcNow
    & {param($path,$ctx) . $path;Export-IRCaseInfo -Context $ctx} (Join-Path $Context.RepoRoot 'modules\00_Case.ps1') $Context
    Write-IRCollectionLog -ItemId 'TR-03' -ItemName 'report_finalization' -Source '80_Report' -StartTime_UTC $start -EndTime_UTC (Get-IRUtcNow) -Status 'SUCCESS' -RecordCount 1 -Reason 'Report files finalized before hashing; final hash status is in evidence_hashes.csv.' -OutputFile '80_report\summary.txt'
    $log=@(Import-Csv -LiteralPath $logPath)
    $lines=New-Object System.Collections.Generic.List[string]
    $lines.Add(('Case={0}; Run={1}; Host={2}; Role={3}; Profile={4}; Operator={5}; Version={6}' -f $Context.CaseId,$Context.RunId,$Context.HostName,$Context.HostRole,$Context.Profile,$Context.Operator,$Context.ScriptVersion))
    $lines.Add(('Start UTC={0}; End UTC={1}' -f $Context.StartTime_UTC,$Context.EndTime_UTC))
    $lines.Add(('CollectionStatus={0}; ExitCode={1} (pre-hash; any finalization/hash failure overrides overall status to FAILED/1)' -f $Context.CollectionStatus,$Context.ExitCode))
    $lines.Add('Memory: '+$Context.MemoryReason)
    if ($Context.DisabledModules.Count) {$lines.Add('Modules disabled by config: '+($Context.DisabledModules -join ', '))}
    foreach ($row in @($log | Where-Object {$_.Reason -match '^(WARNING:|SKIP MEMORY:|STOP:)'})) {$lines.Add($row.ItemName+': '+$row.Reason)}
    foreach ($status in 'SUCCESS','EMPTY','ABSENT','UNSUPPORTED','PARTIAL','FAILED') {$lines.Add(('{0}: {1}' -f $status,@($log | Where-Object {$_.Status -eq $status}).Count))}
    $lines.Add('Required evidence (MISSING/REVIEW requires follow-up; no compromise verdict):')
    foreach ($item in $Context.RequiredEvidence) {$lines.Add(('{0}: {1}; Required={2}; Target={3}; Source={4}; Acquired={5}; Outputs={6}; {7}' -f $item.Requirement,$item.Status,$item.Required,$item.Target,$item.SourcePath,$item.AcquiredItems,($item.OutputFiles -join '|'),$item.Reason))}
    $lines.Add('Non-success collection items:')
    foreach ($row in @($log | Where-Object {$_.Status -in 'FAILED','PARTIAL','ABSENT','UNSUPPORTED'})) {$lines.Add(('{0}: {1}; {2}' -f $row.ItemName,$row.Status,$row.Reason))}
    $lines.Add('Hashes: acquired COPY bytes only; Generated: sources identify query/report files. No source-hash equivalence asserted.')
    $lines.Add('evidence_hashes.csv is written last, excludes itself, and records hash failures. No hashed file is changed afterward.')
    [void](Export-IRText -RelativePath '80_report\summary.txt' -Text (($lines.ToArray() -join "`r`n")+"`r`n"))
    Complete-IRLog
    Export-IREvidenceHash -Context $Context
}
