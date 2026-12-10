#Requires -Version 5.1
<#
    22_Activity.ps1  (FR-06 실행·사용자 활동)
    결과: 22_activity\system\, users\<사용자명>_<RID>\
    진입 함수: Invoke-IRModule -Context. 내부 함수 접두사: AC.
    lib(Log → Tools → Common → Precheck)는 메인이 불러온 상태를 전제로 한다.
    메인은 이 파일을 dot-source로 불러온 뒤 Invoke-IRModule -Context $ctx를 호출한다.

    수집 항목
      system\  prefetch, pca, amcache, srum, usb(setupapi)
      users\   browser(Edge·Chrome·Firefox), lnk, jumplist, recycle_bin, zone_identifier.csv
      레지스트리 원본 하이브는 모듈 21에서 확보한다. 값 해석용 CSV를 생성하지 않는다.
#>

#region 공통

# 목적: 22번 항목 번호(collection_log·acquisition의 ItemId).
# 출력: 'FR-06'.
function Get-ACItemId { return 'FR-06' }

# 목적: 22번 결과 폴더 이름(결과 루트 기준).
# 출력: '22_activity'.
function Get-ACModuleDir { return '22_activity' }

# 목적: collect.json의 '섹션.키' 값을 읽는다. 없으면 기본값(StrictMode에서 없는 속성 접근 오류 방지).
# 입력: 설정 객체, 섹션 이름, 키 이름, 기본값. 출력: 값.
function Get-ACConfigValue {
    param($Config, [string]$Section, [string]$Name, $Default)
    if ($null -eq $Config) { return $Default }
    $s = $Config.PSObject.Properties[$Section]
    if (-not $s -or $null -eq $s.Value) { return $Default }
    $p = $s.Value.PSObject.Properties[$Name]
    if (-not $p -or $null -eq $p.Value) { return $Default }
    return $p.Value
}

# 목적: 복사 대상 한 건을 만든다.
# 입력: 원본 전체 경로, 결과 폴더 안 상대 파일명(하위 폴더 포함 가능), 보조 파일 여부.
# 출력: @{ SourcePath; FileName; Optional }.
function New-ACFileEntry {
    param([string]$SourcePath, [string]$FileName, [switch]$Optional)
    return @{ SourcePath = $SourcePath; FileName = $FileName; Optional = [bool]$Optional }
}

# 목적: 파일·폴더가 있는지 확인한다. 권한이 없어 확인할 수 없는 경우를 '없음'과 구분한다
#       ([IO.File]::Exists는 권한이 없을 때도 $false라 ABSENT로 잘못 기록되는 것을 막는다).
# 입력: 경로, 폴더인지 여부. 출력: 'Present', 'Missing' 또는 오류 코드('AccessDenied', 'QueryFailed').
function Get-ACPathState {
    param([string]$Path, [switch]$Directory)
    try {
        $attr = [IO.File]::GetAttributes((ConvertTo-IRLongPath -Path $Path))
        $isDir = ($attr -band [IO.FileAttributes]::Directory) -ne 0
        if ($isDir -eq [bool]$Directory) { return 'Present' }
        return 'Missing'
    }
    catch {
        $code = Get-IRErrorCode -ErrorRecord $_
        if ($code -eq 'NotFound') { return 'Missing' }
        return $code
    }
}

# 목적: 현재 OS 빌드 번호(HKLM CurrentBuildNumber).
# 출력: 정수. 읽지 못하면 0.
function Get-ACOsBuild {
    $r = Get-IRRegistryValue -Hive LocalMachine -SubKey 'SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ValueName 'CurrentBuildNumber'
    $build = 0
    if ($r.KeyFound -and @($r.Values).Count -gt 0) { [void][int]::TryParse([string]$r.Values[0].Data, [ref]$build) }
    return $build
}

# 목적: 수집 대상 고정 드라이브 문자 목록(collect.json Volumes.Mode=AllFixed).
# 입력: 설정 객체. 출력: 드라이브 문자 배열(예: 'C', 'D').
function Get-ACFixedDrive {
    param($Config)
    $mode = Get-ACConfigValue -Config $Config -Section 'Volumes' -Name 'Mode' -Default 'AllFixed'
    if ($mode -ne 'AllFixed') { Write-Warning ("Volumes.Mode '{0}'는 22번에서 지원하지 않아 AllFixed로 처리합니다." -f $mode) }
    return @([IO.DriveInfo]::GetDrives() |
            Where-Object { $_.DriveType -eq [IO.DriveType]::Fixed -and $_.IsReady } |
            ForEach-Object { $_.Name.Substring(0, 1).ToUpperInvariant() })
}

