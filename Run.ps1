#Requires -Version 5.1
<#
.SYNOPSIS
Starts SkyLogis collection on SKY-PC01 or SKY-DC01 from VMware Shared Folders.
.PARAMETER CaseId
Incident ID. Prompts for it when omitted.
.PARAMETER Test
Runs the same collector with an automatically generated lab case ID.
#>
[CmdletBinding(DefaultParameterSetName = 'Incident')]
param(
    [Parameter(ParameterSetName = 'Incident')]
    [string]$CaseId,

    [Parameter(Mandatory = $true, ParameterSetName = 'Test')]
    [switch]$Test
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$verificationStatus = 'NOT_RUN'

try {
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or
        $PSVersionTable.PSVersion.Major -ne 5 -or
        $PSVersionTable.PSVersion.Minor -ne 1 -or
        -not [Environment]::Is64BitProcess) {
        throw 'Run this launcher in 64-bit Windows PowerShell 5.1.'
    }

    $hostName = $env:COMPUTERNAME
    $profileName = switch ($hostName) {
        'SKY-PC01' { 'PC' }
        'SKY-DC01' { 'DC' }
        default { throw "Unsupported SkyLogis Windows VM: $hostName. Use SKY-PC01 or SKY-DC01." }
    }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'Start Windows PowerShell as administrator before running the launcher.'
        }
        $operator = $identity.Name
    }
    finally {
        $identity.Dispose()
    }
    if ([string]::IsNullOrWhiteSpace($operator)) { throw 'Unable to determine the current Windows identity.' }

    $outputPath = '\\vmware-host\Shared Folders\IR-Windows-Evidence'
    $collector = Join-Path $PSScriptRoot 'Invoke-IRCollect.ps1'
    $verifier = Join-Path $PSScriptRoot 'tests\Verify-Evidence.ps1'
    $rawCopy = Join-Path $PSScriptRoot 'tools\bin\RawCopy64.exe'
    if (-not (Test-Path -LiteralPath $outputPath -PathType Container)) {
        throw "VMware evidence share is unavailable: $outputPath"
    }
    foreach ($requiredFile in @($collector, $verifier)) {
        if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
            throw "The shared collector checkout is incomplete: $requiredFile"
        }
    }
    if (-not (Test-Path -LiteralPath $rawCopy -PathType Leaf)) {
        if ($Test) { throw 'RawCopy is missing. Prepare it from the Windows host before a final test.' }
        Write-Warning 'RawCopy is missing. The collector will still try to preserve other evidence.'
    }

    if ($Test) {
        $stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ', [Globalization.CultureInfo]::InvariantCulture)
        $suffix = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $CaseId = "LAB-$profileName-$stamp-$suffix"
    }
    elseif (-not $PSBoundParameters.ContainsKey('CaseId')) {
        $CaseId = Read-Host 'Incident ID'
    }
    if ($CaseId -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9-]{0,63}\z') {
        throw 'Use a 1–64 character incident ID starting with a letter or digit and containing only letters, digits, or hyphens.'
    }

    "case_id=$CaseId"
    "vm=$hostName"
    "profile=$profileName"
    "operator=$operator"
    $collectorStdout = @()
    $powerShell = Join-Path $PSHOME 'powershell.exe'
    & $powerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $collector -CaseId $CaseId -Operator $operator -Profile $profileName -OutputPath $outputPath |
        Tee-Object -Variable collectorStdout
    $collectorExit = $LASTEXITCODE
    "collector_exit=$collectorExit"

    # Select the directory reported by this process. A previous run can share the incident ID.
    $resultPrefix = Join-Path $outputPath ('{0}_{1}_' -f $CaseId, $hostName)
    $resultPattern = '^' + [regex]::Escape($resultPrefix) + '[0-9]{8}T[0-9]{6}Z$'
    $resultPaths = @($collectorStdout | Where-Object { $_ -match $resultPattern } | Select-Object -Unique)
    if ($collectorExit -notin 0, 2) {
        'verification_status=NOT_RUN'
        Write-Warning "Collection did not finish. Preserve any remaining evidence under $outputPath."
        exit $collectorExit
    }
    if ($resultPaths.Count -ne 1 -or -not (Test-Path -LiteralPath $resultPaths[0] -PathType Container)) {
        throw "The collector did not report a unique result directory under $outputPath."
    }
    $resultPath = $resultPaths[0]
    "result_dir=$resultPath"
    Get-Content -LiteralPath (Join-Path $resultPath '80_report\summary.txt')
    $verificationStatus = 'FAILED'
    & $verifier -Root $resultPath
    $manifest = Join-Path $resultPath '80_report\evidence_hashes.csv'
    $manifestHash = (Get-FileHash -LiteralPath $manifest -Algorithm SHA256).Hash
    "manifest_sha256=$manifestHash"
    'verification_status=PASS'
    exit $collectorExit
}
catch {
    "verification_status=$verificationStatus"
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
