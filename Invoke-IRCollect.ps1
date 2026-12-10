#Requires -Version 5.1
<# One entry point; evidence is written under explicit OutputPath. WinPmem extracts its driver in Windows Temp. #>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$CaseId,
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$Operator,
    [Alias('Profile')][ValidateSet('Default','PC','DC')][string]$CollectionProfile='Default',
    [Parameter(Mandatory=$true)][ValidateNotNullOrEmpty()][string]$OutputPath,
    [switch]$SkipMemory
)
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
try {
if ($SkipMemory -and $CollectionProfile -ne 'Default') {
    throw "-SkipMemory conflicts with the required physical memory image for profile $CollectionProfile."
}
foreach ($m in 'Log','Tools','Common','Precheck') { Import-Module (Join-Path $PSScriptRoot "lib\$m.psm1") -Force -DisableNameChecking }
$config=Get-IRConfig -Name Collect -RepoRoot $PSScriptRoot -Profile $CollectionProfile
$tools=Get-IRConfig -Name Tools -RepoRoot $PSScriptRoot
$precheck=Test-IRPrerequisite -OutputPath $OutputPath -Profile $CollectionProfile -Config $config -ToolsConfig $tools -RepoRoot $PSScriptRoot
foreach ($check in $precheck.Results) {
    if (-not $check.Passed) { Write-Warning ('{0} [{1}]: {2}' -f $check.Check,$check.Action,$check.Detail) }
}
if (-not $precheck.CanContinue) { throw 'Precheck failed. Collection has not started; no fallback output path was used.' }
$ctx=New-IRContext -OutputPath $OutputPath -CaseId $CaseId -Operator $Operator -Profile $CollectionProfile -RepoRoot $PSScriptRoot -Config $config -Precheck $precheck
Write-IRPrecheckLog -Precheck $precheck
$runtime=New-IROutputDirectory -RelativePath '80_report\runtime'
if (-not $runtime) { throw 'Cannot create output-only runtime temporary directory.' }
$previousTemp=@{TEMP=$env:TEMP;TMP=$env:TMP;TMPDIR=$env:TMPDIR}
try {
    $env:TEMP=$runtime;$env:TMP=$runtime;$env:TMPDIR=$runtime
# Capture physical memory immediately after case metadata, before other acquisition modules.
$moduleNames=@('00_Case','30_Memory','10_Volatile','20_EventAutorun','21_NtfsRegistry','22_Activity','23_ScenarioArtifacts')
foreach ($name in $moduleNames) {
    $start=Get-IRUtcNow
    $enabled=$config.Modules.PSObject.Properties[$name]
    if ($name -eq '30_Memory' -and (-not $enabled -or -not $enabled.Value -or $SkipMemory -or $precheck.SkipMemory)) {
        if ($config.Memory.ExternalAcquisition) { $ctx.MemoryReason=[string]$config.Memory.Reason }
        elseif ($SkipMemory) { $ctx.MemoryReason='Excluded by collection option -SkipMemory; no acquisition verified.' }
        elseif ($precheck.SkipMemory) { $ctx.MemoryReason='Excluded because output free space is insufficient or unknown; no acquisition verified.' }
        else { $ctx.MemoryReason='Excluded by collection configuration; no acquisition verified.' }
        $status=if ($config.Memory.ExternalAcquisition -or $SkipMemory -or (-not $enabled.Value)) {'UNSUPPORTED'} else {'FAILED'}
        Write-IRCollectionLog -ItemId 'FR-03' -ItemName 'physical_memory' -Source 'PhysicalMemory' -StartTime_UTC $start -EndTime_UTC (Get-IRUtcNow) -Status $status -RecordCount 0 -Reason $ctx.MemoryReason
        continue
    }
    if (-not $enabled -or -not $enabled.Value) {
        $ctx.DisabledModules+=@($name)
        Write-IRCollectionLog -ItemId 'TR-03' -ItemName $name -Source 'config.Modules' -StartTime_UTC $start -EndTime_UTC (Get-IRUtcNow) -Status 'UNSUPPORTED' -RecordCount 0 -Reason 'module disabled by config (development only)'
        continue
    }
    try {
        # Same-named module entry points/helpers disappear when this child scope returns.
        & {
            param($file,$context,$moduleName)
            . $file
            switch ($moduleName) {
                '10_Volatile' { Invoke-IRVolatile -OutputPath $context.OutputRoot }
                '30_Memory' { Invoke-IRMemory }
                default { Invoke-IRModule -Context $context }
            }
        } (Join-Path $PSScriptRoot ("modules\$name.ps1")) $ctx $name
    }
    catch {
        Write-IRCollectionLog -ItemId 'TR-03' -ItemName $name -Source $name -StartTime_UTC $start -EndTime_UTC (Get-IRUtcNow) -Status 'FAILED' -RecordCount 0 -Reason $_.Exception.Message
        Write-Warning ("Module $name failed; remaining modules continue: "+$_.Exception.Message)
    }
}

}
finally {
    $env:TEMP=$previousTemp.TEMP;$env:TMP=$previousTemp.TMP;$env:TMPDIR=$previousTemp.TMPDIR
    try { Remove-Item -LiteralPath $runtime -Recurse -Force -ErrorAction Stop }
    catch {
        $now=Get-IRUtcNow
        Write-IRCollectionLog -ItemId 'TR-03' -ItemName 'runtime_cleanup' -Source $runtime -StartTime_UTC $now -EndTime_UTC $now -Status PARTIAL -RecordCount 0 -Reason $_.Exception.Message
    }
}
# Finalization is mandatory: finalize system/logs/summary, then hash all final files; never log after hashing.
& { param($file,$context) . $file; Invoke-IRModule -Context $context } (Join-Path $PSScriptRoot 'modules\80_Report.ps1') $ctx
Write-Information ('OverallStatus={0}; ExitCode={1}; Output={2}' -f $ctx.CollectionStatus,$ctx.ExitCode,$ctx.OutputRoot) -InformationAction Continue
$ctx.OutputRoot
exit $ctx.ExitCode
}
catch {
    # Console/exit code only: never modify frozen report/log files after hash failure.
    Write-Warning ('OverallStatus=FAILED; ExitCode=1; '+$_.Exception.Message)
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
