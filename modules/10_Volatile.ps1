#requires -Version 5.1

# Map query exceptions to the documented reason codes.
function Get-IRVolatileErrorCode {
    param([System.Management.Automation.ErrorRecord]$Record)

    if ($Record.CategoryInfo.Category -in 'PermissionDenied', 'SecurityError') { return 'AccessDenied' }
    if ($Record.CategoryInfo.Category -eq 'NotImplemented') { return 'NotSupported' }
    for ($exception = $Record.Exception; $exception; $exception = $exception.InnerException) {
        if ($exception -is [UnauthorizedAccessException] -or
            ($exception -is [ComponentModel.Win32Exception] -and $exception.NativeErrorCode -eq 5)) {
            return 'AccessDenied'
        }
        if ($exception -is [System.Management.Automation.CommandNotFoundException] -or
            $exception -is [NotSupportedException] -or $exception -is [EntryPointNotFoundException]) {
            return 'NotSupported'
        }
    }
    'QueryFailed'
}

# Publish a complete CSV without exposing an incomplete write at the final path.
function Export-IRVolatileCsv {
    param([string]$RelativePath, [string[]]$Columns, [object[]]$Rows, [string]$Status, [string]$ErrorReason)

    $temporaryRelativePath = Join-Path (Split-Path $RelativePath -Parent) ('.' + [guid]::NewGuid() + '.tmp')
    $temporaryPath = ConvertTo-IRLongPath -Path (Resolve-IROutputPath -RelativePath $temporaryRelativePath)
    $path = ConvertTo-IRLongPath -Path (Resolve-IROutputPath -RelativePath $RelativePath)
    try {
        $arguments = @{ RelativePath = $temporaryRelativePath; Columns = $Columns; Rows = $Rows; Status = $Status }
        if ($ErrorReason) { $arguments.ErrorReason = $ErrorReason }
        $result = Export-IRCsv @arguments
        if ($null -eq $result -or $result.RecordCount -lt 0) {
            throw "Export-IRCsv failed to write $RelativePath."
        }
        if ($result.RecordCount -ne $Rows.Count -or $result.RelativePath -ne $temporaryRelativePath -or
            (ConvertTo-IRLongPath -Path $result.FullPath) -ne $temporaryPath) {
            throw "Export-IRCsv returned an unexpected result for $RelativePath."
        }
        if ([IO.File]::Exists($path)) {
            try { [IO.File]::Replace($temporaryPath, $path, [NullString]::Value) }
            catch [IO.IOException] {
                # HGFS may not support ReplaceFile; both files belong to this new run.
                [IO.File]::Delete($path)
                [IO.File]::Move($temporaryPath, $path)
            }
            catch [PlatformNotSupportedException] {
                [IO.File]::Delete($path)
                [IO.File]::Move($temporaryPath, $path)
            }
        }
        else {
            [IO.File]::Move($temporaryPath, $path)
        }
        return $result.RecordCount
    }
    finally {
        try {
            if ([IO.File]::Exists($temporaryPath)) { [IO.File]::Delete($temporaryPath) }
        }
        catch { Write-Warning "FR-02 temporary CSV cleanup: $($_.Exception.Message)" }
    }
}

