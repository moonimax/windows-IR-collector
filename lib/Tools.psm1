#Requires -Version 5.1
<#
    Tools.psm1
    승인 도구 실행: tools.json 대조 → SHA-256 확인 → 실행 → 결과 반환.
    등록되지 않았거나 해시가 다르면(또는 해시가 미확정이면) 실행하지 않는다.
    특정 도구에 의존하지 않는다. 도구는 Role(예: RawFileCopy, MemoryAcquisition)로 찾고,
    인자는 tools.json의 Arguments 템플릿({Source}, {OutputDir} 같은 자리표시자)을 채워 만든다.
    다른 lib 모듈에 의존하지 않는다.
#>

Set-StrictMode -Version 2.0

$script:ToolState = $null
$script:ToolUsage = New-Object System.Collections.Generic.List[object]
$script:Invariant = [Globalization.CultureInfo]::InvariantCulture

# 목적: 현재 시각을 UTC 문자열로(Common.psm1에 의존하지 않기 위한 내부용).
# 출력: 'yyyy-MM-ddTHH:mm:ss.fffZ'.
function Get-ToolUtcNow {
    return [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fff', $script:Invariant) + 'Z'
}

# 목적: 도구 항목 객체에서 속성 값을 안전하게 꺼낸다(StrictMode 대응).
# 입력: 객체, 속성 이름. 출력: 값 또는 $null.
function Get-ToolField {
    param($Entry, [string]$Name)
    $p = $Entry.PSObject.Properties[$Name]
    if ($p) { return $p.Value }
    return $null
}

# 목적: 인자 하나를 Windows 명령줄 규칙에 맞게 따옴표 처리한다.
# 입력: 인자 문자열. 출력: 명령줄 조각.
function ConvertTo-ToolArgument {
    param([AllowEmptyString()][string]$Value)
    if ($Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') { $backslashes++; continue }
        if ($ch -eq '"') {
            [void]$sb.Append([char]'\', ($backslashes * 2 + 1)).Append('"')
        }
        else {
            if ($backslashes -gt 0) { [void]$sb.Append([char]'\', $backslashes) }
            [void]$sb.Append($ch)
        }
        $backslashes = 0
    }
    if ($backslashes -gt 0) { [void]$sb.Append([char]'\', ($backslashes * 2)) }
    [void]$sb.Append('"')
    return $sb.ToString()
}

<#
.SYNOPSIS
    도구 설정을 등록한다. Common.psm1의 New-IRContext가 호출한다.
.PARAMETER ToolsConfig
    tools.json 객체({ "Tools": [...] }).
.PARAMETER ToolsDir
    도구 바이너리 폴더 전체 경로(저장소의 tools\bin).
.PARAMETER WorkingDirectory
    도구 실행 시 작업 폴더. 도구가 부수 파일을 만들더라도 결과 폴더 안에만 생기게 결과 루트를 넘긴다.
.OUTPUTS
    없음.
#>
function Initialize-IRToolSet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$ToolsConfig,
        [Parameter(Mandatory = $true)][string]$ToolsDir,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory
    )
    $entries = @()
    $toolsProp = $ToolsConfig.PSObject.Properties['Tools']
    if ($toolsProp -and $null -ne $toolsProp.Value) { $entries = @($toolsProp.Value) }
    $script:ToolState = [pscustomobject]@{
        Entries          = $entries
        ToolsDir         = $ToolsDir
        WorkingDirectory = $WorkingDirectory
    }
    $script:ToolUsage.Clear()
}

<#
.SYNOPSIS
    이름 또는 역할로 도구 항목을 찾는다.
.PARAMETER Name
    tools.json의 Name.
.PARAMETER Role
    tools.json의 Role. 같은 Role이 여러 개면 첫 항목.
.OUTPUTS
    {Name, Version, Role, Method, FileName, FullPath, Sha256, Arguments, Registered, Exists}. 예외 없음.
#>
function Get-IRTool {
    [CmdletBinding(DefaultParameterSetName = 'ByRole')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'ByName')][string]$Name,
        [Parameter(Mandatory = $true, ParameterSetName = 'ByRole')][string]$Role
    )
    $key = if ($PSCmdlet.ParameterSetName -eq 'ByName') { $Name } else { $Role }
    $result = [pscustomobject]@{
        Name = $(if ($PSCmdlet.ParameterSetName -eq 'ByName') { $Name } else { '' })
        Version = ''; Role = $(if ($PSCmdlet.ParameterSetName -eq 'ByRole') { $Role } else { '' })
        Method = ''; FileName = ''; FullPath = ''; Sha256 = ''; Arguments = @()
        Registered = $false; Exists = $false; SuccessExitCode = 0
    }
    if ($null -eq $script:ToolState) { return $result }

    $field = if ($PSCmdlet.ParameterSetName -eq 'ByName') { 'Name' } else { 'Role' }
    $entry = $script:ToolState.Entries | Where-Object { [string](Get-ToolField -Entry $_ -Name $field) -eq $key } | Select-Object -First 1
    if ($null -eq $entry) { return $result }

    $fileName = [string](Get-ToolField -Entry $entry -Name 'FileName')
    $result.Name = [string](Get-ToolField -Entry $entry -Name 'Name')
    $result.Version = [string](Get-ToolField -Entry $entry -Name 'Version')
    $result.Role = [string](Get-ToolField -Entry $entry -Name 'Role')
    $result.Method = [string](Get-ToolField -Entry $entry -Name 'Method')
    $result.SuccessExitCode = [int](Get-ToolField -Entry $entry -Name 'SuccessExitCode')
    $result.FileName = $fileName
    $result.Sha256 = [string](Get-ToolField -Entry $entry -Name 'Sha256')
    $argTemplate = Get-ToolField -Entry $entry -Name 'Arguments'
    $result.Arguments = @(if ($null -ne $argTemplate) { $argTemplate | ForEach-Object { [string]$_ } })
    $result.Registered = $true
    if ($fileName -and $fileName -eq [IO.Path]::GetFileName($fileName)) {
        $result.FullPath = Join-Path $script:ToolState.ToolsDir $fileName
        $result.Exists = [IO.File]::Exists($result.FullPath)
    }
    return $result
}

<#
.SYNOPSIS
    도구 파일의 SHA-256을 tools.json 값과 비교한다(수집 실행 시, 사전 준비 스크립트에서도 사용).
.PARAMETER Tool
    Get-IRTool 결과. 또는 -Path와 -Expected를 직접 지정.
.OUTPUTS
    {Match, Expected, Actual, Message}. Sha256이 빈 값(미확정)이면 불일치. 예외 없음.
#>
function Test-IRToolHash {
    [CmdletBinding(DefaultParameterSetName = 'ByTool')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'ByTool')][object]$Tool,
        [Parameter(Mandatory = $true, ParameterSetName = 'ByPath')][string]$Path,
        [Parameter(Mandatory = $true, ParameterSetName = 'ByPath')][AllowEmptyString()][string]$Expected
    )
    if ($PSCmdlet.ParameterSetName -eq 'ByTool') {
        $Path = [string]$Tool.FullPath
        $Expected = [string]$Tool.Sha256
    }
    $result = [pscustomobject]@{ Match = $false; Expected = $Expected.ToUpperInvariant(); Actual = ''; Message = '' }
    if ([string]::IsNullOrWhiteSpace($Expected)) { $result.Message = 'tools.json의 Sha256이 미확정(빈 값)입니다.'; return $result }
    if ([string]::IsNullOrWhiteSpace($Path) -or -not [IO.File]::Exists($Path)) { $result.Message = "도구 파일이 없습니다: $Path"; return $result }
    try {
        $result.Actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash.ToUpperInvariant()
    }
    catch {
        $result.Message = "해시 계산 실패: $($_.Exception.Message)"
        return $result
    }
    $result.Match = ($result.Actual -eq $result.Expected)
    if (-not $result.Match) { $result.Message = ('해시 불일치: expected={0} actual={1}' -f $result.Expected, $result.Actual) }
    return $result
}

