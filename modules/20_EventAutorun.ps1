#Requires -Version 5.1
<#
    20_EventAutorun.ps1  (FR-04 이벤트 및 자동 실행)
    결과: 20_event_autorun\evtx\, autorun\, users\<사용자명>_<RID>\
    진입 함수: Invoke-IRModule -Context. 내부 함수 접두사: EA.
    lib(Log → Tools → Common → Precheck)는 메인이 불러온 상태를 전제로 한다.
#>

#region evtx

# 목적: wevtutil.exe를 실행하고 종료 코드와 출력(표준 오류 포함)을 돌려준다.
# 입력: 인자 배열. 출력: {ExitCode, Output(문자열)}.
function Invoke-EAWevtutil {
    param([string[]]$ArgumentList)
    $exe = Join-Path $env:SystemRoot 'System32\wevtutil.exe'
    # Desktop 5.1 wraps redirected native stderr as ErrorRecords. Preserve the exit code
    # for absent/disabled channels instead of letting the caller's Stop abort all channels.
    $ErrorActionPreference = 'Continue'
    try {
        $lines = & $exe @ArgumentList 2>&1 | ForEach-Object { [string]$_ }
        return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = (@($lines) -join "`n").Trim() }
    }
    catch { return [pscustomobject]@{ ExitCode = -1; Output = $_.Exception.Message } }
}

# 목적: wevtutil 종료 코드를 항목 상태와 사유 코드로 바꾼다.
# 입력: 종료 코드. 출력: {Status, Code}.
function ConvertFrom-EAWevtutilExit {
    param([int]$ExitCode)
    switch ($ExitCode) {
        15007 { return [pscustomobject]@{ Status = 'ABSENT'; Code = 'TargetAbsent' } }   # ERROR_EVT_CHANNEL_NOT_FOUND
        5 { return [pscustomobject]@{ Status = 'FAILED'; Code = 'AccessDenied' } }
        default { return [pscustomobject]@{ Status = 'FAILED'; Code = 'QueryFailed' } }
    }
}