# Read the process snapshot and resolve owners through Win32_Process methods.
function Get-IRVolatileProcess {
    param([hashtable]$Names, [System.Collections.Generic.List[string]]$Details)

    $snapshot = [System.Collections.Generic.List[object]]::new()
    $snapshotError = $null
    try {
        Get-CimInstance -ClassName Win32_Process -ErrorAction Stop | ForEach-Object { $snapshot.Add($_) }
    }
    catch { $snapshotError = $_ }

    foreach ($process in $snapshot) {
        $restricted = $process.ProcessId -in 0, 4 -or
            $process.Name -in 'Registry', 'Memory Compression', 'Secure System'
        $row = [ordered]@{
            PID = $process.ProcessId
            PPID = $process.ParentProcessId
            Name = $process.Name
            Path = $null
            CommandLine = $null
            StartTime_UTC = $null
            UserName = $null
            UserSid = $null
            ErrorReason = ''
        }
        $creationDate = $process.PSObject.Properties['CreationDate']
        $processStart = ConvertTo-IRDateTime -Value $creationDate.Value
        $row.StartTime_UTC = ConvertTo-IRUtcString -DateTime $processStart
        if ($null -ne $row.PID) {
            $Names[[uint32]$row.PID] = @{ Name = $row.Name; Started = $processStart }
        }
        $issues = foreach ($column in 'Path', 'CommandLine', 'StartTime_UTC', 'UserName', 'UserSid') {
            if ($column -eq 'StartTime_UTC') {
                if (-not $creationDate -or ($creationDate.Value -and -not $row.StartTime_UTC)) { 'QueryFailed: StartTime_UTC' }
                continue
            }
            if ($column -in 'Path', 'CommandLine') {
                $property = if ($column -eq 'Path') { 'ExecutablePath' } else { $column }
                $member = $process.PSObject.Properties[$property]
                if (-not $member) {
                    "QueryFailed: $column"
                    continue
                }
                $row[$column] = $member.Value
            }
            if ($restricted) {
                if ([string]::IsNullOrEmpty($row[$column])) { "Restricted: $column" }
                continue
            }
            if ($column -in 'Path', 'CommandLine') {
                continue
            }
            $method = if ($column -eq 'UserName') { 'GetOwner' } else { 'GetOwnerSid' }
            try {
                $owner = Invoke-CimMethod -InputObject $process -MethodName $method -ErrorAction Stop
                if ($owner.ReturnValue -eq 0) {
                    if ($column -eq 'UserName' -and $owner.User) {
                        $row.UserName = if ($owner.Domain) { "$($owner.Domain)\$($owner.User)" } else { $owner.User }
                    }
                    if ($column -eq 'UserSid') { $row.UserSid = $owner.Sid }
                }
                if ([string]::IsNullOrEmpty($row[$column])) {
                    $Details.Add("PID $($row.PID) $($method): CIM return value $($owner.ReturnValue)")
                    if ($column -eq 'UserSid') { 'SidNotResolved: UserSid' }
                    elseif ($owner.ReturnValue -in 2, 3) { 'AccessDenied: UserName' }
                    else { 'QueryFailed: UserName' }
                }
            }
            catch {
                $Details.Add("PID $($row.PID) $($method): $($_.Exception.Message)")
                if ($column -eq 'UserSid') { 'SidNotResolved: UserSid' }
                else { "$(Get-IRVolatileErrorCode $_): UserName" }
            }
        }
        $row.ErrorReason = $issues -join '; '
        [pscustomobject]$row
    }
    if ($snapshotError) { throw $snapshotError }
}