# 목적: 도구가 띄운 프로세스와 그 자식 프로세스를 모두 종료한다(시간 초과 시에만 사용).
# 입력: 도구 프로세스 ID. 출력: 없음. 실패해도 예외를 던지지 않는다.
function Stop-ToolProcessTree {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([int]$ProcessId)
    try {
        $children = @(Get-CimInstance -ClassName Win32_Process -Filter ("ParentProcessId = {0}" -f $ProcessId) -ErrorAction Stop)
        foreach ($c in $children) { Stop-ToolProcessTree -ProcessId ([int]$c.ProcessId) }
    }
    catch { Write-Verbose ('자식 프로세스 조회 실패: ' + $_.Exception.Message) }
    if ($PSCmdlet.ShouldProcess("PID $ProcessId", '도구 프로세스 종료')) {
        try { Stop-Process -Id $ProcessId -Force -ErrorAction Stop } catch { Write-Verbose ('도구 종료 실패: ' + $_.Exception.Message) }
    }
}

# 목적: 사용(시도)한 도구를 system.json Tools 목록용으로 기록한다. 같은 이름은 한 번만.
# 입력: 도구 항목, 실제 해시, 확인 여부. 출력: 없음.
function Add-ToolUsage {
    param($Tool, [string]$Sha256, [bool]$Verified)
    $existing = $script:ToolUsage | Where-Object { $_.Name -eq $Tool.Name } | Select-Object -First 1
    if ($existing) {
        if (-not $Verified) { $existing.Verified = $false }
        return
    }
    $script:ToolUsage.Add([pscustomobject][ordered]@{ Name = $Tool.Name; Version = $Tool.Version; Sha256 = $Sha256; Verified = $Verified })
}