# 목적: wevtutil 출력에서 '키: 값' 한 줄을 찾는다(키는 영어로 고정 출력됨).
# 입력: 출력 문자열, 키 이름. 출력: 값 또는 $null.
function Get-EAWevtutilField {
    param([string]$Text, [string]$Key)
    $m = [regex]::Match($Text, ('(?m)^\s*{0}:\s*(.*?)\s*$' -f [regex]::Escape($Key)))
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

<#
.SYNOPSIS
    이벤트 채널 하나를 EVTX로 내보낸다(기간 필터 없이 전체).
.DESCRIPTION
    파일명: wevtutil gl의 logFileName에서 파일 이름 부분(winevt\Logs 원본 파일명).
            읽지 못하면 채널 이름의 '/'를 '%4'로 바꾼 이름.
    RecordCount: 내보내기 직전 wevtutil gli의 numberOfLogRecords.
    상태: 건수 >0 SUCCESS, 0 EMPTY(파일·acquisition 남김), 채널 없음 ABSENT, 권한·오류 FAILED.
          비활성 채널은 Reason에 'channel disabled'.
.PARAMETER Channel
    채널 이름(예: 'Microsoft-Windows-WMI-Activity/Operational').
.PARAMETER Config
    같은 채널의 wevtutil gl 결과(Invoke-EAWevtutil 반환값).
.PARAMETER FileName
    Get-EAEvtxFileName으로 정한 결과 파일명.
.OUTPUTS
    Invoke-IRCollectionItem 결과 형식 @{Status; RecordCount; Reason; OutputFile}.
#>
function Export-EAEventLog {
    param([string]$Channel, [pscustomobject]$Config, [string]$FileName)

    if ($Config.ExitCode -ne 0) {
        $e = ConvertFrom-EAWevtutilExit -ExitCode $Config.ExitCode
        return @{ Status = $e.Status; RecordCount = 0; OutputFile = ''
            Reason = ('{0}: wevtutil gl exit={1} {2}' -f $e.Code, $Config.ExitCode, $Config.Output) }
    }

    $fileName = $FileName
    $enabled = Get-EAWevtutilField -Text $Config.Output -Key 'enabled'
    $disabledNote = if ($enabled -eq 'false') { 'channel disabled' } else { '' }
    $relPath = '20_event_autorun\evtx\' + $fileName

    $gli = Invoke-EAWevtutil -ArgumentList @('gli', $Channel)
    if ($gli.ExitCode -ne 0) {
        $e = ConvertFrom-EAWevtutilExit -ExitCode $gli.ExitCode
        if ($gli.ExitCode -eq 2) { $e = [pscustomobject]@{ Status = 'ABSENT'; Code = 'TargetAbsent' } }   # 채널은 있으나 로그 파일이 아직 없음
        return @{ Status = $e.Status; RecordCount = 0; OutputFile = ''
            Reason = (@(('{0}: wevtutil gli exit={1} {2}' -f $e.Code, $gli.ExitCode, $gli.Output), $disabledNote) | Where-Object { $_ }) -join ' / ' }
    }
    $countText = Get-EAWevtutilField -Text $gli.Output -Key 'numberOfLogRecords'
    $count = 0L
    if (-not [long]::TryParse([string]$countText, [ref]$count)) { $count = 0L }

    $dest = Resolve-IROutputPath -RelativePath $relPath
    $epl = Invoke-EAWevtutil -ArgumentList @('epl', $Channel, $dest)
    if ($epl.ExitCode -ne 0) {
        $e = ConvertFrom-EAWevtutilExit -ExitCode $epl.ExitCode
        if ($e.Status -eq 'ABSENT') { $e = [pscustomobject]@{ Status = 'FAILED'; Code = 'QueryFailed' } }
        return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''
            Reason = (@(('{0}: wevtutil epl exit={1} {2}' -f $e.Code, $epl.ExitCode, $epl.Output), $disabledNote) | Where-Object { $_ }) -join ' / ' }
    }

    $status = if ($count -gt 0) { 'SUCCESS' } else { 'EMPTY' }
    # acquisition Status는 파일 확보 결과다. 0건 로그도 원본 그대로 내보냈으면 SUCCESS(collection_log만 EMPTY).
    Write-IRAcquisitionLog -ItemId 'FR-04' -SourcePath $Channel -OriginalName $fileName -OutputFile $relPath `
        -Method 'WevtutilExport' -Status 'SUCCESS' -AcquiredTime_UTC (Get-IRUtcNow)
    return @{ Status = $status; RecordCount = $count; Reason = $disabledNote; OutputFile = $relPath }
}

# 목적: 결과 파일명을 정한다. wevtutil gl의 logFileName에서 파일 이름 부분(원본 파일명),
#       읽지 못하면 채널 이름의 '/'를 '%4'로 바꾼 이름.
# 입력: 채널 이름, gl 결과. 출력: 파일명.
function Get-EAEvtxFileName {
    param([string]$Channel, [pscustomobject]$Config)
    if ($Config.ExitCode -eq 0) {
        $logFileName = Get-EAWevtutilField -Text $Config.Output -Key 'logFileName'
        if ($logFileName) {
            $leaf = Split-Path -Path $logFileName -Leaf
            if ($leaf -and $leaf.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -lt 0) { return $leaf }
        }
    }
    return $Channel.Replace('/', '%4') + '.evtx'
}

# 목적: collect.json의 EventChannels 전체를 채널마다 한 행씩 수집한다.
# 입력: 컨텍스트. 출력: 없음(collection_log 기록).
function Invoke-EAEvtxCollection {
    param([pscustomobject]$Context)
    $channels = @($Context.Config.EventChannels)
    if ($Context.Config.PSObject.Properties['ConditionalEventChannels']) {
        foreach ($conditional in @($Context.Config.ConditionalEventChannels)) {
            $start = Get-IRUtcNow
            try {
                $service = Get-Service -Name $conditional.Service -ErrorAction Stop
                if ($service) { $channels += [string]$conditional.Channel }
            }
            catch {
                $status = if ($_.FullyQualifiedErrorId -like 'NoServiceFoundForGivenName*') { 'UNSUPPORTED' } else { 'FAILED' }
                $reason = if ($status -eq 'UNSUPPORTED') { 'NotSupported: optional role service not installed: ' + $conditional.Service } else { $_.Exception.Message }
                Write-IRCollectionLog -ItemId 'FR-04' -ItemName ([string]$conditional.Channel) -Source ([string]$conditional.Channel) -StartTime_UTC $start -EndTime_UTC (Get-IRUtcNow) -Status $status -RecordCount 0 -Reason $reason
            }
        }
    }
    $channels = @($channels | Select-Object -Unique)
    $dir = New-IROutputDirectory -RelativePath '20_event_autorun\evtx'

    foreach ($ch in $channels) {
        # ItemName은 실제 파일명이므로 gl을 먼저 한 번 실행해 이름을 정하고, 같은 결과를 내보내기에도 쓴다.
        $gl = Invoke-EAWevtutil -ArgumentList @('gl', $ch)
        $fileName = Get-EAEvtxFileName -Channel $ch -Config $gl

        Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName $fileName -Source $ch -ScriptBlock {
            if (-not $dir) { throw '결과 폴더 20_event_autorun\evtx를 만들 수 없습니다.' }
            Export-EAEventLog -Channel $ch -Config $gl -FileName $fileName
        }
    }
}

#endregion

#region autorun - services

<#
.SYNOPSIS
    서비스 목록을 services.csv로 저장한다(Win32_Service만, 커널 드라이버 제외).
.DESCRIPTION
    필수: Name, State, PathName. PathName이 원본에 없으면 빈 칸, ErrorReason도 비운다.
    Account는 Win32_Service.StartName(LocalSystem 등 이름 그대로).
    조회 자체가 실패하면 래퍼가 FAILED와 상태 표시 행을 남긴다.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAServiceCollection {
    $cols = @('Name', 'DisplayName', 'Description', 'State', 'StartMode', 'PathName', 'Account')
    $rel = '20_event_autorun\autorun\services.csv'
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'services' -Source 'Win32_Service' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $services = @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop)
        $observed = Get-IRUtcNow
        $rows = foreach ($s in $services) {
            [pscustomobject]@{
                Name             = [string]$s.Name
                DisplayName      = [string]$s.DisplayName
                Description      = [string]$s.Description
                State            = [string]$s.State
                StartMode        = [string]$s.StartMode
                PathName         = [string]$s.PathName
                Account          = [string]$s.StartName
                ObservedTime_UTC = $observed
                ErrorReason      = ''
            }
        }
        $status = Resolve-IRItemStatus -Rows $rows -RequiredColumns @('Name', 'State', 'PathName')
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows -Status $status
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ''; OutputFile = $rel }
    }
}

#endregion

#region autorun - scheduled_tasks

# 목적: 작업 스케줄러 COM 서비스에 연결한다(읽기 전용으로만 사용).
# 입력: 없음. 출력: Schedule.Service COM 객체. 실패하면 예외.
function Connect-EATaskService {
    $service = New-Object -ComObject 'Schedule.Service'
    $service.Connect()
    return $service
}

# 목적: 트리거 하나를 문서 형식 문자열로 바꾼다.
#       '<유형>' 또는 '<유형> <StartBoundary 원문>', Event는 'Event <Subscription 원문>'.
# 입력: ITrigger COM 객체. 출력: 문자열.
function ConvertTo-EATriggerText {
    param($Trigger)
    # TASK_TRIGGER_TYPE2 (10은 미사용 번호)
    $types = @{
        0 = 'Event'; 1 = 'Once'; 2 = 'Daily'; 3 = 'Weekly'; 4 = 'Monthly'; 5 = 'MonthlyDOW'
        6 = 'Idle'; 7 = 'Registration'; 8 = 'Boot'; 9 = 'Logon'; 11 = 'SessionStateChange'; 12 = 'Custom'
    }
    $typeId = [int]$Trigger.Type
    $type = if ($types.ContainsKey($typeId)) { $types[$typeId] } else { 'Custom' }
    switch ($type) {
        'Event' { return ('Event ' + [string]$Trigger.Subscription).TrimEnd() }
        { $_ -in 'Once', 'Daily', 'Weekly', 'Monthly', 'MonthlyDOW' } { return ($type + ' ' + [string]$Trigger.StartBoundary).TrimEnd() }
        default { return $type }
    }
}

# 목적: 동작 하나를 문자열로 바꾼다. Exec: '실행 파일 인자', ComHandler: 'ComHandler <ClassId> <Data>'.
# 입력: IAction COM 객체. 출력: 문자열.
function ConvertTo-EAActionText {
    param($Action)
    switch ([int]$Action.Type) {
        0 { return ([string]$Action.Path + ' ' + [string]$Action.Arguments).TrimEnd() }
        5 { return ('ComHandler ' + [string]$Action.ClassId + ' ' + [string]$Action.Data).TrimEnd() }
        6 { return 'SendEmail' }
        7 { return 'ShowMessage' }
        default { return ('ActionType' + [int]$Action.Type) }
    }
}

# 목적: COM 날짜 값을 UTC 문자열로. 실행 이력 없음(1999-11-30 등 2000년 이전)·값 없음은 빈 칸.
# 입력: DateTime(현지). 출력: 문자열.
function ConvertTo-EATaskTime {
    param($Value)
    if ($null -eq $Value -or -not ($Value -is [datetime])) { return '' }
    if ($Value.Year -lt 2000) { return '' }
    return ConvertTo-IRUtcString -DateTime $Value -AssumeKind Local
}

# 목적: 작업 하나를 scheduled_tasks.csv 행으로 만든다. 칸별로 읽기 실패를 ErrorReason에 남긴다.
# 입력: IRegisteredTask, 폴더 경로. 출력: 행 객체.
function ConvertTo-EATaskRow {
    param($Task, [string]$FolderPath)
    $errors = New-Object System.Collections.Generic.List[string]
    $taskPath = if ($FolderPath -eq '\') { '\' } else { $FolderPath + '\' }
    $row = [ordered]@{
        TaskPath = $taskPath; TaskName = [string]$Task.Name; State = ''; Author = ''
        Triggers = ''; Actions = ''; Account = ''; LastRunTime_UTC = ''; NextRunTime_UTC = ''
        ObservedTime_UTC = (Get-IRUtcNow); ErrorReason = ''
    }

    try {
        $states = @{ 0 = 'Unknown'; 1 = 'Disabled'; 2 = 'Queued'; 3 = 'Ready'; 4 = 'Running' }   # TASK_STATE
        $stateId = [int]$Task.State
        $row.State = if ($states.ContainsKey($stateId)) { $states[$stateId] } else { [string]$stateId }
    }
    catch { $errors.Add(('{0}: State' -f (Get-IRErrorCode -ErrorRecord $_))) }

    $definition = $null
    try { $definition = $Task.Definition }
    catch {
        $code = Get-IRErrorCode -ErrorRecord $_
        foreach ($c in 'Author', 'Triggers', 'Actions', 'Account') { $errors.Add(('{0}: {1}' -f $code, $c)) }
    }
    if ($definition) {
        try { $row.Author = [string]$definition.RegistrationInfo.Author } catch { $errors.Add(('{0}: Author' -f (Get-IRErrorCode -ErrorRecord $_))) }
        try {
            $row.Triggers = ConvertTo-IRJsonArray -Values @(foreach ($tr in $definition.Triggers) { ConvertTo-EATriggerText -Trigger $tr })
        }
        catch { $errors.Add(('{0}: Triggers' -f (Get-IRErrorCode -ErrorRecord $_))) }
        try {
            $row.Actions = ConvertTo-IRJsonArray -Values @(foreach ($ac in $definition.Actions) { ConvertTo-EAActionText -Action $ac })
        }
        catch { $errors.Add(('{0}: Actions' -f (Get-IRErrorCode -ErrorRecord $_))) }
        try {
            $account = [string]$definition.Principal.UserId
            if (-not $account) { $account = [string]$definition.Principal.GroupId }
            $row.Account = $account
        }
        catch { $errors.Add(('{0}: Account' -f (Get-IRErrorCode -ErrorRecord $_))) }
    }

    try { $row.LastRunTime_UTC = ConvertTo-EATaskTime -Value $Task.LastRunTime } catch { $errors.Add(('{0}: LastRunTime_UTC' -f (Get-IRErrorCode -ErrorRecord $_))) }
    try { $row.NextRunTime_UTC = ConvertTo-EATaskTime -Value $Task.NextRunTime } catch { $errors.Add(('{0}: NextRunTime_UTC' -f (Get-IRErrorCode -ErrorRecord $_))) }

    $row.ErrorReason = Join-IRErrorReason -Entries $errors.ToArray()
    return [pscustomobject]$row
}

<#
.SYNOPSIS
    예약 작업을 scheduled_tasks.csv로 저장한다(작업 스케줄러 COM, 숨김 작업 포함, 읽기 전용).
.DESCRIPTION
    CIM(Get-ScheduledTask)은 Monthly·MonthlyDOW·Custom 트리거를 구분하지 못해 COM의 트리거 유형 번호를 쓴다.
    필수: TaskPath, TaskName, Actions. Triggers, Actions는 JSON 배열 문자열.
    SD를 지운 숨김 작업(API로 보이지 않는 작업)은 범위에서 제외한다.
    하위 폴더를 열지 못하면 그 폴더만 빼고 PARTIAL, Reason에 폴더 목록.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAScheduledTaskCollection {
    $cols = @('TaskPath', 'TaskName', 'State', 'Author', 'Triggers', 'Actions', 'Account', 'LastRunTime_UTC', 'NextRunTime_UTC')
    $rel = '20_event_autorun\autorun\scheduled_tasks.csv'
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'scheduled_tasks' -Source 'Schedule.Service (COM)' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $service = Connect-EATaskService
        $rows = New-Object System.Collections.Generic.List[object]
        $failedFolders = New-Object System.Collections.Generic.List[string]
        $pending = New-Object System.Collections.Generic.Stack[object]
        $pending.Push($service.GetFolder('\'))
        while ($pending.Count -gt 0) {
            $folder = $pending.Pop()
            $folderPath = [string]$folder.Path
            try {
                foreach ($task in $folder.GetTasks(1)) { $rows.Add((ConvertTo-EATaskRow -Task $task -FolderPath $folderPath)) }   # 1 = 숨김 작업 포함
                foreach ($sub in $folder.GetFolders(0)) { $pending.Push($sub) }
            }
            catch {
                $failedFolders.Add(('{0} ({1}: {2})' -f $folderPath, (Get-IRErrorCode -ErrorRecord $_), $_.Exception.Message))
            }
        }
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($service)

        $partial = $failedFolders.Count -gt 0
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('TaskPath', 'TaskName', 'Actions') -PartialItem:$partial
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        $reason = if ($partial) { 'Folder not readable: ' + ($failedFolders -join '; ') } else { '' }
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = $reason; OutputFile = $rel }
    }
}

#endregion

#region 레지스트리 공통(run_keys, winlogon, proxy)

# 목적: 대상 사용자를 하이브 로드 여부로 나눈다(레지스트리 항목용).
# 입력: Invoke-IRModule이 만든 사용자 정보 {Users, UserError}.
# 출력: {Loaded(사용자 배열), Notes(Reason에 넣을 문자열 배열)}. 미로드·고아 프로필·목록 조회 실패를 Notes에 남긴다.
function Get-EAHiveScope {
    param([pscustomobject]$UserInfo)
    $notes = New-Object System.Collections.Generic.List[string]
    if ($UserInfo.UserError) { $notes.Add($UserInfo.UserError) }
    $loaded = @($UserInfo.Users | Where-Object { $_.HiveLoaded -and $_.UserSid })
    $notLoaded = @($UserInfo.Users | Where-Object { -not ($_.HiveLoaded -and $_.UserSid) } | ForEach-Object { $_.Label })
    if ($notLoaded.Count -gt 0) { $notes.Add('Hive not loaded: ' + ($notLoaded -join ', ')) }
    return [pscustomobject]@{ Loaded = $loaded; Notes = $notes }
}

<#
.SYNOPSIS
    레지스트리 키(필요하면 하위 키까지)의 값을 run_keys·winlogon 형식 행으로 만든다.
.PARAMETER Hive
    LocalMachine 또는 Users.
.PARAMETER KeyPath
    CSV에 쓸 KeyPath(하이브·SID 제외, 예: 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run').
.PARAMETER User
    HKU일 때 대상 사용자(Get-IRTargetUser 항목). HKLM이면 $null.
.PARAMETER Recurse
    하위 키 값까지 읽는다(RunOnceEx).
.PARAMETER Redact
    ValueData를 '<REDACTED>'로 바꿀 값 이름.
.OUTPUTS
    {Rows, KeyErrors}. 키가 없으면 둘 다 비어 있다. 키를 열지 못하면 KeyErrors에 '<경로> (<코드>)'.
#>
function Get-EARegistryValueSet {
    param(
        [ValidateSet('LocalMachine', 'Users')][string]$Hive,
        [string]$KeyPath,
        $User,
        [switch]$Recurse,
        [string[]]$Redact = @()
    )
    $rows = New-Object System.Collections.Generic.List[object]
    $keyErrors = New-Object System.Collections.Generic.List[string]
    $prefix = if ($Hive -eq 'Users') { $User.UserSid + '\' } else { '' }
    $hiveName = if ($Hive -eq 'Users') { 'HKU' } else { 'HKLM' }
    $userName = if ($User) { [string]$User.UserName } else { '' }
    $userSid = if ($User) { [string]$User.UserSid } else { '' }
    $userError = if ($User) { [string]$User.ErrorReason } else { '' }

    $pending = New-Object System.Collections.Generic.Queue[string]
    $pending.Enqueue($KeyPath)
    while ($pending.Count -gt 0) {
        $path = $pending.Dequeue()
        $r = Get-IRRegistryValue -Hive $Hive -SubKey ($prefix + $path)
        if ($r.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $r.KeyPath, $r.ErrorCode)); continue }
        if (-not $r.KeyFound) { continue }
        foreach ($v in $r.Values) {
            $entries = @($userError)
            $data = $v.Data
            if ($v.ErrorCode) { $entries += ('{0}: ValueData' -f $v.ErrorCode); $data = '' }
            elseif ($Redact -contains $v.Name) { $data = '<REDACTED>' }
            $rows.Add([pscustomobject]@{
                    Hive = $hiveName; UserName = $userName; UserSid = $userSid; KeyPath = $path
                    ValueName = $v.Name; ValueData = $data
                    ObservedTime_UTC = (Get-IRUtcNow); ErrorReason = (Join-IRErrorReason -Entries $entries)
                })
        }
        if ($Recurse) {
            $sub = Get-IRRegistrySubKeyName -Hive $Hive -SubKey ($prefix + $path)
            if ($sub.ErrorCode) { $keyErrors.Add(('{0} (subkeys: {1})' -f $sub.KeyPath, $sub.ErrorCode)); continue }
            foreach ($n in $sub.Names) { $pending.Enqueue($path + '\' + $n) }
        }
    }
    return [pscustomobject]@{ Rows = $rows.ToArray(); KeyErrors = $keyErrors.ToArray() }
}

#endregion

#region autorun - run_keys

<#
.SYNOPSIS
    Run 계열 키를 run_keys.csv로 저장한다(HKLM + 로드된 HKU, 읽기 전용, reg load 없음).
.DESCRIPTION
    HKLM: Run, RunOnce, RunOnceEx(하위 키 포함), Policies\Explorer\Run, WOW6432Node의 Run·RunOnce.
    HKU : Run, RunOnce, RunOnceEx(하위 키 포함), Policies\Explorer\Run.
    필수: KeyPath, ValueName, ValueData. 값은 원본 그대로(환경 변수 펼치지 않음, MULTI_SZ는 JSON 배열).
    하이브 미로드 사용자·키 접근 실패가 있으면 PARTIAL(0행이어도), Reason에 목록.
.PARAMETER UserInfo
    Invoke-IRModule이 만든 사용자 정보 {Users, UserError}.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EARunKeyCollection {
    param([pscustomobject]$UserInfo)
    $cols = @('Hive', 'UserName', 'UserSid', 'KeyPath', 'ValueName', 'ValueData')
    $rel = '20_event_autorun\autorun\run_keys.csv'
    $scope = Get-EAHiveScope -UserInfo $UserInfo
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'run_keys' -Source 'HKLM, HKU\<SID> Run/RunOnce/RunOnceEx/Policies\Explorer\Run' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $cv = 'SOFTWARE\Microsoft\Windows\CurrentVersion'
        $machineKeys = @(
            @{ Path = "$cv\Run"; Recurse = $false }, @{ Path = "$cv\RunOnce"; Recurse = $false }, @{ Path = "$cv\RunOnceEx"; Recurse = $true },
            @{ Path = "$cv\Policies\Explorer\Run"; Recurse = $false },
            @{ Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Recurse = $false },
            @{ Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce'; Recurse = $false }
        )
        $ucv = 'Software\Microsoft\Windows\CurrentVersion'
        $userKeys = @(
            @{ Path = "$ucv\Run"; Recurse = $false }, @{ Path = "$ucv\RunOnce"; Recurse = $false }, @{ Path = "$ucv\RunOnceEx"; Recurse = $true },
            @{ Path = "$ucv\Policies\Explorer\Run"; Recurse = $false }
        )

        $rows = New-Object System.Collections.Generic.List[object]
        $keyErrors = New-Object System.Collections.Generic.List[string]
        foreach ($k in $machineKeys) {
            $r = Get-EARegistryValueSet -Hive LocalMachine -KeyPath $k.Path -Recurse:([bool]$k.Recurse)
            foreach ($x in $r.Rows) { $rows.Add($x) }
            foreach ($e in $r.KeyErrors) { $keyErrors.Add($e) }
        }
        foreach ($u in $scope.Loaded) {
            foreach ($k in $userKeys) {
                $r = Get-EARegistryValueSet -Hive Users -KeyPath $k.Path -User $u -Recurse:([bool]$k.Recurse)
                foreach ($x in $r.Rows) { $rows.Add($x) }
                foreach ($e in $r.KeyErrors) { $keyErrors.Add($e) }
            }
        }

        $notes = New-Object System.Collections.Generic.List[string]
        foreach ($n in $scope.Notes) { $notes.Add($n) }
        if ($keyErrors.Count -gt 0) { $notes.Add('Key not readable: ' + ($keyErrors -join ', ')) }
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('KeyPath', 'ValueName', 'ValueData') -PartialItem:($notes.Count -gt 0)
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ($notes -join ' / '); OutputFile = $rel }
    }
}

#endregion

#region autorun - startup_folders

# 목적: 사용자 셸 폴더 경로의 환경 변수를 "그 사용자" 프로필 기준으로 펼친다.
#       %USERPROFILE%, %APPDATA%, %LOCALAPPDATA%는 대상 프로필로, 나머지는 시스템 환경 변수로.
# 입력: 원문 경로, 프로필 경로(AllUsers면 빈 값). 출력: 펼친 경로.
function Expand-EAShellFolderPath {
    param([string]$RawPath, [string]$ProfilePath)
    $path = $RawPath
    if ($ProfilePath) {
        $map = [ordered]@{
            '%USERPROFILE%'  = $ProfilePath
            '%APPDATA%'      = (Join-Path $ProfilePath 'AppData\Roaming')
            '%LOCALAPPDATA%' = (Join-Path $ProfilePath 'AppData\Local')
        }
        foreach ($k in $map.Keys) {
            $path = [regex]::Replace($path, [regex]::Escape($k), $map[$k].Replace('$', '$$'), 'IgnoreCase')
        }
    }
    return [Environment]::ExpandEnvironmentVariables($path)
}

# 목적: 바로가기(.lnk)의 실행 대상 경로를 읽는다(WScript.Shell, 읽기만 하고 Save하지 않음).
#       WScript는 손상된 파일에도 오류 없이 빈 값을 돌려주므로 LNK 헤더(4C 00 00 00)를 먼저 확인한다.
# 입력: WScript.Shell 객체, .lnk 경로. 출력: {Target, ErrorCode}.
function Get-EAShortcutTarget {
    param($Shell, [string]$Path)
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $head = New-Object byte[] 4
            $read = $fs.Read($head, 0, 4)
        }
        finally { $fs.Dispose() }
        if ($read -lt 4 -or $head[0] -ne 0x4C -or $head[1] -ne 0 -or $head[2] -ne 0 -or $head[3] -ne 0) {
            return [pscustomobject]@{ Target = ''; ErrorCode = 'QueryFailed' }
        }
        return [pscustomobject]@{ Target = [string]$Shell.CreateShortcut($Path).TargetPath; ErrorCode = '' }
    }
    catch {
        return [pscustomobject]@{ Target = ''; ErrorCode = (Get-IRErrorCode -ErrorRecord $_) }
    }
}

# 목적: 시작 폴더 하나의 최상위 파일(숨김 포함)을 행으로 만든다.
# 입력: 범위(AllUsers/User), 사용자(또는 $null), 폴더 경로, WScript.Shell.
# 출력: {Rows, Error}. 폴더가 없으면 둘 다 비어 있다. 폴더를 열지 못하면 Error에 '<경로> (<코드>)'.
function Get-EAStartupFolderSet {
    param([string]$Scope, $User, [string]$FolderPath, $Shell)
    $rows = New-Object System.Collections.Generic.List[object]
    if (-not [IO.Directory]::Exists($FolderPath)) { return [pscustomobject]@{ Rows = @(); Error = '' } }
    try {
        $files = @(Get-ChildItem -LiteralPath $FolderPath -Force -File -ErrorAction Stop)
    }
    catch {
        return [pscustomobject]@{ Rows = @(); Error = ('{0} ({1})' -f $FolderPath, (Get-IRErrorCode -ErrorRecord $_)) }
    }
    foreach ($f in $files) {
        $entries = @()
        if ($User) { $entries += [string]$User.ErrorReason }
        $target = ''
        if ($f.Extension -ieq '.lnk') {
            $t = Get-EAShortcutTarget -Shell $Shell -Path $f.FullName
            $target = $t.Target
            if ($t.ErrorCode) { $entries += ('{0}: TargetPath' -f $t.ErrorCode) }
        }
        $rows.Add([pscustomobject]@{
                Scope             = $Scope
                UserName          = $(if ($User) { [string]$User.UserName } else { '' })
                UserSid           = $(if ($User) { [string]$User.UserSid } else { '' })
                FolderPath        = $FolderPath
                FileName          = $f.Name
                TargetPath        = $target
                CreationTime_UTC  = (ConvertTo-IRUtcString -DateTime $f.CreationTimeUtc -AssumeKind Utc)
                LastWriteTime_UTC = (ConvertTo-IRUtcString -DateTime $f.LastWriteTimeUtc -AssumeKind Utc)
                ObservedTime_UTC  = (Get-IRUtcNow)
                ErrorReason       = (Join-IRErrorReason -Entries $entries)
            })
    }
    return [pscustomobject]@{ Rows = $rows.ToArray(); Error = '' }
}

# 목적: 기본 경로 + User Shell Folders 값 경로를 중복 없이(대소문자 무시) 돌려준다.
# 입력: 기본 경로, 레지스트리 조회 결과(Get-IRRegistryValue), 프로필 경로. 출력: 경로 배열.
function Get-EAStartupFolderPath {
    param([string]$DefaultPath, $RegistryResult, [string]$ProfilePath)
    $paths = New-Object System.Collections.Generic.List[string]
    $paths.Add($DefaultPath.TrimEnd('\'))
    if ($RegistryResult -and $RegistryResult.KeyFound) {
        foreach ($v in $RegistryResult.Values) {
            if ($v.ErrorCode -or -not $v.Data) { continue }
            $p = (Expand-EAShellFolderPath -RawPath $v.Data -ProfilePath $ProfilePath).TrimEnd('\')
            if (-not ($paths | Where-Object { $_ -ieq $p })) { $paths.Add($p) }
        }
    }
    return $paths.ToArray()
}

<#
.SYNOPSIS
    시작 폴더의 파일을 startup_folders.csv로 저장한다.
.DESCRIPTION
    AllUsers: %ProgramData%\...\StartUp + HKLM User Shell Folders 'Common Startup'.
    User    : <프로필>\AppData\Roaming\...\Startup + HKU\<SID> User Shell Folders 'Startup'
              (환경 변수는 그 사용자 프로필 기준으로 펼침). 같은 경로는 한 번만.
    하이브 미로드 사용자(고아 프로필 포함)는 기본 경로만 보고 PARTIAL(리디렉션 확인 불가).
    필수: FolderPath, FileName. TargetPath는 .lnk만(읽기 전용).
.PARAMETER UserInfo
    Invoke-IRModule이 만든 사용자 정보 {Users, UserError}.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAStartupFolderCollection {
    param([pscustomobject]$UserInfo)
    $cols = @('Scope', 'UserName', 'UserSid', 'FolderPath', 'FileName', 'TargetPath', 'CreationTime_UTC', 'LastWriteTime_UTC')
    $rel = '20_event_autorun\autorun\startup_folders.csv'
    $scope = Get-EAHiveScope -UserInfo $UserInfo
    $users = @($UserInfo.Users)
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'startup_folders' -Source 'Startup folders + User Shell Folders' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $shell = New-Object -ComObject 'WScript.Shell'
        $rows = New-Object System.Collections.Generic.List[object]
        $folderErrors = New-Object System.Collections.Generic.List[string]
        $usf = 'Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        $startupTail = 'Microsoft\Windows\Start Menu\Programs\Startup'

        # AllUsers
        $reg = Get-IRRegistryValue -Hive LocalMachine -SubKey "SOFTWARE\$usf" -ValueName 'Common Startup'
        if ($reg.ErrorCode) { $folderErrors.Add(('{0} ({1})' -f $reg.KeyPath, $reg.ErrorCode)) }
        $default = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\StartUp'
        foreach ($p in (Get-EAStartupFolderPath -DefaultPath $default -RegistryResult $reg -ProfilePath '')) {
            $r = Get-EAStartupFolderSet -Scope 'AllUsers' -User $null -FolderPath $p -Shell $shell
            foreach ($x in $r.Rows) { $rows.Add($x) }
            if ($r.Error) { $folderErrors.Add($r.Error) }
        }

        # User: 하이브가 로드된 사용자는 리디렉션 값까지, 그 밖의 사용자는 기본 경로만
        foreach ($u in $users) {
            $default = Join-Path $u.ProfilePath ('AppData\Roaming\' + $startupTail)
            $reg = $null
            if ($u.HiveLoaded -and $u.UserSid) {
                $reg = Get-IRRegistryValue -Hive Users -SubKey ('{0}\Software\{1}' -f $u.UserSid, $usf) -ValueName 'Startup'
                if ($reg.ErrorCode) { $folderErrors.Add(('{0} ({1})' -f $reg.KeyPath, $reg.ErrorCode)) }
            }
            foreach ($p in (Get-EAStartupFolderPath -DefaultPath $default -RegistryResult $reg -ProfilePath $u.ProfilePath)) {
                $r = Get-EAStartupFolderSet -Scope 'User' -User $u -FolderPath $p -Shell $shell
                foreach ($x in $r.Rows) { $rows.Add($x) }
                if ($r.Error) { $folderErrors.Add($r.Error) }
            }
        }
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)

        $notes = New-Object System.Collections.Generic.List[string]
        foreach ($n in $scope.Notes) { $notes.Add($n) }
        if ($folderErrors.Count -gt 0) { $notes.Add('Not readable: ' + ($folderErrors -join ', ')) }
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('FolderPath', 'FileName') -PartialItem:($notes.Count -gt 0)
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ($notes -join ' / '); OutputFile = $rel }
    }
}

#endregion

#region autorun - winlogon

<#
.SYNOPSIS
    Winlogon 키 자체의 값 전체를 winlogon.csv로 저장한다(HKLM + 로드된 HKU, 읽기 전용).
.DESCRIPTION
    하위 키(Notify, GPExtensions 등)와 WOW6432Node는 제외한다.
    DefaultPassword(자동 로그온 평문 암호)는 ValueData를 '<REDACTED>'로 기록한다.
    필수: KeyPath, ValueName. 하이브 미로드 사용자·키 접근 실패가 있으면 PARTIAL(0행이어도).
.PARAMETER UserInfo
    Invoke-IRModule이 만든 사용자 정보 {Users, UserError}.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAWinlogonCollection {
    param([pscustomobject]$UserInfo)
    $cols = @('Hive', 'UserName', 'UserSid', 'KeyPath', 'ValueName', 'ValueData')
    $rel = '20_event_autorun\autorun\winlogon.csv'
    $scope = Get-EAHiveScope -UserInfo $UserInfo
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'winlogon' -Source 'HKLM, HKU\<SID> ...\Windows NT\CurrentVersion\Winlogon' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $redact = @('DefaultPassword')
        $rows = New-Object System.Collections.Generic.List[object]
        $keyErrors = New-Object System.Collections.Generic.List[string]

        $r = Get-EARegistryValueSet -Hive LocalMachine -KeyPath 'SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -Redact $redact
        foreach ($x in $r.Rows) { $rows.Add($x) }
        foreach ($e in $r.KeyErrors) { $keyErrors.Add($e) }
        foreach ($u in $scope.Loaded) {
            $r = Get-EARegistryValueSet -Hive Users -KeyPath 'Software\Microsoft\Windows NT\CurrentVersion\Winlogon' -User $u -Redact $redact
            foreach ($x in $r.Rows) { $rows.Add($x) }
            foreach ($e in $r.KeyErrors) { $keyErrors.Add($e) }
        }

        $notes = New-Object System.Collections.Generic.List[string]
        foreach ($n in $scope.Notes) { $notes.Add($n) }
        if ($keyErrors.Count -gt 0) { $notes.Add('Key not readable: ' + ($keyErrors -join ', ')) }
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('KeyPath', 'ValueName') -PartialItem:($notes.Count -gt 0)
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ($notes -join ' / '); OutputFile = $rel }
    }
}

#endregion

#region autorun - wmi_subscriptions

# 목적: CIM 인스턴스에서 속성 값을 안전하게 꺼낸다(StrictMode 대응, 없으면 빈 문자열).
# 입력: 객체, 속성 이름. 출력: 문자열.
function Get-EAPropertyText {
    param($InputObject, [string]$Name)
    if ($null -eq $InputObject) { return '' }
    $p = $InputObject.PSObject.Properties[$Name]
    if ($p -and $null -ne $p.Value) { return [string]$p.Value }
    return ''
}

# 목적: Consumer 종류별로 실행 내용을 고른다.
#       CommandLine: CommandLineTemplate, ActiveScript: ScriptText(없으면 ScriptFileName), LogFile: FileName, 그 밖: 빈 칸.
# 입력: Consumer CIM 인스턴스. 출력: 문자열.
function Get-EAConsumerCommand {
    param($Consumer)
    switch ($Consumer.CimClass.CimClassName) {
        'CommandLineEventConsumer' { return (Get-EAPropertyText -InputObject $Consumer -Name 'CommandLineTemplate') }
        'ActiveScriptEventConsumer' {
            $text = Get-EAPropertyText -InputObject $Consumer -Name 'ScriptText'
            if ($text) { return $text }
            return (Get-EAPropertyText -InputObject $Consumer -Name 'ScriptFileName')
        }
        'LogFileEventConsumer' { return (Get-EAPropertyText -InputObject $Consumer -Name 'FileName') }
        default { return '' }
    }
}

<#
.SYNOPSIS
    WMI 영구 구독(root\subscription)을 wmi_subscriptions.csv로 저장한다(읽기 전용).
.DESCRIPTION
    __EventFilter, __EventConsumer(모든 하위 클래스), __FilterToConsumerBinding을 각각 조회한다.
    필수: ObjectType. 세 클래스 중 일부만 실패하면 PARTIAL, 모두 실패하면 FAILED(상태 표시 행).
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAWmiSubscriptionCollection {
    $cols = @('ObjectType', 'Name', 'ConsumerType', 'Query', 'Command', 'Filter', 'Consumer')
    $rel = '20_event_autorun\autorun\wmi_subscriptions.csv'
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'wmi_subscriptions' -Source 'root\subscription' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $rows = New-Object System.Collections.Generic.List[object]
        $failures = New-Object System.Collections.Generic.List[string]
        $codes = New-Object System.Collections.Generic.List[string]
        $classes = @(
            @{ Class = '__EventFilter'; Type = 'Filter' },
            @{ Class = '__EventConsumer'; Type = 'Consumer' },
            @{ Class = '__FilterToConsumerBinding'; Type = 'Binding' }
        )
        foreach ($c in $classes) {
            try {
                $items = @(Get-CimInstance -Namespace 'root\subscription' -ClassName $c.Class -ErrorAction Stop)
            }
            catch {
                $code = Get-IRErrorCode -ErrorRecord $_
                $codes.Add($code)
                $failures.Add(('{0} ({1}: {2})' -f $c.Class, $code, $_.Exception.Message))
                continue
            }
            foreach ($i in $items) {
                $row = [ordered]@{ ObjectType = $c.Type; Name = ''; ConsumerType = ''; Query = ''; Command = ''; Filter = ''; Consumer = ''
                    ObservedTime_UTC = (Get-IRUtcNow); ErrorReason = '' }
                switch ($c.Type) {
                    'Filter' {
                        $row.Name = Get-EAPropertyText -InputObject $i -Name 'Name'
                        $row.Query = Get-EAPropertyText -InputObject $i -Name 'Query'
                    }
                    'Consumer' {
                        $row.Name = Get-EAPropertyText -InputObject $i -Name 'Name'
                        $row.ConsumerType = [string]$i.CimClass.CimClassName
                        $row.Command = Get-EAConsumerCommand -Consumer $i
                    }
                    'Binding' {
                        $fp = $i.PSObject.Properties['Filter']; $cp = $i.PSObject.Properties['Consumer']
                        $row.Filter = if ($fp) { Get-EAPropertyText -InputObject $fp.Value -Name 'Name' } else { '' }
                        $row.Consumer = if ($cp) { Get-EAPropertyText -InputObject $cp.Value -Name 'Name' } else { '' }
                    }
                }
                $rows.Add([pscustomobject]$row)
            }
        }

        if ($failures.Count -eq $classes.Count) {
            $code = if ($codes.Contains('AccessDenied')) { 'AccessDenied' } else { 'QueryFailed' }
            $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Status 'FAILED' -ErrorReason $code
            return @{ Status = 'FAILED'; RecordCount = 0; Reason = ('{0}: {1}' -f $code, ($failures -join '; ')); OutputFile = $rel }
        }
        $partial = $failures.Count -gt 0
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('ObjectType') -PartialItem:$partial
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        $reason = if ($partial) { 'Query failed: ' + ($failures -join '; ') } else { '' }
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = $reason; OutputFile = $rel }
    }
}

#endregion

#region autorun - ifeo

# 목적: 레지스트리 키의 값 중 지정한 이름(없으면 전체)만 ifeo.csv 행으로 만든다.
# 입력: 조회 결과(Get-IRRegistryValue), 이미지 이름, 남길 값 이름(빈 배열이면 전체).
# 출력: 행 배열.
function ConvertTo-EAIfeoRow {
    param($RegistryResult, [string]$ImageName, [string[]]$Names = @())
    foreach ($v in $RegistryResult.Values) {
        if ($Names.Count -gt 0 -and $Names -notcontains $v.Name) { continue }
        [pscustomobject]@{
            KeyPath          = $RegistryResult.KeyPath
            ImageName        = $ImageName
            ValueName        = $v.Name
            ValueData        = $(if ($v.ErrorCode) { '' } else { $v.Data })
            ObservedTime_UTC = (Get-IRUtcNow)
            ErrorReason      = $(if ($v.ErrorCode) { '{0}: ValueData' -f $v.ErrorCode } else { '' })
        }
    }
}

<#
.SYNOPSIS
    IFEO와 SilentProcessExit 설정을 ifeo.csv로 저장한다(HKLM, 읽기 전용).
.DESCRIPTION
    IFEO\<이미지>: Debugger, GlobalFlag, VerifierDlls 중 하나라도 있으면 그 3개 값만 행으로 남긴다.
    IFEO\<이미지>\<필터 키>: FilterFullPath가 있으면(UseFilter 방식) 그 키의 FilterFullPath와 Debugger를 남긴다.
    SilentProcessExit\<이미지>: 값 전체를 남긴다.
    IFEO는 64비트 경로만 읽는다. Microsoft "Registry Keys Affected by WOW64"
    (learn.microsoft.com/windows/win32/winprog64/shared-registry-keys)에서 IFEO는 Windows 7/Server 2008 R2 이후
    Shared 키다(물리적으로 하나의 키가 64비트·32비트 뷰에 모두 보임). WOW6432Node 경로까지 읽으면 같은 행이 두 번 나온다.
    SilentProcessExit는 그 표에 없어 HKLM\SOFTWARE의 리디렉션을 따르므로 64비트·WOW6432Node 두 경로를 모두 읽는다.
    KeyPath는 'HKLM\...' 전체 경로로 64비트·WOW6432Node·필터 키를 구분한다.
    필수: KeyPath, ValueName. 키 접근 실패가 있으면 PARTIAL, Reason에 키 목록.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAIfeoCollection {
    $cols = @('KeyPath', 'ImageName', 'ValueName', 'ValueData')
    $rel = '20_event_autorun\autorun\ifeo.csv'
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'ifeo' -Source 'HKLM ...\Image File Execution Options (64-bit, shared key), ...\SilentProcessExit (64-bit, WOW6432Node)' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $targets = @('Debugger', 'GlobalFlag', 'VerifierDlls')
        $rows = New-Object System.Collections.Generic.List[object]
        $keyErrors = New-Object System.Collections.Generic.List[string]
        $nt = 'Microsoft\Windows NT\CurrentVersion'

        # IFEO: 64비트 경로만(공유 키라 WOW6432Node 경로는 같은 물리 키)
        $ifeo = "SOFTWARE\$nt\Image File Execution Options"
        $images = Get-IRRegistrySubKeyName -Hive LocalMachine -SubKey $ifeo
        if ($images.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $images.KeyPath, $images.ErrorCode)) }
        foreach ($img in $images.Names) {
            $imgKey = "$ifeo\$img"
            $r = Get-IRRegistryValue -Hive LocalMachine -SubKey $imgKey
            if ($r.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $r.KeyPath, $r.ErrorCode)); continue }
            if (@($r.Values | Where-Object { $targets -contains $_.Name }).Count -gt 0) {
                foreach ($x in (ConvertTo-EAIfeoRow -RegistryResult $r -ImageName $img -Names $targets)) { $rows.Add($x) }
            }
            # UseFilter 방식: <이미지>\<필터 키>에 FilterFullPath가 있는 경우
            $filters = Get-IRRegistrySubKeyName -Hive LocalMachine -SubKey $imgKey
            if ($filters.ErrorCode) { $keyErrors.Add(('{0} (subkeys: {1})' -f $filters.KeyPath, $filters.ErrorCode)); continue }
            foreach ($fk in $filters.Names) {
                $fr = Get-IRRegistryValue -Hive LocalMachine -SubKey "$imgKey\$fk"
                if ($fr.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $fr.KeyPath, $fr.ErrorCode)); continue }
                if (@($fr.Values | Where-Object { $_.Name -eq 'FilterFullPath' }).Count -gt 0) {
                    foreach ($x in (ConvertTo-EAIfeoRow -RegistryResult $fr -ImageName $img -Names @('FilterFullPath', 'Debugger'))) { $rows.Add($x) }
                }
            }
        }

        foreach ($root in @('SOFTWARE', 'SOFTWARE\WOW6432Node')) {
            # SilentProcessExit: 값 전체(리디렉션 키라 64비트·WOW6432Node가 서로 다른 키)
            $spe = "$root\$nt\SilentProcessExit"
            $speImages = Get-IRRegistrySubKeyName -Hive LocalMachine -SubKey $spe
            if ($speImages.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $speImages.KeyPath, $speImages.ErrorCode)) }
            foreach ($img in $speImages.Names) {
                $r = Get-IRRegistryValue -Hive LocalMachine -SubKey "$spe\$img"
                if ($r.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $r.KeyPath, $r.ErrorCode)); continue }
                foreach ($x in (ConvertTo-EAIfeoRow -RegistryResult $r -ImageName $img)) { $rows.Add($x) }
            }
        }

        $partial = $keyErrors.Count -gt 0
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('KeyPath', 'ValueName') -PartialItem:$partial
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        $reason = if ($partial) { 'Key not readable: ' + ($keyErrors -join ', ') } else { '' }
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = $reason; OutputFile = $rel }
    }
}

#endregion

#region autorun - defender_exclusions

<#
.SYNOPSIS
    Defender 제외 목록을 defender_exclusions.csv로 저장한다(Get-MpPreference, 읽기 전용).
.DESCRIPTION
    ExclusionPath·Extension·Process·IpAddress의 값마다 한 행. 필수: ExclusionType, Value.
    Get-MpPreference를 쓸 수 없거나 실패(서비스 중지, 타사 백신 등): ABSENT, Reason에 상세.
    값이 'N/A: Must be an administrator...'(권한 부족 표시)이면: FAILED / AccessDenied.
    제외 항목 0건: EMPTY.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EADefenderExclusionCollection {
    $cols = @('ExclusionType', 'Value')
    $rel = '20_event_autorun\autorun\defender_exclusions.csv'
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'defender_exclusions' -Source 'Get-MpPreference' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        if (-not (Get-Command -Name 'Get-MpPreference' -ErrorAction SilentlyContinue)) {
            $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Status 'ABSENT' -ErrorReason 'TargetAbsent'
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'Get-MpPreference not available (Defender module missing)'; OutputFile = $rel }
        }
        try {
            $mp = Get-MpPreference -ErrorAction Stop
        }
        catch {
            $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Status 'ABSENT' -ErrorReason 'TargetAbsent'
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = ('Defender not queryable: ' + $_.Exception.Message); OutputFile = $rel }
        }

        $types = [ordered]@{ ExclusionPath = 'Path'; ExclusionExtension = 'Extension'; ExclusionProcess = 'Process'; ExclusionIpAddress = 'IpAddress' }
        $rows = New-Object System.Collections.Generic.List[object]
        foreach ($prop in $types.Keys) {
            $p = $mp.PSObject.Properties[$prop]
            if (-not $p -or $null -eq $p.Value) { continue }
            foreach ($v in @($p.Value)) {
                $text = [string]$v
                if ($text -match '^N/A: Must be an administrator') {
                    $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Status 'FAILED' -ErrorReason 'AccessDenied'
                    return @{ Status = 'FAILED'; RecordCount = 0; Reason = ('AccessDenied: ' + $text); OutputFile = $rel }
                }
                if ($text -eq '') { continue }
                $rows.Add([pscustomobject]@{ ExclusionType = $types[$prop]; Value = $text; ObservedTime_UTC = (Get-IRUtcNow); ErrorReason = '' })
            }
        }
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('ExclusionType', 'Value')
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ''; OutputFile = $rel }
    }
}

#endregion

#region autorun - proxy

# 목적: WinHttpSettings 바이너리(16진수 문자열)를 해석한다.
#       구조: DWORD 크기, DWORD 카운터, DWORD 플래그(2=프록시 사용), DWORD 길이+프록시 문자열, DWORD 길이+예외 목록.
# 입력: 16진수 문자열. 출력: {ProxyEnable('True'/'False'), ProxyServer, ProxyOverride}. 구조가 맞지 않으면 예외.
function ConvertFrom-EAWinHttpSetting {
    param([string]$Hex)
    if ($Hex.Length % 2 -ne 0) { throw 'WinHttpSettings 길이가 올바르지 않습니다.' }
    $bytes = New-Object byte[] ($Hex.Length / 2)
    for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [Convert]::ToByte($Hex.Substring($i * 2, 2), 16) }
    if ($bytes.Length -lt 16) { throw 'WinHttpSettings가 너무 짧습니다.' }
    $flags = [BitConverter]::ToUInt32($bytes, 8)
    $proxyLen = [int][BitConverter]::ToUInt32($bytes, 12)
    if (16 + $proxyLen + 4 -gt $bytes.Length) { throw 'WinHttpSettings 프록시 길이가 범위를 벗어납니다.' }
    $proxy = [Text.Encoding]::ASCII.GetString($bytes, 16, $proxyLen)
    $offset = 16 + $proxyLen
    $bypassLen = [int][BitConverter]::ToUInt32($bytes, $offset)
    if ($offset + 4 + $bypassLen -gt $bytes.Length) { throw 'WinHttpSettings 예외 목록 길이가 범위를 벗어납니다.' }
    $bypass = [Text.Encoding]::ASCII.GetString($bytes, $offset + 4, $bypassLen)
    return [pscustomobject]@{
        ProxyEnable   = $(if (($flags -band 2) -ne 0) { 'True' } else { 'False' })
        ProxyServer   = $proxy
        ProxyOverride = $bypass
    }
}

# 목적: Internet Settings 키 하나를 proxy.csv 행으로 만든다. 값이 없으면 빈 칸(False로 추정하지 않음).
# 입력: 범위(Machine/User), 하이브, 하위 키 경로, 사용자(또는 $null). 출력: {Row, KeyError}.
function Get-EAInternetSettingRow {
    param([string]$Scope, [string]$Hive, [string]$SubKey, $User)
    $entries = @()
    if ($User) { $entries += [string]$User.ErrorReason }
    $row = [ordered]@{
        Scope = $Scope; UserName = $(if ($User) { [string]$User.UserName } else { '' }); UserSid = $(if ($User) { [string]$User.UserSid } else { '' })
        ProxyEnable = ''; ProxyServer = ''; ProxyOverride = ''; AutoConfigURL = ''; ObservedTime_UTC = (Get-IRUtcNow); ErrorReason = ''
    }
    $r = Get-IRRegistryValue -Hive $Hive -SubKey $SubKey
    $keyError = ''
    if ($r.ErrorCode) {
        $keyError = '{0} ({1})' -f $r.KeyPath, $r.ErrorCode
        foreach ($c in 'ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL') { $entries += ('{0}: {1}' -f $r.ErrorCode, $c) }
    }
    elseif ($r.KeyFound) {
        foreach ($v in $r.Values) {
            if (@('ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL') -notcontains $v.Name) { continue }
            if ($v.ErrorCode) { $entries += ('{0}: {1}' -f $v.ErrorCode, $v.Name); continue }
            if ($v.Name -eq 'ProxyEnable' -and $v.Kind -eq 'DWord') {
                $row.ProxyEnable = if ($v.Data -eq '0') { 'False' } else { 'True' }
            }
            else { $row[$v.Name] = $v.Data }
        }
    }
    $row.ErrorReason = Join-IRErrorReason -Entries $entries
    return [pscustomobject]@{ Row = [pscustomobject]$row; KeyError = $keyError }
}

<#
.SYNOPSIS
    프록시 설정을 proxy.csv로 저장한다(읽기 전용).
.DESCRIPTION
    WinHTTP: HKLM ...\Internet Settings\Connections\WinHttpSettings 바이너리를 직접 해석(netsh 출력은 지역화되어 쓰지 않음).
             값이 없으면 Scope만 채운 행(나머지 빈 칸).
    Machine: 정책 ProxySettingsPerUser=0일 때만 HKLM ...\Internet Settings.
    User   : 로드된 HKU\<SID>\...\Internet Settings. 하이브 미로드 사용자가 있으면 PARTIAL.
    필수: Scope.
.PARAMETER UserInfo
    Invoke-IRModule이 만든 사용자 정보 {Users, UserError}.
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAProxyCollection {
    param([pscustomobject]$UserInfo)
    $cols = @('Scope', 'UserName', 'UserSid', 'ProxyEnable', 'ProxyServer', 'ProxyOverride', 'AutoConfigURL')
    $rel = '20_event_autorun\autorun\proxy.csv'
    $scope = Get-EAHiveScope -UserInfo $UserInfo
    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'proxy' -Source 'WinHttpSettings, HKLM/HKU Internet Settings' `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $inet = 'Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        $rows = New-Object System.Collections.Generic.List[object]
        $keyErrors = New-Object System.Collections.Generic.List[string]

        # WinHTTP
        $win = [ordered]@{ Scope = 'WinHTTP'; UserName = ''; UserSid = ''; ProxyEnable = ''; ProxyServer = ''; ProxyOverride = ''; AutoConfigURL = ''
            ObservedTime_UTC = (Get-IRUtcNow); ErrorReason = '' }
        $w = Get-IRRegistryValue -Hive LocalMachine -SubKey "$inet\Connections" -ValueName 'WinHttpSettings'
        if ($w.ErrorCode) {
            $keyErrors.Add(('{0} ({1})' -f $w.KeyPath, $w.ErrorCode))
            $win.ErrorReason = Join-IRErrorReason -Entries @(('{0}: ProxyEnable' -f $w.ErrorCode), ('{0}: ProxyServer' -f $w.ErrorCode), ('{0}: ProxyOverride' -f $w.ErrorCode))
        }
        elseif (@($w.Values).Count -gt 0) {
            $v = @($w.Values)[0]
            try {
                if ($v.ErrorCode) { throw $v.ErrorCode }
                $parsed = ConvertFrom-EAWinHttpSetting -Hex $v.Data
                $win.ProxyEnable = $parsed.ProxyEnable; $win.ProxyServer = $parsed.ProxyServer; $win.ProxyOverride = $parsed.ProxyOverride
            }
            catch { $win.ErrorReason = 'QueryFailed: ProxyEnable; QueryFailed: ProxyServer; QueryFailed: ProxyOverride' }
        }
        $rows.Add([pscustomobject]$win)

        # Machine: 정책 ProxySettingsPerUser=0일 때만
        $pol = Get-IRRegistryValue -Hive LocalMachine -SubKey 'SOFTWARE\Policies\Microsoft\Windows\CurrentVersion\Internet Settings' -ValueName 'ProxySettingsPerUser'
        if ($pol.ErrorCode) { $keyErrors.Add(('{0} ({1})' -f $pol.KeyPath, $pol.ErrorCode)) }
        elseif (@($pol.Values | Where-Object { -not $_.ErrorCode -and $_.Data -eq '0' }).Count -gt 0) {
            $m = Get-EAInternetSettingRow -Scope 'Machine' -Hive LocalMachine -SubKey "SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings" -User $null
            $rows.Add($m.Row)
            if ($m.KeyError) { $keyErrors.Add($m.KeyError) }
        }

        # User
        foreach ($u in $scope.Loaded) {
            $x = Get-EAInternetSettingRow -Scope 'User' -Hive Users -SubKey ('{0}\{1}' -f $u.UserSid, $inet) -User $u
            $rows.Add($x.Row)
            if ($x.KeyError) { $keyErrors.Add($x.KeyError) }
        }

        $notes = New-Object System.Collections.Generic.List[string]
        foreach ($n in $scope.Notes) { $notes.Add($n) }
        if ($keyErrors.Count -gt 0) { $notes.Add('Key not readable: ' + ($keyErrors -join ', ')) }
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('Scope') -PartialItem:($notes.Count -gt 0)
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ($notes -join ' / '); OutputFile = $rel }
    }
}