# Load the Unicode Terminal Services interop used to read console and RDP sessions.
function Initialize-IRVolatileWts {
    if ('IRCollector.VolatileWts' -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace IRCollector {
    public static class VolatileWts {
        public enum State { Active, Connected, ConnectQuery, Shadow, Disconnected, Idle, Listen, Reset, Down, Init }
        private enum InfoClass { ClientProtocolType = 16, SessionInfo = 24 }

        [StructLayout(LayoutKind.Sequential)]
        public struct Session {
            public int Id;
            private IntPtr stationName;
            public State State;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct Info {
            public State State;
            public int SessionId;
            private uint incomingBytes, outgoingBytes, incomingFrames, outgoingFrames;
            private uint incomingCompressedBytes, outgoingCompressedBytes;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Station;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 17)] public string Domain;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 21)] public string User;
            private long connectTime, disconnectTime, lastInputTime;
            public long LogonTime;
            private long currentTime;
        }

        [DllImport("wtsapi32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool WTSEnumerateSessionsW(IntPtr server, int reserved, int version,
            out IntPtr buffer, out int count);
        [DllImport("wtsapi32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool WTSQuerySessionInformationW(IntPtr server, int id, InfoClass infoClass,
            out IntPtr buffer, out int bytes);
        [DllImport("wtsapi32.dll", ExactSpelling = true)]
        private static extern void WTSFreeMemory(IntPtr buffer);

        public static IEnumerable<Session> Enumerate() {
            IntPtr buffer;
            int count;
            if (!WTSEnumerateSessionsW(IntPtr.Zero, 0, 1, out buffer, out count))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            try {
                int size = Marshal.SizeOf(typeof(Session));
                for (int i = 0; i < count; i++)
                    yield return (Session)Marshal.PtrToStructure(IntPtr.Add(buffer, i * size), typeof(Session));
            } finally { WTSFreeMemory(buffer); }
        }

        public static Info ReadInfo(int id) {
            IntPtr buffer;
            int bytes;
            if (!WTSQuerySessionInformationW(IntPtr.Zero, id, InfoClass.SessionInfo, out buffer, out bytes))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            try {
                if (bytes < Marshal.SizeOf(typeof(Info))) throw new InvalidOperationException("Truncated WTSINFO.");
                return (Info)Marshal.PtrToStructure(buffer, typeof(Info));
            } finally { WTSFreeMemory(buffer); }
        }

        public static short ReadProtocol(int id) {
            IntPtr buffer;
            int bytes;
            if (!WTSQuerySessionInformationW(IntPtr.Zero, id, InfoClass.ClientProtocolType, out buffer, out bytes))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            try {
                if (bytes < sizeof(short)) throw new InvalidOperationException("Truncated WTS protocol.");
                return Marshal.ReadInt16(buffer);
            } finally { WTSFreeMemory(buffer); }
        }
    }
}
'@
}

# Read WTS sessions, resolve SIDs, and retain good rows when a session disappears.
function Get-IRVolatileLogonSession {
    param([System.Collections.Generic.List[string]]$Details, [string]$TimeFormat)

    $firstFailure = $null
    foreach ($session in [IRCollector.VolatileWts]::Enumerate()) {
        if ($session.Id -le 0 -or $session.State -in 'Listen', 'Down', 'Reset') { continue }
        try {
            $info = [IRCollector.VolatileWts]::ReadInfo($session.Id)
            if (-not $info.User -or [IRCollector.VolatileWts]::ReadProtocol($session.Id) -notin 0, 2) { continue }
        }
        catch {
            if (-not $firstFailure) { $firstFailure = $_ }
            $Details.Add("WTS session $($session.Id): $($_.Exception.Message)")
            continue
        }

        $userName = if ($info.Domain) { "$($info.Domain)\$($info.User)" } else { $info.User }
        $row = [ordered]@{
            UserName = $userName
            UserSid = $null
            SessionId = $info.SessionId
            SessionName = $info.Station
            State = [string]$info.State
            LogonTime_UTC = $null
            ErrorReason = ''
        }
        $issues = foreach ($column in 'UserSid', 'LogonTime_UTC') {
            try {
                if ($column -eq 'UserSid') {
                    $account = [Security.Principal.NTAccount]::new($userName)
                    $row.UserSid = $account.Translate([Security.Principal.SecurityIdentifier]).Value
                }
                elseif ($info.LogonTime -gt 0) {
                    $row.LogonTime_UTC = [datetime]::FromFileTimeUtc($info.LogonTime).ToString($TimeFormat, [Globalization.CultureInfo]::InvariantCulture)
                }
            }
            catch {
                $Details.Add("WTS session $($session.Id), $($column): $($_.Exception.Message)")
                if ($column -eq 'UserSid') { 'SidNotResolved: UserSid' }
                else { 'QueryFailed: LogonTime_UTC' }
            }
        }
        $row.ErrorReason = $issues -join '; '
        [pscustomobject]$row
    }
    if ($firstFailure) { throw $firstFailure }
}