<#
.SYNOPSIS
    승인 도구를 실행한다. 등록 확인 → 해시 확인 → 인자 템플릿 치환 → 실행.
.PARAMETER Name
    tools.json의 Name.
.PARAMETER Role
    tools.json의 Role(예: RawFileCopy, MemoryAcquisition).
.PARAMETER Parameters
    자리표시자 값. 예: @{ Source = 'C:\...'; OutputDir = 'D:\...'; OutputName = 'SYSTEM' }.
.PARAMETER TimeoutSeconds
    0이면 무제한. 시간이 지나면 도구 프로세스만 종료한다.
.OUTPUTS
    {Executed, ExitCode, StdOut, StdErr, TimedOut, ToolName, Version, Sha256, StartTime_UTC, EndTime_UTC, ErrorCode, Message}.
    실행 전 단계 실패: Executed=$false. 미등록 → ErrorCode 'NotSupported', 파일 없음·해시 불일치·템플릿 오류 → 'QueryFailed'.
    실행 후 종료 코드가 도구의 SuccessExitCode(기본 0)와 다르거나 시간 초과: Executed=$true, ErrorCode 'QueryFailed', Message에 종료 코드와 오류 출력.
    예외 없음.
#>
function Invoke-IRTool {
    [CmdletBinding(DefaultParameterSetName = 'ByRole')]
    param(
        [Parameter(Mandatory = $true, ParameterSetName = 'ByName')][string]$Name,
        [Parameter(Mandatory = $true, ParameterSetName = 'ByRole')][string]$Role,
        [hashtable]$Parameters = @{},
        [ValidateRange(0, 86400)][int]$TimeoutSeconds = 0
    )
    $result = [pscustomobject]@{
        Executed = $false; ExitCode = $null; StdOut = ''; StdErr = ''; TimedOut = $false
        ToolName = ''; Version = ''; Sha256 = ''; StartTime_UTC = ''; EndTime_UTC = ''
        ErrorCode = ''; Message = ''
    }
    if ($null -eq $script:ToolState) {
        $result.ErrorCode = 'QueryFailed'; $result.Message = 'Initialize-IRToolSet가 호출되지 않았습니다.'
        return $result
    }

    $tool = if ($PSCmdlet.ParameterSetName -eq 'ByName') { Get-IRTool -Name $Name } else { Get-IRTool -Role $Role }
    $result.ToolName = $tool.Name; $result.Version = $tool.Version
    if (-not $tool.Registered) {
        $result.ErrorCode = 'NotSupported'
        $result.Message = ('tools.json에 등록되지 않은 도구입니다: {0}' -f $(if ($PSCmdlet.ParameterSetName -eq 'ByName') { "Name=$Name" } else { "Role=$Role" }))
        return $result
    }

    $hash = Test-IRToolHash -Tool $tool
    $result.Sha256 = $hash.Actual
    if (-not $hash.Match) {
        Add-ToolUsage -Tool $tool -Sha256 $hash.Actual -Verified $false
        $result.ErrorCode = 'QueryFailed'; $result.Message = ('{0} 실행 안 함: {1}' -f $tool.Name, $hash.Message)
        return $result
    }

    # 인자 템플릿 치환
    $argParts = New-Object System.Collections.Generic.List[string]
    foreach ($template in $tool.Arguments) {
        # 한 번만 훑어서 치환한다(값 안에 '{X}' 같은 글자가 있어도 다시 치환하지 않음).
        $sb = New-Object Text.StringBuilder
        $pos = 0
        foreach ($m in [regex]::Matches($template, '\{(\w+)\}')) {
            $k = $m.Groups[1].Value
            if (-not $Parameters.ContainsKey($k)) {
                $result.ErrorCode = 'QueryFailed'; $result.Message = ('{0} 실행 안 함: 자리표시자 값이 없습니다: {1}' -f $tool.Name, $m.Value)
                return $result
            }
            [void]$sb.Append($template.Substring($pos, $m.Index - $pos)).Append([string]$Parameters[$k])
            $pos = $m.Index + $m.Length
        }
        [void]$sb.Append($template.Substring($pos))
        $argParts.Add((ConvertTo-ToolArgument -Value $sb.ToString()))
    }

    $process = $null
    $driverLock = $null
    $ownsDriverLock = $false
    try {
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = $tool.FullPath
        $psi.Arguments = ($argParts -join ' ')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        $psi.StandardOutputEncoding = $oem
        $psi.StandardErrorEncoding = $oem
        $psi.WorkingDirectory = $script:ToolState.WorkingDirectory
        if ($tool.Role -eq 'MemoryAcquisition') {
            # Concurrent captures would start and stop the same kernel driver service.
            $driverLock = New-Object Threading.Mutex($false, 'Global\SkyLogisIRWinPmemCapture')
            try { $ownsDriverLock = $driverLock.WaitOne(0) }
            catch [Threading.AbandonedMutexException] { $ownsDriverLock = $true }
            if (-not $ownsDriverLock) { throw 'Another collector is acquiring physical memory on this host.' }
            # WinPmem extracts its kernel driver here before the Service Control Manager loads it.
            $driverTemp = Join-Path ([Environment]::GetFolderPath('Windows')) 'Temp'
            if (-not [IO.Directory]::Exists($driverTemp)) { throw 'Windows driver temporary directory is unavailable.' }
            $psi.EnvironmentVariables['TEMP'] = $driverTemp
            $psi.EnvironmentVariables['TMP'] = $driverTemp
        }

        Add-ToolUsage -Tool $tool -Sha256 $hash.Actual -Verified $true
        $result.StartTime_UTC = Get-ToolUtcNow
        $process = [Diagnostics.Process]::Start($psi)
        $result.Executed = $true
        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $waitMs = if ($TimeoutSeconds -gt 0) { $TimeoutSeconds * 1000 } else { -1 }
        if (-not $process.WaitForExit($waitMs)) {
            $result.TimedOut = $true
            Stop-ToolProcessTree -ProcessId $process.Id
            [void]$process.WaitForExit(5000)
        }
        else {
            $process.WaitForExit()   # 비동기 출력 읽기 완료 대기
        }
        $result.EndTime_UTC = Get-ToolUtcNow
        # 자식 프로세스가 파이프를 계속 잡고 있어도 멈추지 않도록 출력 읽기 대기에 상한을 둔다.
        if ($stdoutTask.Wait(5000)) { $result.StdOut = $stdoutTask.Result }
        if ($stderrTask.Wait(5000)) { $result.StdErr = $stderrTask.Result }
        $result.ExitCode = $process.ExitCode

        if ($result.TimedOut) {
            $result.ErrorCode = 'QueryFailed'
            $result.Message = ('{0} 시간 초과({1}초)로 종료함' -f $tool.Name, $TimeoutSeconds)
        }
        elseif ($result.ExitCode -ne $tool.SuccessExitCode) {
            $err = ([string]$result.StdErr).Trim()
            if (-not $err) { $err = ([string]$result.StdOut).Trim() }
            if ($err.Length -gt 500) { $err = $err.Substring(0, 500) + '...' }
            $result.ErrorCode = 'QueryFailed'
            $result.Message = ('{0} exit={1} {2}' -f $tool.Name, $result.ExitCode, $err)
        }
    }
    catch {
        if (-not $result.EndTime_UTC) { $result.EndTime_UTC = Get-ToolUtcNow }
        $result.ErrorCode = 'QueryFailed'
        $result.Message = ('{0} 실행 오류: {1}' -f $tool.Name, $_.Exception.Message)
    }
    finally {
        if ($process) { $process.Dispose() }
        if ($ownsDriverLock) { $driverLock.ReleaseMutex() }
        if ($driverLock) { $driverLock.Dispose() }
    }
    return $result
}

<#
.SYNOPSIS
    이번 실행에서 해시를 확인하고 사용(시도)한 도구 목록. system.json의 Tools 키에 그대로 넣는다.
.OUTPUTS
    배열 [{Name, Version, Sha256, Verified}]. 없으면 빈 배열.
    Verified=$false: 해시 불일치·미확정·파일 없음으로 실행하지 않은 도구.
#>
function Get-IRToolUsage {
    [CmdletBinding()]
    [OutputType([object[]])]
    param()
    return @($script:ToolUsage.ToArray())
}

Export-ModuleMember -Function Initialize-IRToolSet, Get-IRTool, Test-IRToolHash, Invoke-IRTool, Get-IRToolUsage