<#
.SYNOPSIS
    폴더 아래 파일을 나열한다.
.DESCRIPTION
    재분석 지점(정션·심볼릭 링크) 폴더는 따라가지 않는다(Documents\My Music 같은 호환용 정션 반복 방지).
    읽을 수 없는 하위 폴더는 건너뛰고 Errors에 남긴다.
.PARAMETER MaxFiles
    0이면 무제한. 넘으면 멈추고 Truncated=$true.
.OUTPUTS
    @{ Files = FileInfo[]; Errors = '<코드>: <폴더>' 문자열[]; Truncated = bool }. 예외 없음.
#>
function Get-ACFileTree {
    param([string]$Path, [switch]$Recurse, [int]$MaxFiles = 0)
    $files = New-Object System.Collections.Generic.List[object]
    $errors = New-Object System.Collections.Generic.List[string]
    $truncated = $false
    $stack = New-Object System.Collections.Generic.Stack[object]
    $stack.Push((New-Object IO.DirectoryInfo ($Path)))
    while ($stack.Count -gt 0 -and -not $truncated) {
        $dir = $stack.Pop()
        try {
            foreach ($fi in $dir.GetFiles()) {
                if ($MaxFiles -gt 0 -and $files.Count -ge $MaxFiles) { $truncated = $true; break }
                $files.Add($fi)
            }
            if ($Recurse -and -not $truncated) {
                foreach ($sub in $dir.GetDirectories()) {
                    if (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                    $stack.Push($sub)
                }
            }
        }
        catch {
            $errors.Add(('{0}: {1}' -f (Get-IRErrorCode -ErrorRecord $_), $dir.FullName))
        }
    }
    return @{ Files = $files.ToArray(); Errors = $errors.ToArray(); Truncated = $truncated }
}

<#
.SYNOPSIS
    파일 여러 개를 결과 폴더 하나로 복사하고 항목 상태를 판정한다.
.PARAMETER OutputDir
    결과 루트 기준 대상 폴더(예: '22_activity\system\prefetch').
.PARAMETER Files
    New-ACFileEntry 목록. Optional 항목(-wal, -journal, .LOG1/2)은 원본이 없으면 건너뛴다(시도 수에 넣지 않음).
.PARAMETER Mode
    Copy-IRFile의 Mode. FileCopyFirst(기본) 또는 RawCopyFirst(항상 잠긴 파일).
.PARAMETER Problems
    목록을 만들 때 읽지 못한 하위 폴더 등('<코드>: <경로>'). 있으면 SUCCESS 대신 PARTIAL.
.OUTPUTS
    Invoke-IRCollectionItem용 @{ Status; RecordCount; Reason; OutputFile }.
    시도 0개: EMPTY(문제 있으면 FAILED) / 전부 성공: SUCCESS / 일부 성공: PARTIAL / 전부 실패: FAILED.
#>
function Copy-ACFileSet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$OutputDir,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Files,
        [ValidateSet('FileCopyFirst', 'RawCopyFirst')][string]$Mode = 'FileCopyFirst',
        [AllowEmptyCollection()][string[]]$Problems = @()
    )
    $itemId = Get-ACItemId
    $attempted = 0
    $copied = 0
    $failures = New-Object System.Collections.Generic.List[string]
    $firstCode = ''

    foreach ($f in $Files) {
        if ($f.Optional -and (Get-ACPathState -Path $f.SourcePath) -eq 'Missing') { continue }
        $attempted++
        $dest = Join-Path $OutputDir $f.FileName
        $r = Copy-IRFile -SourcePath $f.SourcePath -RelativeDestination $dest -ItemId $itemId -Mode $Mode
        if ($r.Success) {
            $copied++
        }
        else {
            if (-not $firstCode) { $firstCode = $r.ErrorCode }
            $failures.Add(('{0}: {1}' -f $f.FileName, $r.Message))
        }
    }
    $problemList = @($Problems | Where-Object { $_ })

    if ($attempted -eq 0) { $status = if ($problemList.Count -gt 0) { 'FAILED' } else { 'EMPTY' } }
    elseif ($copied -eq $attempted -and $problemList.Count -eq 0) { $status = 'SUCCESS' }
    elseif ($copied -gt 0) { $status = 'PARTIAL' }
    else { $status = 'FAILED' }

    # 실패가 많아도 Reason이 너무 길어지지 않게 앞의 5개만 적는다.
    $parts = New-Object System.Collections.Generic.List[string]
    if ($failures.Count -gt 0) {
        $more = if ($failures.Count -gt 5) { (' / ... and {0} more' -f ($failures.Count - 5)) } else { '' }
        $parts.Add(('{0}: {1} of {2} files failed. {3}{4}' -f $firstCode, $failures.Count, $attempted, (@($failures | Select-Object -First 5) -join ' / '), $more))
    }
    if ($problemList.Count -gt 0) {
        $more = if ($problemList.Count -gt 5) { (' / ... and {0} more' -f ($problemList.Count - 5)) } else { '' }
        $parts.Add(('Not readable: {0}{1}' -f (@($problemList | Select-Object -First 5) -join ' / '), $more))
    }

    return @{
        Status      = $status
        RecordCount = $copied
        Reason      = ($parts -join ' / ')
        OutputFile  = $(if ($copied -gt 0) { $OutputDir } else { '' })
    }
}