# Parse cache rows using the numeric suffix, IPv4 address and lifetime as anchors.
function Get-IRVolatileNetBiosCache {
    $nativeCommand = Join-Path "$env:SystemRoot" 'System32\nbtstat.exe'
    # nbtstat writes text in the system OEM code page, including localized fields.
    $startInfo = [Diagnostics.ProcessStartInfo]::new("$nativeCommand", '-c')
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.StandardOutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
    $nativeProcess = [Diagnostics.Process]::Start($startInfo)
    try {
        $output = $nativeProcess.StandardOutput.ReadToEnd()
        $nativeProcess.WaitForExit()
        if ($nativeProcess.ExitCode -ne 0) { throw "nbtstat -c exit $($nativeProcess.ExitCode): $output" }
    }
    finally { $nativeProcess.Dispose() }

    $unparsed = $false
    foreach ($line in ($output -split '\r?\n')) {
        if ($line -match '^\s*(?<Name>.+?)\s*<[0-9A-Fa-f]{2}>\s+(?<Type>.+?)\s+(?<HostAddress>(?:[0-9]{1,3}\.){3}[0-9]{1,3})\s+(?<Life>-?[0-9]+)\s*$') {
            [pscustomobject]@{ Name = $Matches.Name; Type = $Matches.Type; HostAddress = $Matches.HostAddress; Life = $Matches.Life }
        }
        elseif ($line -match '<[0-9A-Fa-f]{2}>') { $unparsed = $true }
    }
    if ($unparsed) { throw 'nbtstat -c returned an unrecognized cache record.' }
}

# Record an item's final result after its CSV has been published or the write has failed.
function Write-IRVolatileResult {
    param($Capture)

    $item = $Capture.Item
    $summary = @(
        $Capture.Details
        $Capture.Rows | ForEach-Object { $_.ErrorReason } | Where-Object { $_ } | Select-Object -Unique
    ) -join ' | '
    try {
        Write-IRCollectionLog -ItemId 'FR-02' -ItemName $item.Name -Source $item.Source -StartTime_UTC $Capture.Start -EndTime_UTC $Capture.End -Status $Capture.Status -RecordCount $Capture.Count -Reason $summary -OutputFile $Capture.RelativeFile
    }
    catch { Write-Warning "FR-02 $($item.Name) collection log: $($_.Exception.Message)" }

    if ($Capture.RelativeFile -and $Capture.Count) {
        try {
            Write-IRAcquisitionLog -ItemId 'FR-02' -SourcePath $item.Source -OriginalName $Capture.FileName -OutputFile $Capture.RelativeFile -Method 'Query' -Status $Capture.Status -AcquiredTime_UTC $Capture.End
        }
        catch { Write-Warning "FR-02 $($item.Name) acquisition log: $($_.Exception.Message)" }
    }
}

# Empty LinkLayerAddress is valid on interfaces without link-layer addresses.
# A missing property still means the query did not supply required evidence.
function Test-IRVolatileRequiredMissing {
    param([string]$ItemName, [string]$Column, $Record, $Value)
    if (-not [string]::IsNullOrEmpty($Value)) { return $false }
    if ($ItemName -eq 'arp' -and $Column -eq 'MACAddress' -and
        $null -ne $Record.PSObject.Properties['LinkLayerAddress']) { return $false }
    return $true
}