#endregion

#region autorun - hosts

<#
.SYNOPSIS
    hosts 파일 원본을 autorun\hosts로 복사한다.
.DESCRIPTION
    실제 경로는 HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\DataBasePath(공격자가 바꿀 수 있음)를 펼쳐서 정한다.
    값을 읽지 못하면 %SystemRoot%\System32\drivers\etc. Source에 실제 원본 경로를 남긴다.
    파일 없음: ABSENT. 복사 실패: FAILED. 성공: SUCCESS, RecordCount=1, acquisition(FileCopy 또는 RawCopy).
.OUTPUTS
    없음(collection_log 기록).
#>
function Invoke-EAHostsCollection {
    $rel = '20_event_autorun\autorun\hosts'
    $reg = Get-IRRegistryValue -Hive LocalMachine -SubKey 'SYSTEM\CurrentControlSet\Services\Tcpip\Parameters' -ValueName 'DataBasePath'
    $dir = ''
    $v = @($reg.Values | Where-Object { -not $_.ErrorCode -and $_.Data }) | Select-Object -First 1
    if ($v) { $dir = [Environment]::ExpandEnvironmentVariables($v.Data) }
    if (-not $dir) { $dir = Join-Path $env:SystemRoot 'System32\drivers\etc' }
    $source = Join-Path $dir 'hosts'

    Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'hosts' -Source $source -ScriptBlock {
        if (-not [IO.File]::Exists($source)) {
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = ('TargetAbsent: hosts file not found: ' + $source); OutputFile = '' }
        }
        $copy = Copy-IRFile -SourcePath $source -RelativeDestination $rel -ItemId 'FR-04'
        if ($copy.Success) {
            return @{ Status = 'SUCCESS'; RecordCount = 1; Reason = ''; OutputFile = $rel }
        }
        return @{ Status = 'FAILED'; RecordCount = 0; Reason = ('{0}: {1}' -f $copy.ErrorCode, $copy.Message); OutputFile = '' }
    }
}