# 목적: 폴더 안에서 조건에 맞는 파일을 원래 이름 그대로 복사하는 항목 하나를 실행한다(prefetch, lnk, jumplist 공통).
# 입력: ItemName, 원본 폴더, 결과 폴더, 파일 필터, 폴더가 없을 때 Reason.
# 출력: 없음(collection_log 한 행). 폴더 없음 ABSENT, 파일 0개 EMPTY, 목록 조회 실패 FAILED.
function Invoke-ACFolderCopy {
    param([string]$ItemName, [string]$SourceDir, [string]$OutputDir, [string]$Filter = '*', [string]$AbsentReason)
    Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName $ItemName -Source $SourceDir -ScriptBlock {
        if ((Get-ACPathState -Path $SourceDir -Directory) -eq 'Missing') {
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = ('TargetAbsent: ' + $AbsentReason) }
        }
        $files = @(Get-ChildItem -LiteralPath $SourceDir -Filter $Filter -File -Force -ErrorAction Stop |
                Sort-Object Name |
                ForEach-Object { New-ACFileEntry -SourcePath $_.FullName -FileName $_.Name })
        Copy-ACFileSet -OutputDir $OutputDir -Files $files
    }
}

#endregion

#region system 항목

<#
.SYNOPSIS
    C:\Windows\Prefetch\*.pf를 원래 이름 그대로 복사한다.
.PARAMETER WindowsDir
    Windows 폴더 전체 경로(기본: 현재 시스템). 시험할 때 가짜 폴더를 넘길 수 있다.
.OUTPUTS
    없음. 폴더 없음 ABSENT / .pf 0개(프리페치 꺼짐 등) EMPTY / 목록 조회 실패 FAILED.