# Collect FR-02 into an existing case directory and pass records to the shared writers.
function Invoke-IRVolatile {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$OutputPath)

    $ErrorActionPreference = 'Stop'
    Get-Command Get-IRContext, Export-IRCsv, Write-IRCollectionLog, Write-IRAcquisitionLog -ErrorAction Stop | Out-Null
    $context = Get-IRContext
    $caseDirectory = Get-Item -LiteralPath "$OutputPath"
    if ($caseDirectory -isnot [IO.DirectoryInfo] -or
        $caseDirectory.FullName.TrimEnd('\') -ne $context.OutputRoot.TrimEnd('\')) {
        throw 'OutputPath must match the active case OutputRoot.'
    }

    $timeFormat = "yyyy-MM-dd'T'HH:mm:ss.fff'Z'"
    $processNames = @{}
    $recordTypes = @{ '1'='A'; '2'='NS'; '5'='CNAME'; '6'='SOA'; '12'='PTR'; '15'='MX'; '16'='TXT'; '28'='AAAA'; '33'='SRV'; '64'='SVCB'; '65'='HTTPS' }
    # Maps specify provider property names that differ from the output header.
    $items = @(
        @{ Name='tcp_connections'; Source='Get-NetTCPConnection'; Columns='AddressFamily LocalAddress LocalPort RemoteAddress RemotePort State PID ProcessName'; Required='LocalAddress LocalPort State PID'; Map=@{PID='OwningProcess'} }
        @{ Name='udp_endpoints'; Source='Get-NetUDPEndpoint'; Columns='AddressFamily LocalAddress LocalPort PID ProcessName'; Required='LocalAddress LocalPort PID'; Map=@{PID='OwningProcess'} }
        @{ Name='smb_sessions'; Source='Get-SmbSession'; Columns='SmbSessionId ClientComputerName ClientUserName Dialect NumOpens'; Required='SmbSessionId ClientComputerName'; Map=@{SmbSessionId='SessionId'} }
        @{ Name='smb_shares'; Source='Get-SmbShare'; Columns='Name Path Description ShareType Special'; Required='Name' }
        @{ Name='smb_open_files'; Source='Get-SmbOpenFile'; Columns='FileId SmbSessionId Path ClientComputerName ClientUserName'; Required='FileId Path'; Map=@{SmbSessionId='SessionId'} }
        @{ Name='processes'; Source='Win32_Process'; Columns='PID PPID Name Path CommandLine StartTime_UTC UserName UserSid'; Required='PID PPID Name' }
        @{ Name='logon_sessions'; Source='WTSEnumerateSessionsW / WTSQuerySessionInformationW'; Columns='UserName UserSid SessionId SessionName State LogonTime_UTC'; Required='UserName SessionId State' }
        @{ Name='arp'; Source='Get-NetNeighbor'; Columns='AddressFamily InterfaceIndex InterfaceAlias IPAddress MACAddress State'; Required='IPAddress MACAddress'; Map=@{MACAddress='LinkLayerAddress'} }
        @{ Name='dns_cache'; Source='Get-DnsClientCache'; Columns='Name RecordType Data TimeToLive'; Required='Name RecordType'; Map=@{RecordType='Type'} }
        @{ Name='netbios_cache'; Source='nbtstat.exe -c'; Columns='Name Type HostAddress Life'; Required='Name HostAddress' }
        @{ Name='routes'; Source='Get-NetRoute'; Columns='AddressFamily DestinationPrefix NextHop InterfaceIndex InterfaceAlias RouteMetric'; Required='DestinationPrefix NextHop' }
    )

    $pendingSockets = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $items) {
        Write-Verbose "FR-02: $($item.Name) ($($item.Source))"
        $isSocket = $item.Name -in 'tcp_connections', 'udp_endpoints'
        $columns = $item.Columns.Split(' ')
        $required = $item.Required.Split(' ')
        $rows = [System.Collections.Generic.List[object]]::new()
        $details = [System.Collections.Generic.List[string]]::new()
        $wholeError = ''
        $partial = $false
        $observed = [datetime]::UtcNow
        $started = $observed
        try {
            if ($item.Name -eq 'logon_sessions') {
                Initialize-IRVolatileWts
            }
            if ($item.Name -like 'smb_*' -and (Get-Service -Name LanmanServer -ErrorAction Stop).Status -eq 'Stopped') {
                $wholeError = 'TargetAbsent'
                $details.Add('LanmanServer is stopped.')
            }
            else {
                $observed = [datetime]::UtcNow
                & {
                    switch ($item.Name) {
                        processes { Get-IRVolatileProcess -Names $processNames -Details $details }
                        logon_sessions { Get-IRVolatileLogonSession -Details $details -TimeFormat $timeFormat }
                        smb_shares { Get-SmbShare -IncludeHidden -ErrorAction Stop }
                        netbios_cache { Get-IRVolatileNetBiosCache }
                        default { & $item.Source -ErrorAction Stop }
                    }
                } | ForEach-Object {
                    $record = $_
                    $row = [ordered]@{}
                    $missing = foreach ($column in $columns) {
                        $row[$column] = $null
                        if ($isSocket -and $column -in 'AddressFamily', 'ProcessName') { continue }
                        $property = if ($item['Map'] -and $item.Map.ContainsKey($column)) { $item.Map[$column] } else { $column }
                        $member = $record.PSObject.Properties[$property]
                        if ($member) { $row[$column] = $member.Value }
                        elseif ($column -notin $required) { "QueryFailed: $column" }
                    }
                    if ($isSocket -and $row.LocalAddress) {
                        $row.AddressFamily = if ($row.LocalAddress.Contains(':')) { 'IPv6' } else { 'IPv4' }
                    }
                    elseif ($isSocket) { $missing = @($missing | Where-Object { $_ }) + 'QueryFailed: AddressFamily' }
                    if ($item.Name -eq 'dns_cache') {
                        if (-not $row.Name -and $record.PSObject.Properties['Entry']) { $row.Name = $record.Entry }
                        $numericType = [string]$row.RecordType
                        if ($recordTypes.ContainsKey($numericType)) { $row.RecordType = $recordTypes[$numericType] }
                    }
                    if ($item.Name -eq 'arp' -and [string]::IsNullOrEmpty($row.MACAddress) -and
                        $null -ne $record.PSObject.Properties['LinkLayerAddress']) {
                        $missing = @($missing) + 'NotApplicable: MACAddress (empty LinkLayerAddress reported by provider)'
                    }
                    $row.ObservedTime_UTC = $observed.ToString($timeFormat, [Globalization.CultureInfo]::InvariantCulture)
                    $issues = @(
                        if ($record.PSObject.Properties['ErrorReason'] -and $record.ErrorReason) { $record.ErrorReason -split '; ' }
                        $missing
                        foreach ($column in $required) {
                            if (Test-IRVolatileRequiredMissing -ItemName $item.Name -Column $column -Record $record -Value $row[$column]) {
                                "QueryFailed: $column"
                                $partial = $true
                            }
                        }
                    )
                    $row.ErrorReason = ($issues | Where-Object { $_ } | Select-Object -Unique) -join '; '
                    $rows.Add([pscustomobject]$row)
                }
            }
        }
        catch {
            $wholeError = Get-IRVolatileErrorCode $_
            $details.Add($_.Exception.Message)
        }
        $count = $rows.Count
        $status = if ($count) {
            if ($partial -or $wholeError) { 'PARTIAL' } else { 'SUCCESS' }
        }
        else {
            switch ($wholeError) {
                '' { 'EMPTY' }
                TargetAbsent { 'ABSENT' }
                NotSupported { 'UNSUPPORTED' }
                default { 'FAILED' }
            }
        }
        $fileName = "$($item.Name).csv"
        $relativeFile = Join-Path '10_volatile' $fileName
        $itemError = if ($status -in 'ABSENT', 'UNSUPPORTED', 'FAILED') { $wholeError }
        try {
            $count = Export-IRVolatileCsv -RelativePath $relativeFile -Columns $columns -Rows ($rows.ToArray()) -Status $status -ErrorReason $itemError
        }
        catch {
            $details.Add("CSV write (queried $($rows.Count) data rows): $($_.Exception.Message)")
            $relativeFile = ''
            $status = 'FAILED'
            $count = 0
        }
        $capture = [pscustomobject]@{
            Item = $item; Columns = $columns; Rows = $rows.ToArray(); Details = $details
            Start = ConvertTo-IRUtcString -DateTime $started; End = Get-IRUtcNow
            Status = $status; Count = $count; FileName = $fileName; RelativeFile = $relativeFile; Observed = $observed
        }
        if ($isSocket -and $count -and ($capture.Rows | Where-Object { -not [string]::IsNullOrEmpty($_.PID) } | Select-Object -First 1)) {
            $pendingSockets.Add($capture)
        }
        else { Write-IRVolatileResult -Capture $capture }

        if ($item.Name -eq 'processes') {
            foreach ($socket in $pendingSockets) {
                try {
                    $enriched = @($socket.Rows | Select-Object -Property ($socket.Columns + 'ObservedTime_UTC' + 'ErrorReason'))
                    foreach ($row in $enriched) {
                        if ([string]::IsNullOrEmpty($row.PID)) { continue }
                        $process = $processNames[[uint32]$row.PID]
                        if (-not $process) {
                            $reason = if ($wholeError) { 'QueryFailed' } else { 'NotFound' }
                        }
                        elseif ($null -eq $process.Started) {
                            $reason = 'QueryFailed'
                        }
                        elseif ($process.Started -gt $socket.Observed) {
                            $reason = 'NotFound'
                        }
                        elseif (-not $process.Name) {
                            $reason = 'QueryFailed'
                        }
                        else {
                            $row.ProcessName = $process.Name
                            continue
                        }
                        $issue = "${reason}: ProcessName"
                        if ($issue -notin ($row.ErrorReason -split '; ')) {
                            $row.ErrorReason = (@($row.ErrorReason, $issue) | Where-Object { $_ }) -join '; '
                        }
                    }
                    $enrichedCount = Export-IRVolatileCsv -RelativePath $socket.RelativeFile -Columns $socket.Columns -Rows $enriched -Status $socket.Status
                    $socket.Count = $enrichedCount
                    $socket.Rows = $enriched
                }
                catch {
                    $socket.Details.Add("CSV enrichment: $($_.Exception.Message)")
                    $socket.Status = 'PARTIAL'
                }
                $socket.End = Get-IRUtcNow
                Write-IRVolatileResult -Capture $socket
            }
            $pendingSockets.Clear()
        }
    }
    if ($context.Config.PSObject.Properties['VolatileText'] -and $context.Config.VolatileText.Enabled) { Invoke-IRVolatileText }

}

