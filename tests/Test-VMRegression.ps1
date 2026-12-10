#Requires -Version 5.1
# Harmless regression: provider/native boundaries are mocked, output bytes are real.
[CmdletBinding()]
param()
Set-StrictMode -Version 2.0
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
$work=Join-Path $PSScriptRoot ('.work/'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$previousOS=$env:OS
try {
    foreach ($m in 'Log','Tools','Common','Precheck') {Import-Module (Join-Path $repo "lib/$m.psm1") -Force -DisableNameChecking}
    function Assert-True {param([bool]$Condition,[string]$Message) if (-not $Condition) {throw $Message}}
    $cfg=Get-IRConfig -Name Collect -RepoRoot $repo -Profile DC
    $ctx=New-IRContext -OutputPath $work -CaseId 'VM-REGRESSION' -RepoRoot $repo -Config $cfg
    # Exercise the actual Desktop-compatible stream-copy route, with a mocked ADS provider.
    # No actual Windows source, NTFS ADS or HGFS is accessed on a Mac.
    & (Get-Module Common) {
        param($outputRoot)
        $env:OS='Windows_NT'
        $fixtureMode='bytes'; [byte[]]$payload=0..255
        function Get-Content {
            [CmdletBinding()]
            param($LiteralPath,$Stream,$ReadCount,$TotalCount,[switch]$AsByteStream,$Encoding)
            if ($LiteralPath -ne 'C:\fixture [1].txt' -or $Stream -ne 'Zone.Identifier' -or $ReadCount -ne 0) {throw 'Wrong ADS provider arguments'}
            if ($PSVersionTable.PSVersion.Major -ge 6) {if (-not $AsByteStream) {throw 'Byte mode missing'}}
            elseif ($Encoding -ne 'Byte') {throw 'Desktop byte encoding missing'}
            if ($fixtureMode -eq 'missing') {throw [IO.FileNotFoundException]'mock absent stream'}
            if ($fixtureMode -eq 'denied') {throw [UnauthorizedAccessException]'mock denied stream'}
            if ($TotalCount -ne 1048577) {throw 'Read bound missing'}
            return ,$payload
        }
        foreach ($fixtureMode in 'bytes','empty','limit','oversize','missing','denied') {
            switch ($fixtureMode) {
                bytes {[byte[]]$payload=0..255}
                empty {[byte[]]$payload=@()}
                limit {$payload=New-Object byte[] 1048576}
                oversize {$payload=New-Object byte[] 1048577}
            }
            $relative='23_scenario_artifacts/'+$fixtureMode+'.Zone.Identifier'
            $copy=Copy-IRFile -SourcePath 'C:\fixture [1].txt:Zone.Identifier' -OriginalName Zone.Identifier -RelativeDestination $relative -ItemId FR-07 -MaxBytes 1MB
            $dest=Resolve-IROutputPath $relative
            if ($fixtureMode -in 'bytes','empty','limit') {
                if (-not $copy.Success -or $copy.Method -ne 'FileCopy') {throw ('ADS copy failed: '+$fixtureMode+' '+$copy.Message)}
                [byte[]]$actual=[IO.File]::ReadAllBytes($dest)
                if ([Convert]::ToBase64String($actual) -ne [Convert]::ToBase64String($payload)) {throw 'ADS bytes changed'}
            } else {
                if ($copy.Success -or [IO.File]::Exists($dest)) {throw ('Invalid ADS retained: '+$fixtureMode)}
                if ($fixtureMode -eq 'missing' -and $copy.ErrorCode -ne 'NotFound') {throw 'ADS absence not distinguished'}
                if ($fixtureMode -eq 'denied' -and $copy.ErrorCode -ne 'AccessDenied') {throw 'ADS denial hidden as absence'}
            }
        }
    } $ctx.OutputRoot
    $env:OS=$previousOS
    . (Join-Path $repo 'modules/10_Volatile.ps1')
    foreach ($state in 'Incomplete','Unreachable','Permanent','Reachable') {
        $record=[pscustomobject]@{IPAddress='127.0.0.1';LinkLayerAddress='';State=$state}
        Assert-True (-not (Test-IRVolatileRequiredMissing arp MACAddress $record '')) 'Valid empty neighbor address failed'
    }
    Assert-True (Test-IRVolatileRequiredMissing arp MACAddress ([pscustomobject]@{IPAddress='127.0.0.1'}) '') 'Missing provider property hidden'
    Assert-True (Test-IRVolatileRequiredMissing arp IPAddress ([pscustomobject]@{LinkLayerAddress=''}) '') 'Missing IP hidden'
    Assert-True (Test-IRVolatileRequiredMissing processes PID ([pscustomobject]@{}) '') 'Other required fields weakened'
    # Predefine the native type: actual Reflection.Emit/PInvoke construction is NOT tested.
    # This verifies UInt64 variables, positive/unknown return handling and >4GiB only.
    Add-Type -TypeDefinition @'
namespace IRCollector {
    public static class DiskSpace {
        public static bool Available = true;
        public static bool GetDiskFreeSpaceEx(string path, out ulong available, out ulong total, out ulong free) {
            available=8589934592; total=17179869184; free=available; return Available;
        }
    }
}
'@
    Assert-True ((Get-IROutputFreeSpace -Path 'C:\fixture') -eq [UInt64]8589934592) 'UInt64 free space failed'
    [IRCollector.DiskSpace]::Available=$false
    Assert-True ($null -eq (Get-IROutputFreeSpace -Path 'C:\fixture')) 'Unknown free space treated as zero/success'
    'PASS: ADS byte/empty/1MiB/oversize/missing/denied; neighbor required values; UInt64 capacity. Windows provider/native calls mocked.'
} finally {
    $env:OS=$previousOS
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