#>
function Invoke-ACPrefetchCollection {
    param([string]$WindowsDir = [Environment]::GetFolderPath('Windows'))
    Invoke-ACFolderCopy -ItemName 'prefetch' -SourceDir (Join-Path $WindowsDir 'Prefetch') `
        -OutputDir (Join-Path (Get-ACModuleDir) 'system\prefetch') -Filter '*.pf' -AbsentReason 'Prefetch folder not found'
}

<#
.SYNOPSIS
    PCA(프로그램 호환성 관리자) 기록 3개를 복사한다.
.DESCRIPTION
    빌드 22621(22H2) 미만: UNSUPPORTED. 폴더·파일이 하나도 없으면 ABSENT.
    세 파일 중 있는 것만 복사한다(PcaGeneralDb1.txt 등은 기록이 쌓이기 전에는 없을 수 있음).
.OUTPUTS
    없음(collection_log 한 행).
#>
function Invoke-ACPcaCollection {
    param([string]$WindowsDir = [Environment]::GetFolderPath('Windows'), [int]$Build = (Get-ACOsBuild))
    $src = Join-Path $WindowsDir 'appcompat\pca'
    $outDir = Join-Path (Get-ACModuleDir) 'system\pca'
    Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'pca' -Source $src -ScriptBlock {
        $pathState = Get-ACPathState -Path $src -Directory
        if ($pathState -eq 'Missing') {
            if ($Build -gt 0 -and $Build -lt 22621) {
                return @{ Status = 'UNSUPPORTED'; RecordCount = 0; Reason = ('NotSupported: modern PCA files absent on OS build {0}' -f $Build) }
            }
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: PCA folder not found' }
        }
        if ($pathState -ne 'Present') { throw ('PCA path unreadable: ' + $pathState) }
        # Prefer actual feature presence even on backported or customized Windows builds.
        $files = foreach ($n in 'PcaAppLaunchDic.txt', 'PcaGeneralDb0.txt', 'PcaGeneralDb1.txt') {
            New-ACFileEntry -SourcePath (Join-Path $src $n) -FileName $n -Optional
        }
        $r = Copy-ACFileSet -OutputDir $outDir -Files @($files)
        if ($r.Status -eq 'EMPTY') { $r.Status = 'ABSENT'; $r.Reason = 'TargetAbsent: PCA files not found' }
        $r
    }
}

<#
.SYNOPSIS
    Amcache.hve와 로그 파일을 RawCopy 우선으로 복사한다(시스템이 항상 잠가 둠).
.OUTPUTS
    없음. Amcache.hve 없음 ABSENT. LOG1/LOG2는 없으면 건너뜀.
#>
function Invoke-ACAmcacheCollection {
    param([string]$WindowsDir = [Environment]::GetFolderPath('Windows'))
    $src = Join-Path $WindowsDir 'AppCompat\Programs'
    $outDir = Join-Path (Get-ACModuleDir) 'system\amcache'
    $main = Join-Path $src 'Amcache.hve'
    Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'amcache' -Source $main -ScriptBlock {
        if ((Get-ACPathState -Path $main) -eq 'Missing') {
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: Amcache.hve not found' }
        }
        $files = @(
            New-ACFileEntry -SourcePath $main -FileName 'Amcache.hve'
            New-ACFileEntry -SourcePath ($main + '.LOG1') -FileName 'Amcache.hve.LOG1' -Optional
            New-ACFileEntry -SourcePath ($main + '.LOG2') -FileName 'Amcache.hve.LOG2' -Optional
        )
        Copy-ACFileSet -OutputDir $outDir -Files $files -Mode RawCopyFirst
    }
}

<#
.SYNOPSIS
    SRUM 데이터베이스(SRUDB.dat)와 같은 폴더의 ESE 로그 파일을 RawCopy 우선으로 복사한다.
.DESCRIPTION
    DPS 서비스가 잠가 두며, 서비스 중지는 금지(TR-03)이므로 RawCopy로만 확보한다.
    로그 파일: *.log, *.chk, *.jrs, *.jfm.
.OUTPUTS
    없음. SRUDB.dat 없음 ABSENT.
#>
function Invoke-ACSrumCollection {
    param([string]$WindowsDir = [Environment]::GetFolderPath('Windows'))
    $src = Join-Path $WindowsDir 'System32\sru'
    $outDir = Join-Path (Get-ACModuleDir) 'system\srum'
    $main = Join-Path $src 'SRUDB.dat'
    Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'srum' -Source $src -ScriptBlock {
        if ((Get-ACPathState -Path $main) -eq 'Missing') {
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: SRUDB.dat not found' }
        }
        # 폴더 목록을 못 읽어도(권한) 본 DB 복사는 시도하고, 로그 목록 실패는 Problems로 남긴다.
        $logs = @()
        $problems = @()
        try {
            $logs = @(Get-ChildItem -LiteralPath $src -File -Force -ErrorAction Stop |
                    Where-Object { $_.Extension -in '.log', '.chk', '.jrs', '.jfm' } |
                    Sort-Object Name |
                    ForEach-Object { New-ACFileEntry -SourcePath $_.FullName -FileName $_.Name })
        }
        catch { $problems = @(('{0}: {1}' -f (Get-IRErrorCode -ErrorRecord $_), $src)) }
        $files = @(New-ACFileEntry -SourcePath $main -FileName 'SRUDB.dat') + $logs
        Copy-ACFileSet -OutputDir $outDir -Files $files -Mode RawCopyFirst -Problems $problems
    }
}

<#
.SYNOPSIS
    USB 장치 설치 기록 setupapi.dev.log를 복사한다.
.PARAMETER IncludeRotated
    collect.json SetupApi.IncludeRotated. $true면 회전 로그(setupapi.dev.YYYYMMDD_HHMMSS.log)도 복사.
.OUTPUTS
    없음. 대상 파일이 하나도 없으면 ABSENT.
#>
function Invoke-ACSetupApiCollection {
    param([bool]$IncludeRotated = $true, [string]$WindowsDir = [Environment]::GetFolderPath('Windows'))
    $src = Join-Path $WindowsDir 'INF'
    $outDir = Join-Path (Get-ACModuleDir) 'system\usb'
    Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'setupapi' -Source (Join-Path $src 'setupapi.dev.log') -ScriptBlock {
        if ((Get-ACPathState -Path $src -Directory) -eq 'Missing') {
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: INF folder not found' }
        }
        $files = New-Object System.Collections.Generic.List[object]
        $main = Join-Path $src 'setupapi.dev.log'
        if ((Get-ACPathState -Path $main) -ne 'Missing') { $files.Add((New-ACFileEntry -SourcePath $main -FileName 'setupapi.dev.log')) }
        if ($IncludeRotated) {
            Get-ChildItem -LiteralPath $src -Filter 'setupapi.dev.*.log' -File -Force -ErrorAction Stop |
                Where-Object { $_.Name -match '^setupapi\.dev\.\d{8}_\d{6}\.log$' } |
                Sort-Object Name |
                ForEach-Object { $files.Add((New-ACFileEntry -SourcePath $_.FullName -FileName $_.Name)) }
        }
        if ($files.Count -eq 0) {
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: setupapi.dev.log not found' }
        }
        Copy-ACFileSet -OutputDir $outDir -Files $files.ToArray()
    }
}

#endregion

#region 사용자별 항목

# 목적: 수집 대상 사용자 목록. 조회 자체가 실패하면 collection_log에 FAILED 한 행을 남기고 빈 목록.
# 출력: Get-IRTargetUser 결과 배열.
function Get-ACTargetUser {
    $start = Get-IRUtcNow
    try {
        return @(Get-IRTargetUser -ErrorAction Stop)
    }
    catch {
        Write-IRCollectionLog -ItemId (Get-ACItemId) -ItemName 'users' -Source 'ProfileList' -StartTime_UTC $start -EndTime_UTC (Get-IRUtcNow) `
            -Status 'FAILED' -RecordCount 0 -Reason ('{0}: {1}' -f (Get-IRErrorCode -ErrorRecord $_), $_.Exception.Message)
        return @()
    }
}