# E3 command cross-checks. Built-in Windows executables only; errors do not stop other queries.
function Invoke-IRVolatileText {
    foreach ($command in @(
        @{Name='netstat';Command='netstat -ano';Executable='netstat.exe';Arguments=@('-ano')},
        @{Name='tasklist';Command='tasklist /v';Executable='tasklist.exe';Arguments=@('/v')},
        @{Name='get_process';Command='Get-Process';Executable='';Arguments=@()}
    )) {
        Invoke-IRCollectionItem -ItemId 'FR-02' -ItemName ($command.Name+'_txt') -Source $command.Command -ScriptBlock {
            $relative='10_volatile\'+$command.Name+'.txt'
            $observed=Get-IRUtcNow
            if ($command.Executable) {
                $exe=Join-Path $env:SystemRoot ('System32\'+$command.Executable)
                $arguments=$command.Arguments
                $output=(& $exe @arguments 2>&1 | Out-String -Width 4096)
                if ($LASTEXITCODE -ne 0) {throw ($command.Command+' exit='+$LASTEXITCODE+' / '+$output)}
            } else {$output=Get-Process -ErrorAction Stop | Out-String -Width 4096}
            [void](Export-IRText -RelativePath $relative -Text ('Command: '+$command.Command+"`r`nObservedTime_UTC: "+$observed+"`r`n"+$output))
            Write-IRAcquisitionLog -ItemId 'FR-02' -SourcePath $command.Command -OriginalName ($command.Name+'.txt') -OutputFile $relative -Method Query -Status SUCCESS -AcquiredTime_UTC (Get-IRUtcNow)
            @{Status='SUCCESS';RecordCount=1;OutputFile=$relative}
        }
    }
}
