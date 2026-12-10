#Requires -Version 5.1
# Create/update the documented system.json. Final update happens before evidence hashing.
function Export-IRCaseInfo {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][pscustomobject]$Context)
    if ($null -eq $Context.SystemInfo) {
        $os=$null;$cv=$null;$problems=New-Object System.Collections.Generic.List[string]
        try { $os=if ($Context.Precheck) {$Context.Precheck.Environment.OS} else {Get-CimInstance Win32_OperatingSystem -ErrorAction Stop} }
        catch {$problems.Add($_.Exception.Message)}
        try {$cv=Get-ItemProperty -LiteralPath 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop}
        catch {$problems.Add($_.Exception.Message)}
        $edition='';$version='';$build='';$boot=$null
        if ($os) {$edition=[string]$os.Caption;$build=[string]$os.BuildNumber;$boot=ConvertTo-IRDateTime -Value $os.LastBootUpTime}
        if ($cv) {
            if ($cv.PSObject.Properties['EditionID']) {$edition=[string]$cv.EditionID}
            if ($cv.PSObject.Properties['DisplayVersion']) {$version=[string]$cv.DisplayVersion}
            if ($cv.PSObject.Properties['UBR']) {$build+='.'+[string]$cv.UBR}
        }
        $Context.SystemInfo=[pscustomobject][ordered]@{
            CaseId=$Context.CaseId;RunId=$Context.RunId;ScriptVersion=$Context.ScriptVersion
            Operator=$Context.Operator;HostName=$Context.HostName;HostRole=$Context.HostRole;Profile=$Context.Profile
            Edition=$edition;Version=$version;Build=$build
            SystemTime_UTC=(Get-IRUtcNow);SystemTime_Local=(ConvertTo-IRLocalString -DateTime ([DateTime]::Now))
            TimeZone=[pscustomobject]@{Id=[TimeZoneInfo]::Local.Id;UtcOffset=[TimeZoneInfo]::Local.GetUtcOffset([DateTime]::Now).ToString()}
            BootTime_UTC=(ConvertTo-IRUtcString -DateTime $boot)
            BootTime_Local=$(if ($boot) {ConvertTo-IRLocalString -DateTime $boot} else {''})
            CollectStart_UTC=$Context.StartTime_UTC;CollectStart_Local=(ConvertTo-IRLocalString -DateTime $Context.StartTime)
            CollectEnd_UTC='';CollectEnd_Local='';Tools=@();ToolPrechecks=@()
            MemoryAcquisition=[pscustomobject]@{ExternalPlanned=[bool]$Context.Config.Memory.ExternalAcquisition;ExternalVerified=$false;Completed=$false;Reason=''}
            CollectionStatus='FAILED';CollectionExitCode=1;IntegrityStatus='REQUIRES_FINAL_MANIFEST_VERIFICATION'
            RequiredEvidence=@();MetadataWarnings=@($problems.ToArray())
        }
    }
    $system=$Context.SystemInfo
    $system.Tools=@(Get-IRToolUsage)
    if ($Context.Precheck) {$system.ToolPrechecks=@($Context.Precheck.Results | Where-Object {$_.Check -like 'tool_*'})}
    $system.MemoryAcquisition.Reason=$Context.MemoryReason
    $memoryMeta=Resolve-IROutputPath -RelativePath '30_memory\memory_meta.json'
    if (-not $system.MemoryAcquisition.ExternalPlanned -and [IO.File]::Exists($memoryMeta)) {
        $memory=[IO.File]::ReadAllText($memoryMeta) | ConvertFrom-Json -ErrorAction Stop
        $system.MemoryAcquisition.Completed=[bool]$memory.Completed
    }
    $system.CollectionStatus=$Context.CollectionStatus
    $system.CollectionExitCode=$Context.ExitCode
    $system.RequiredEvidence=@($Context.RequiredEvidence)
    if ($Context.EndTime_UTC) {
        $system.CollectEnd_UTC=$Context.EndTime_UTC
        $system.CollectEnd_Local=ConvertTo-IRLocalString -DateTime ([DateTime]::Parse($Context.EndTime_UTC,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::RoundtripKind))
    }
    if (-not (Export-IRJson -RelativePath '00_case\system.json' -InputObject $system)) {throw 'Cannot save system.json.'}
}
function Invoke-IRModule {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter','Context',Justification='Consumed by the synchronous collection-item script block.')]
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][pscustomobject]$Context)
    Invoke-IRCollectionItem -ItemId 'FR-01' -ItemName 'system' -Source 'CIM / registry / local clock' -ScriptBlock {
        Export-IRCaseInfo -Context $Context
        $status=if ($Context.SystemInfo.MetadataWarnings.Count) {'PARTIAL'} else {'SUCCESS'}
        @{Status=$status;RecordCount=1;Reason=($Context.SystemInfo.MetadataWarnings -join ' / ');OutputFile='00_case\system.json'}
    }
}