<#
.SYNOPSIS
    Recent 폴더의 .lnk와 점프 목록(AutomaticDestinations, CustomDestinations)을 복사한다.
.OUTPUTS
    없음. collection_log에 lnk 한 행, 점프 목록 폴더마다 한 행.
#>
function Invoke-ACRecentCollection {
    param($User, [string]$UserDir)
    $recent = Join-Path $User.ProfilePath 'AppData\Roaming\Microsoft\Windows\Recent'
    Invoke-ACFolderCopy -ItemName 'lnk' -SourceDir $recent -OutputDir (Join-Path $UserDir 'lnk') -Filter '*.lnk' `
        -AbsentReason 'Recent folder not found'
    foreach ($name in 'AutomaticDestinations', 'CustomDestinations') {
        Invoke-ACFolderCopy -ItemName $name -SourceDir (Join-Path $recent $name) -OutputDir (Join-Path $UserDir ('jumplist\' + $name)) `
            -AbsentReason ($name + ' folder not found')
    }
}

<#
.SYNOPSIS
    드라이브마다 사용자의 휴지통 폴더(<드라이브>:\$Recycle.Bin\<SID>)에서 $I*(기본)와 $R*(설정 시)를 복사한다.
.DESCRIPTION
    $R*가 폴더(삭제한 폴더)이면 안의 파일을 구조 그대로 복사한다.
    고아 프로필은 SID를 몰라 휴지통 위치를 알 수 없으므로 FAILED.
.PARAMETER CollectRFiles
    collect.json RecycleBin.CollectRFiles.
.OUTPUTS
    없음. 드라이브마다 collection_log 한 행.