#endregion

#region users - PowerShell history

<#
.SYNOPSIS
    사용자별 PSReadLine 기록 파일(*_history.txt)을 users\<사용자명>_<RID>\로 원래 이름 그대로 복사한다.
.DESCRIPTION
    collect.json PowerShellHistory.Enabled=false: 한 행 UNSUPPORTED, Reason 'disabled by config (PowerShellHistory.Enabled=false)'.
    사용자마다 한 행(ItemName powershell_history_<폴더명>, OutputFile은 사용자 폴더). 고아 프로필도 포함(파일 기반이라 하이브와 무관).
    파일 없음: ABSENT. 모두 복사: SUCCESS(RecordCount=파일 수). 일부만: PARTIAL. 모두 실패: FAILED.
.PARAMETER Context
    New-IRContext 결과(Config 사용).
.PARAMETER UserInfo
    Invoke-IRModule이 만든 사용자 정보 {Users, UserError}.
.OUTPUTS
    없음(collection_log·acquisition 기록).
#>
function Invoke-EAPowerShellHistoryCollection {
    param([pscustomobject]$Context, [pscustomobject]$UserInfo)
    $enabled = $true
    $cfg = $Context.Config.PSObject.Properties['PowerShellHistory']
    if ($cfg -and $cfg.Value -and $cfg.Value.PSObject.Properties['Enabled']) { $enabled = [bool]$cfg.Value.Enabled }
    if (-not $enabled) {
        Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'powershell_history' -Source 'collect.json PowerShellHistory' -ScriptBlock {
            @{ Status = 'UNSUPPORTED'; RecordCount = 0; Reason = 'disabled by config (PowerShellHistory.Enabled=false)'; OutputFile = '' }
        }
        return
    }
    if ($UserInfo.UserError) {
        $reason = $UserInfo.UserError
        Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName 'powershell_history' -Source 'Get-IRTargetUser' -ScriptBlock {
            @{ Status = 'FAILED'; RecordCount = 0; Reason = ('QueryFailed: ' + $reason); OutputFile = '' }
        }
        return
    }

    foreach ($u in @($UserInfo.Users)) {
        $dir = Join-Path $u.ProfilePath 'AppData\Roaming\Microsoft\Windows\PowerShell\PSReadLine'
        $userRel = '20_event_autorun\users\' + $u.FolderName
        Invoke-IRCollectionItem -ItemId 'FR-04' -ItemName ('powershell_history_' + $u.FolderName) -Source $dir -ScriptBlock {
            if (-not [IO.Directory]::Exists($dir)) {
                return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: PSReadLine folder not found'; OutputFile = '' }
            }
            $files = @(Get-ChildItem -LiteralPath $dir -Filter '*_history.txt' -Force -File -ErrorAction Stop)
            if ($files.Count -eq 0) {
                return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: no *_history.txt'; OutputFile = '' }
            }
            $ok = 0
            $errors = New-Object System.Collections.Generic.List[string]
            foreach ($f in $files) {
                $c = Copy-IRFile -SourcePath $f.FullName -RelativeDestination ($userRel + '\' + $f.Name) -ItemId 'FR-04'
                if ($c.Success) { $ok++ } else { $errors.Add(('{0} ({1}: {2})' -f $f.Name, $c.ErrorCode, $c.Message)) }
            }
            $status = if ($ok -eq $files.Count) { 'SUCCESS' } elseif ($ok -gt 0) { 'PARTIAL' } else { 'FAILED' }
            @{ Status = $status; RecordCount = $ok; Reason = ($errors -join '; '); OutputFile = $(if ($ok -gt 0) { $userRel } else { '' }) }
        }
    }
}

#endregion

<#
.SYNOPSIS
    20번 모듈 진입 함수. FR-04 이벤트 및 자동 실행 항목을 순서대로 수집한다.
.PARAMETER Context
    New-IRContext 결과(OutputRoot, Config 등).
.OUTPUTS
    없음. 결과는 collection_log·acquisition과 결과 파일로 남는다.
#>
function Invoke-IRModule {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][pscustomobject]$Context)
    Set-StrictMode -Version 2.0

    # 1. 이벤트 로그: 수집 과정(WMI·PowerShell)이 남기는 흔적보다 먼저 내보낸다.
    Invoke-EAEvtxCollection -Context $Context

    # 2. 대상 사용자(한 번만 조회해 사용자별 항목이 함께 쓴다). 실패해도 HKLM·AllUsers 쪽은 계속 수집한다.
    $userInfo = [pscustomobject]@{ Users = @(); UserError = '' }
    try { $userInfo.Users = @(Get-IRTargetUser -ErrorAction Stop) }
    catch { $userInfo.UserError = 'Target user list failed: ' + $_.Exception.Message }

    # 3. 자동 실행 설정
    Invoke-EAServiceCollection
    Invoke-EAScheduledTaskCollection
    Invoke-EARunKeyCollection -UserInfo $userInfo
    Invoke-EAStartupFolderCollection -UserInfo $userInfo
    Invoke-EAWinlogonCollection -UserInfo $userInfo
    Invoke-EAWmiSubscriptionCollection
    Invoke-EAIfeoCollection
    Invoke-EADefenderExclusionCollection
    Invoke-EAProxyCollection -UserInfo $userInfo
    Invoke-EAHostsCollection

    # 4. 사용자별 PowerShell 기록
    Invoke-EAPowerShellHistoryCollection -Context $Context -UserInfo $userInfo
}
