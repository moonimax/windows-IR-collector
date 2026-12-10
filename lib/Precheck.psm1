#Requires -Version 5.1
# Read-only checks; the write probe stays inside the explicit output directory.
Set-StrictMode -Version 2.0
$script:SupportedBuilds = @{19045='Windows 10 22H2';20348='Windows Server 2022';22631='Windows 11 23H2';26100='Windows 11 24H2'}
function Get-PrecheckUtcNow { [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ',[Globalization.CultureInfo]::InvariantCulture) }
# Build a check result before the case directory exists.
function ConvertTo-PrecheckResult {
    param([string]$Check,[string]$Source,[bool]$Passed,[string]$Action,[string]$Detail,[string]$Start)
    if ($Passed) { $Action='None' }
    [pscustomobject]@{Check=$Check;Source=$Source;Passed=$Passed;Action=$Action;Detail=$Detail;StartTime_UTC=$Start;EndTime_UTC=(Get-PrecheckUtcNow)}
}
# Resolve an elevated-session mapped drive; never map a drive or supply credentials.
function Get-IRNetworkOutputPath {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)
    if ($Path.StartsWith('\\') -and -not $Path.StartsWith('\\?\') -and -not $Path.StartsWith('\\.\')) { return $Path }
    if ($Path -match '^([A-Za-z]):\\') {
        $drive=Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='{0}:'" -f $Matches[1]) -ErrorAction Stop
        if ($drive -and [int]$drive.DriveType -eq 4 -and $drive.ProviderName) { return ([string]$drive.ProviderName).TrimEnd('\')+$Path.Substring(2) }
    }
    return ''
}
# UNC/HGFS free space, null means unknown rather than zero bytes.
function Get-IROutputFreeSpace {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)
    if (-not ('IRCollector.DiskSpace' -as [type])) {
        # Reflection.Emit avoids Windows PowerShell CodeDOM temporary source files on the VM disk.
        $name=New-Object Reflection.AssemblyName ('IRCollectorNative'+[guid]::NewGuid().ToString('N'))
        $assembly=if ($PSVersionTable.PSEdition -eq 'Desktop') {
            [AppDomain]::CurrentDomain.DefineDynamicAssembly($name,[Reflection.Emit.AssemblyBuilderAccess]::Run)
        } else {[Reflection.Emit.AssemblyBuilder]::DefineDynamicAssembly($name,[Reflection.Emit.AssemblyBuilderAccess]::Run)}
        $module=$assembly.DefineDynamicModule('Native')
        $builder=$module.DefineType('IRCollector.DiskSpace',[Reflection.TypeAttributes]'Public,Abstract,Sealed')
        $parameters=[Type[]]@([string],[UInt64].MakeByRefType(),[UInt64].MakeByRefType(),[UInt64].MakeByRefType())
        $method=$builder.DefinePInvokeMethod('GetDiskFreeSpaceEx','kernel32.dll',[Reflection.MethodAttributes]'Public,Static,PinvokeImpl',[Reflection.CallingConventions]::Standard,[bool],$parameters,[Runtime.InteropServices.CallingConvention]::Winapi,[Runtime.InteropServices.CharSet]::Unicode)
        $method.SetImplementationFlags([Reflection.MethodImplAttributes]::PreserveSig)
        [void]$builder.CreateType()
    }
    [UInt64]$available=0;[UInt64]$total=0;[UInt64]$free=0
    if ([IRCollector.DiskSpace]::GetDiskFreeSpaceEx($Path.TrimEnd('\')+'\',[ref]$available,[ref]$total,[ref]$free)) { return $available }
    return $null
}
# Return fatal/warning results without running tools, changing policies or creating a case.
function Test-IRPrerequisite {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][AllowEmptyString()][string]$OutputPath,
        [Alias('Profile')][ValidateSet('Default','PC','DC')][string]$CollectionProfile='Default',
        [object]$Config,[object]$ToolsConfig,[string]$RepoRoot='')
    $results=New-Object System.Collections.Generic.List[object]
    $environment=[pscustomobject]@{HostRole='Unknown';OS=$null;ComputerSystem=$null;IsDomainController=$false}
    $memoryEnabled=$true;$networkRequired=$CollectionProfile -ne 'Default';$minimumFree=[long]1GB
    if ($Config) {
        $memoryEnabled=[bool]$Config.Modules.'30_Memory'
        if ($Config.PSObject.Properties['Output']) { $networkRequired=[bool]$Config.Output.RequireNetworkPath;$minimumFree=[long]$Config.Output.MinimumFreeBytes }
    }
    $start=Get-PrecheckUtcNow
    try {
        $principal=New-Object Security.Principal.WindowsPrincipal ([Security.Principal.WindowsIdentity]::GetCurrent())
        $admin=$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $results.Add((ConvertTo-PrecheckResult 'admin' 'WindowsPrincipal' $admin 'Stop' 'Elevated administrator token required.' $start))
    } catch { $results.Add((ConvertTo-PrecheckResult 'admin' 'WindowsPrincipal' $false 'Stop' $_.Exception.Message $start)) }
    $start=Get-PrecheckUtcNow
    $engineOk=[Environment]::Is64BitProcess -and $PSVersionTable.PSEdition -eq 'Desktop' -and $PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1
    $results.Add((ConvertTo-PrecheckResult 'powershell_x64' 'PSVersionTable / Environment' $engineOk 'Stop' 'Requires 64-bit Windows PowerShell 5.1 Desktop (not pwsh or x86).' $start))
    $start=Get-PrecheckUtcNow
    try {
        $os=Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $cs=Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $environment.OS=$os;$environment.ComputerSystem=$cs
        $build=[int]$os.BuildNumber;$server=[int]$os.ProductType -ne 1
        $architecture=[Environment]::Is64BitOperatingSystem -and $env:PROCESSOR_ARCHITECTURE -eq 'AMD64'
        $results.Add((ConvertTo-PrecheckResult 'os_x64' 'CIM / PROCESSOR_ARCHITECTURE' $architecture 'Stop' ([string]$os.OSArchitecture+' / '+$env:PROCESSOR_ARCHITECTURE) $start))
        $supported=$script:SupportedBuilds.ContainsKey($build) -and (($build -eq 20348 -and $server) -or ($build -ne 20348 -and -not $server))
        $results.Add((ConvertTo-PrecheckResult 'os_build' 'Win32_OperatingSystem' $supported 'Warn' ('{0}; build={1}; ProductType={2}' -f $os.Caption,$build,$os.ProductType) $start))
        $roleDc=[int]$cs.DomainRole -in 4,5;$productDc=[int]$os.ProductType -eq 2
        $ntds=Get-Service -Name NTDS -ErrorAction SilentlyContinue
        $environment.IsDomainController=$roleDc -and $productDc
        $environment.HostRole=if ($environment.IsDomainController) {'DC'} elseif ($server) {'Server'} else {'PC'}
        $match=($roleDc -eq $productDc) -and ($CollectionProfile -eq 'Default' -or ($CollectionProfile -eq 'DC' -and $environment.IsDomainController -and $null -ne $ntds) -or ($CollectionProfile -eq 'PC' -and -not $server -and -not $roleDc))
        $results.Add((ConvertTo-PrecheckResult 'host_role' 'DomainRole / ProductType / NTDS' $match 'Stop' ('Profile={0}; actual={1}; DomainRole={2}; NTDS present={3}' -f $CollectionProfile,$environment.HostRole,$cs.DomainRole,($null -ne $ntds)) $start))
    } catch { $results.Add((ConvertTo-PrecheckResult 'host_role' 'CIM' $false 'Stop' $_.Exception.Message $start)) }
    $pathOk=$false;$fullPath='';$start=Get-PrecheckUtcNow
    try {
        if ([string]::IsNullOrWhiteSpace($OutputPath) -or -not [IO.Path]::IsPathRooted($OutputPath) -or $OutputPath -notmatch '^(\\\\[^\\]+\\[^\\]+|[A-Za-z]:\\)') { throw 'OutputPath must be an absolute filesystem path.' }
        $fullPath=[IO.Path]::GetFullPath($OutputPath)
        if ($RepoRoot) {
            $repo=[IO.Path]::GetFullPath($RepoRoot).TrimEnd('\')
            if ($fullPath.TrimEnd('\') -ieq $repo -or $fullPath.StartsWith($repo+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'OutputPath must be separate from the read-only collector directory.' }
        }
        $networkPath=Get-IRNetworkOutputPath -Path $fullPath
        if ($networkRequired -and -not $networkPath) { throw 'PC/DC output requires an existing UNC share or mapped network drive visible to this elevated session. No local fallback.' }
        if ($networkPath -match '^\\\\([^\\]+)\\') {
            if ($Matches[1] -in @($env:COMPUTERNAME,'localhost','127.0.0.1','::1','.','?')) { throw 'A share on the evidence source host is not external collection media.' }
        }
        if (-not [IO.Directory]::Exists($fullPath)) { throw "OutputPath is unavailable: $fullPath" }
        $probe=Join-Path $fullPath ('.irprecheck_{0}.tmp' -f [guid]::NewGuid().ToString('N'))
        $moved=$probe+'.moved';$stream=$null;$created=$false
        try {
            $stream=New-Object IO.FileStream ($probe,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
            $created=$true;$stream.WriteByte(0);$stream.Dispose();$stream=$null
            [IO.File]::Move($probe,$moved);[IO.File]::Delete($moved)
        } finally {
            if ($stream) {$stream.Dispose()}
            if ($created) { if ([IO.File]::Exists($probe)) {[IO.File]::Delete($probe)};if ([IO.File]::Exists($moved)) {[IO.File]::Delete($moved)} }
        }
        $pathOk=$true
        $results.Add((ConvertTo-PrecheckResult 'output_path' $fullPath $true 'Stop' 'Create/write/move/delete probe passed in explicit output only.' $start))
    } catch { $results.Add((ConvertTo-PrecheckResult 'output_path' $OutputPath $false 'Stop' $_.Exception.Message $start)) }
    if ($pathOk) {
        $start=Get-PrecheckUtcNow
        $onSystem=[IO.Path]::GetPathRoot($fullPath) -ieq ($env:SystemDrive.TrimEnd('\')+'\')
        $action=if ($CollectionProfile -eq 'Default') {'Warn'} else {'Stop'}
        $results.Add((ConvertTo-PrecheckResult 'system_drive' $fullPath (-not $onSystem) $action 'Use external output media; system disk writes contaminate evidence.' $start))
        try {
            $free=Get-IROutputFreeSpace -Path $fullPath
            if ($null -eq $free) { throw 'Provider free space unknown; reserve host capacity manually. No local staging/fallback.' }
            $results.Add((ConvertTo-PrecheckResult 'free_space' $fullPath ($free -ge $minimumFree) 'Stop' ('Available={0}; minimum non-memory reserve={1}; USN logical size may need much more.' -f $free,$minimumFree) $start))
            if ($memoryEnabled) {
                $ram=[long]$environment.ComputerSystem.TotalPhysicalMemory
                $results.Add((ConvertTo-PrecheckResult 'memory_space' $fullPath ($ram -gt 0 -and $free -ge ($ram+[long]2GB)) 'SkipMemory' 'WinPmem needs RAM plus 2 GiB or more; other collection continues.' $start))
            }
        } catch {
            $action=if ($memoryEnabled) {'SkipMemory'} else {'Warn'}
            $results.Add((ConvertTo-PrecheckResult 'free_space' $fullPath $false $action $_.Exception.Message $start))
        }
    }
    if ($ToolsConfig -and $RepoRoot) {
        $roles=@()
        if (-not $Config -or $Config.Modules.'21_NtfsRegistry' -or $Config.Modules.'22_Activity') { $roles+='RawFileCopy','RawFileCopyAllAttr' }
        if ($memoryEnabled) {$roles+='MemoryAcquisition'}
        foreach ($role in $roles) {
            $start=Get-PrecheckUtcNow
            try {
                $tool=@($ToolsConfig.Tools | Where-Object {$_.Role -eq $role})
                if ($tool.Count -ne 1) { throw "Expected one approved tools.json entry: $role" }
                $entry=$tool[0]
                if ([string]$entry.FileName -ne [IO.Path]::GetFileName([string]$entry.FileName)) { throw 'Tool filename must not contain a path.' }
                $path=Join-Path (Join-Path $RepoRoot 'tools\bin') ([string]$entry.FileName)
                $check=Test-IRToolHash -Path $path -Expected ([string]$entry.Sha256)
                $detail='Role={0}; expected={1}; actual={2}; {3}. Unavailable tools will not execute; other evidence continues.' -f $role,$check.Expected,$check.Actual,$check.Message
                $results.Add((ConvertTo-PrecheckResult ('tool_'+$role) $path $check.Match 'Warn' $detail $start))
            } catch { $results.Add((ConvertTo-PrecheckResult ('tool_'+$role) $role $false 'Warn' $_.Exception.Message $start)) }
        }
    }
    $all=$results.ToArray()
    [pscustomobject]@{CanContinue=(-not [bool]@($all | Where-Object {-not $_.Passed -and $_.Action -eq 'Stop'}).Count)
        SkipMemory=([bool]@($all | Where-Object {-not $_.Passed -and $_.Action -eq 'SkipMemory'}).Count);Results=$all;Environment=$environment}
}
# Preserve the existing six statuses and precheck reason prefixes.
function Write-IRPrecheckLog {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][object]$Precheck)
    $labels=@{Stop='STOP';Warn='WARNING';SkipMemory='SKIP MEMORY';None=''}
    foreach ($r in $Precheck.Results) {
        $status='SUCCESS';$reason=''
        if (-not $r.Passed) {
            if ($r.Action -eq 'Stop') {$status='FAILED'} elseif ($r.Check -eq 'os_build') {$status='UNSUPPORTED'}
            $reason='{0}: {1}' -f $labels[$r.Action],$r.Detail
        }
        Write-IRCollectionLog -ItemId 'TR-02' -ItemName ('precheck_'+$r.Check) -Source $r.Source -StartTime_UTC $r.StartTime_UTC -EndTime_UTC $r.EndTime_UTC -Status $status -RecordCount 0 -Reason $reason
    }
}
Export-ModuleMember -Function Test-IRPrerequisite,Write-IRPrecheckLog,Get-IRNetworkOutputPath,Get-IROutputFreeSpace