#>
function Invoke-ACRecycleBinCollection {
    param($User, [string]$UserDir, [string[]]$Drives, [bool]$CollectRFiles = $false)
    foreach ($letter in $Drives) {
        $outDir = Join-Path $UserDir ('recycle_bin\' + $letter)
        if (-not $User.UserSid) {
            Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'recycle_bin' -Source ('{0}:\$Recycle.Bin' -f $letter) -ScriptBlock {
                @{ Status = 'FAILED'; RecordCount = 0; Reason = 'QueryFailed: user SID unknown (orphan profile)' }
            }
            continue
        }
        $src = Join-Path (Join-Path ($letter + ':\') '$Recycle.Bin') $User.UserSid
        Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'recycle_bin' -Source $src -ScriptBlock {
            if ((Get-ACPathState -Path $src -Directory) -eq 'Missing') {
                return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: recycle bin folder not found' }
            }
            $files = New-Object System.Collections.Generic.List[object]
            $problems = New-Object System.Collections.Generic.List[string]
            $entries = @(Get-ChildItem -LiteralPath $src -Force -ErrorAction Stop |
                    Where-Object { $_.Name -like '$I*' -or ($CollectRFiles -and $_.Name -like '$R*') } |
                    Sort-Object Name)
            foreach ($e in $entries) {
                if (-not $e.PSIsContainer) {
                    $files.Add((New-ACFileEntry -SourcePath $e.FullName -FileName $e.Name))
                    continue
                }
                $tree = Get-ACFileTree -Path $e.FullName -Recurse
                foreach ($fi in $tree.Files) {
                    $rel = $fi.FullName.Substring($e.FullName.Length).TrimStart('\')
                    $files.Add((New-ACFileEntry -SourcePath $fi.FullName -FileName (Join-Path $e.Name $rel)))
                }
                foreach ($p in $tree.Errors) { $problems.Add($p) }
            }
            Copy-ACFileSet -OutputDir $outDir -Files $files.ToArray() -Problems $problems.ToArray()
        }
    }
}

<#
.SYNOPSIS
    브라우저 방문 기록 DB를 프로필마다 복사한다.
.DESCRIPTION
    Edge·Chrome: <LocalAppData>\...\User Data\<프로필>\History (+ History-journal)
    Firefox:     <RoamingAppData>\Mozilla\Firefox\Profiles\<프로필>\places.sqlite (+ places.sqlite-wal)
    본 DB가 있는 하위 폴더를 프로필로 본다. 실행 중이라 잠겨 있으면 Copy-IRFile이 RawCopy로 다시 시도한다.
    브라우저 폴더 없음: ABSENT 한 행 / 프로필 0개: EMPTY 한 행 / 그 외 프로필마다 한 행.
.PARAMETER Browsers
    collect.json Browsers(Edge, Chrome, Firefox).
.OUTPUTS
    없음.
#>
function Invoke-ACBrowserCollection {
    param($User, [string]$UserDir, [string[]]$Browsers)
    $local = Join-Path $User.ProfilePath 'AppData\Local'
    $roaming = Join-Path $User.ProfilePath 'AppData\Roaming'
    foreach ($b in $Browsers) {
        if ($b -eq 'Edge') { $root = Join-Path $local 'Microsoft\Edge\User Data'; $db = 'History'; $aux = 'History-journal' }
        elseif ($b -eq 'Chrome') { $root = Join-Path $local 'Google\Chrome\User Data'; $db = 'History'; $aux = 'History-journal' }
        elseif ($b -eq 'Firefox') { $root = Join-Path $roaming 'Mozilla\Firefox\Profiles'; $db = 'places.sqlite'; $aux = 'places.sqlite-wal' }
        else { Write-Warning ("22번에서 지원하지 않는 브라우저 이름입니다: {0}" -f $b); continue }

        if ((Get-ACPathState -Path $root -Directory) -eq 'Missing') {
            Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName $b -Source $root -ScriptBlock {
                @{ Status = 'ABSENT'; RecordCount = 0; Reason = ('TargetAbsent: {0} profile directory not found' -f $b) }
            }
            continue
        }

        $profiles = $null
        $listError = $null
        try {
            $profiles = @(Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction Stop |
                    Where-Object { (Get-ACPathState -Path (Join-Path $_.FullName $db)) -ne 'Missing' } |
                    Sort-Object Name)
        }
        catch { $listError = $_ }

        if ($listError -or $profiles.Count -eq 0) {
            Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName $b -Source $root -ScriptBlock {
                if ($listError) { throw $listError }
                @{ Status = 'EMPTY'; RecordCount = 0; Reason = ('no profile with {0}' -f $db) }
            }
            continue
        }

        foreach ($p in $profiles) {
            $outDir = Join-Path $UserDir ('browser\{0}\{1}' -f $b, $p.Name)
            Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName $b -Source $p.FullName -ScriptBlock {
                $files = @(
                    New-ACFileEntry -SourcePath (Join-Path $p.FullName $db) -FileName $db
                    New-ACFileEntry -SourcePath (Join-Path $p.FullName $aux) -FileName $aux -Optional
                )
                Copy-ACFileSet -OutputDir $outDir -Files $files
            }
        }
    }
}

<#
.SYNOPSIS
    zone_identifier.csv 탐색 폴더 목록을 만든다.
.DESCRIPTION
    기본: <프로필>\<폴더 이름>(collect.json ZoneIdentifier.Folders).
    IncludeOneDrive=$true이고 사용자 하이브가 로드되어 있으면, User Shell Folders에 적힌 실제 위치
    (OneDrive 폴더 백업으로 옮겨진 Desktop·Documents·Downloads 등)도 더한다.
    %USERPROFILE%은 사용자 프로필 경로로 바꾸고, 그 밖의 환경 변수가 남은 값은 쓰지 않는다.
.OUTPUTS
    전체 경로 배열(중복 제거, 순서 유지).
#>
function Get-ACZoneFolder {
    param($User, [string[]]$Folders, [bool]$IncludeOneDrive)
    $shellValue = @{ 'Downloads' = '{374DE290-123F-4565-9164-39C4925E467B}'; 'Desktop' = 'Desktop'; 'Documents' = 'Personal' }
    $result = New-Object System.Collections.Generic.List[string]
    foreach ($name in $Folders) {
        $candidates = @(Join-Path $User.ProfilePath $name)
        if ($IncludeOneDrive -and $User.HiveLoaded -and $User.UserSid -and $shellValue.ContainsKey($name)) {
            $r = Get-IRRegistryValue -Hive Users -SubKey ($User.UserSid + '\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders') -ValueName $shellValue[$name]
            if ($r.KeyFound -and @($r.Values).Count -gt 0) {
                $path = [regex]::Replace([string]$r.Values[0].Data, '%USERPROFILE%', $User.ProfilePath.Replace('$', '$$'), 'IgnoreCase')
                if ($path -and $path -notmatch '%' -and [IO.Path]::IsPathRooted($path)) { $candidates += $path.TrimEnd('\') }
            }
        }
        foreach ($c in $candidates) {
            if (-not ($result | Where-Object { $_ -ieq $c })) { $result.Add($c) }
        }
    }
    return $result.ToArray()
}

# 목적: 파일 하나의 Zone.Identifier 스트림을 읽어 zone_identifier.csv 행을 만든다.
# 입력: FileInfo, 사용자 객체. 출력: 행 객체. 스트림이 없으면 $null.
function ConvertTo-ACZoneRow {
    param($File, $User)
    $lines = $null
    $readError = ''
    try {
        $lines = @(Get-Content -LiteralPath $File.FullName -Stream 'Zone.Identifier' -ErrorAction Stop)
    }
    catch {
        $code = Get-IRErrorCode -ErrorRecord $_
        if ($code -eq 'NotFound') { return $null }   # 스트림 없음 = 인터넷에서 받은 표시가 없는 파일
        $readError = '{0}: ZoneId' -f $code
    }

    $values = @{ ZoneId = ''; ReferrerUrl = ''; HostUrl = '' }
    foreach ($line in @($lines)) {
        # 줄 끝의 공백·NUL 문자만 떼고 값은 그대로 둔다(NUL은 CSV를 읽는 도구를 깨뜨릴 수 있음).
        if ($line -match '^\s*(ZoneId|ReferrerUrl|HostUrl)\s*=(.*)$') { $values[$Matches[1]] = $Matches[2].Trim().Trim([char]0) }
    }
    return [pscustomobject][ordered]@{
        UserName          = [string]$User.UserName
        UserSid           = [string]$User.UserSid
        FilePath          = $File.FullName
        ZoneId            = $values.ZoneId
        ReferrerUrl       = $values.ReferrerUrl
        HostUrl           = $values.HostUrl
        LastWriteTime_UTC = (ConvertTo-IRUtcString -DateTime $File.LastWriteTimeUtc -AssumeKind Utc)
        ObservedTime_UTC  = (Get-IRUtcNow)
        ErrorReason       = (Join-IRErrorReason -Entries @([string]$User.ErrorReason, $readError))
    }
}

<#
.SYNOPSIS
    지정 폴더의 파일 중 Zone.Identifier 스트림이 있는 파일을 zone_identifier.csv로 저장한다.
.DESCRIPTION
    필수: FilePath, ZoneId. 스트림을 읽지 못한 행은 ZoneId 빈 칸 + '<코드>: ZoneId' → PARTIAL.
    MaxFiles(사용자당 살펴본 파일 수)를 넘으면 멈추고 PARTIAL, 읽지 못한 하위 폴더가 있어도 PARTIAL.
    탐색 폴더가 하나도 없으면 ABSENT.
.OUTPUTS
    없음(collection_log 한 행).
#>
function Invoke-ACZoneIdentifierCollection {
    param($User, [string]$UserDir, $Config)
    $cols = @('UserName', 'UserSid', 'FilePath', 'ZoneId', 'ReferrerUrl', 'HostUrl', 'LastWriteTime_UTC')
    $rel = Join-Path $UserDir 'zone_identifier.csv'
    $folderNames = @(Get-ACConfigValue -Config $Config -Section 'ZoneIdentifier' -Name 'Folders' -Default @('Downloads', 'Desktop', 'Documents'))
    $recurse = [bool](Get-ACConfigValue -Config $Config -Section 'ZoneIdentifier' -Name 'Recurse' -Default $true)
    $oneDrive = [bool](Get-ACConfigValue -Config $Config -Section 'ZoneIdentifier' -Name 'IncludeOneDrive' -Default $true)
    $maxFiles = [int](Get-ACConfigValue -Config $Config -Section 'ZoneIdentifier' -Name 'MaxFiles' -Default 0)
    $folders = @(Get-ACZoneFolder -User $User -Folders $folderNames -IncludeOneDrive $oneDrive)

    Invoke-IRCollectionItem -ItemId (Get-ACItemId) -ItemName 'zone_identifier' -Source ($folders -join '; ') `
        -FailureCsv @{ RelativePath = $rel; Columns = $cols } -ScriptBlock {
        $existing = @($folders | Where-Object { (Get-ACPathState -Path $_ -Directory) -ne 'Missing' })
        if ($existing.Count -eq 0) {
            [void](Export-IRCsv -RelativePath $rel -Columns $cols -Status 'ABSENT' -ErrorReason 'TargetAbsent')
            return @{ Status = 'ABSENT'; RecordCount = 0; Reason = 'TargetAbsent: target folders not found'; OutputFile = $rel }
        }

        $rows = New-Object System.Collections.Generic.List[object]
        $problems = New-Object System.Collections.Generic.List[string]
        $scanned = 0
        $truncated = $false
        foreach ($dir in $existing) {
            $limit = 0
            if ($maxFiles -gt 0) {
                $limit = $maxFiles - $scanned
                if ($limit -le 0) { $truncated = $true; break }
            }
            $tree = Get-ACFileTree -Path $dir -Recurse:$recurse -MaxFiles $limit
            $scanned += @($tree.Files).Count
            foreach ($p in $tree.Errors) { $problems.Add($p) }
            if ($tree.Truncated) { $truncated = $true }
            foreach ($fi in $tree.Files) {
                $row = ConvertTo-ACZoneRow -File $fi -User $User
                if ($row) { $rows.Add($row) }
            }
            if ($truncated) { break }
        }

        $partial = $truncated -or $problems.Count -gt 0
        $status = Resolve-IRItemStatus -Rows $rows.ToArray() -RequiredColumns @('FilePath', 'ZoneId') -PartialItem:$partial
        $csv = Export-IRCsv -RelativePath $rel -Columns $cols -Rows $rows.ToArray() -Status $status

        $notes = New-Object System.Collections.Generic.List[string]
        if ($truncated) { $notes.Add(('MaxFiles {0} reached (scanned {1} files)' -f $maxFiles, $scanned)) }
        if ($problems.Count -gt 0) {
            $more = if ($problems.Count -gt 5) { (' / ... and {0} more' -f ($problems.Count - 5)) } else { '' }
            $notes.Add(('Not readable: {0}{1}' -f (@($problems | Select-Object -First 5) -join ' / '), $more))
        }
        @{ Status = $status; RecordCount = $csv.RecordCount; Reason = ($notes -join ' / '); OutputFile = $rel }
    }
}

# 목적: 사용자 한 명의 활동 항목을 모두 수집한다.
# 입력: 사용자 객체(Get-IRTargetUser), 설정, 드라이브 목록. 출력: 없음.
function Invoke-ACUserCollection {
    param($User, $Config, [string[]]$Drives)
    $userDir = Join-Path (Get-ACModuleDir) ('users\' + $User.FolderName)
    $browsers = @()
    if ($Config -and $Config.PSObject.Properties['Browsers']) { $browsers = @($Config.Browsers) }

    Invoke-ACBrowserCollection -User $User -UserDir $userDir -Browsers $browsers
    Invoke-ACRecentCollection -User $User -UserDir $userDir
    Invoke-ACRecycleBinCollection -User $User -UserDir $userDir -Drives $Drives `
        -CollectRFiles ([bool](Get-ACConfigValue -Config $Config -Section 'RecycleBin' -Name 'CollectRFiles' -Default $false))
    Invoke-ACZoneIdentifierCollection -User $User -UserDir $userDir -Config $Config
}

#endregion

#region 진입 함수

<#
.SYNOPSIS
    22번 모듈 진입 함수. FR-06 항목을 순서대로 수집한다.
.PARAMETER Context
    New-IRContext 결과(OutputRoot, Config 등).
.OUTPUTS
    없음. 항목마다 collection_log에 한 행을 남기고, 실패해도 예외를 밖으로 던지지 않는다.
#>
function Invoke-IRModule {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][pscustomobject]$Context)
    Set-StrictMode -Version 2.0
    $config = $Context.Config

    # 1. system: 실행 흔적
    Invoke-ACPrefetchCollection
    Invoke-ACPcaCollection
    Invoke-ACAmcacheCollection
    Invoke-ACSrumCollection
    Invoke-ACSetupApiCollection -IncludeRotated ([bool](Get-ACConfigValue -Config $config -Section 'SetupApi' -Name 'IncludeRotated' -Default $true))

    # 2. 사용자별: 브라우저, 최근 문서·점프 목록, 휴지통, 인터넷에서 받은 파일 표시
    $drives = Get-ACFixedDrive -Config $config
    foreach ($user in @(Get-ACTargetUser)) {
        Invoke-ACUserCollection -User $user -Config $config -Drives $drives
    }
}

#endregion
