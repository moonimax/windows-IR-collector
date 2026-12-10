#Requires -Version 5.1
<#
    21_NtfsRegistry.ps1  (FR-05 NTFS·레지스트리)
    결과: 21_ntfs_registry\volumes\<드라이브>\, hives\, users\<사용자명>_<RID>\
    진입 함수: Invoke-IRModule -Context. 내부 함수 접두사: NR.
    lib(Log → Tools → Common → Precheck)는 메인이 불러온 상태를 전제로 한다.
    잠긴 파일은 Copy-IRFile -Mode RawCopyFirst(RawCopy → 일반 복사)로 확보한다.
    대체 데이터 스트림($UsnJrnl:$J, $UsnJrnl:$Max, $Secure:$SDS)은 RawCopy가 경로로 받지 못해
    /AllAttr:1(tools.json Role RawFileCopyAllAttr)로 파일의 모든 속성을 뽑은 뒤 해당 스트림만 쓴다.
    $J는 희소 영역(앞쪽 0)을 포함한 논리 크기 전체를 원본 그대로 저장한다(수 GB일 수 있음).
    하이브 본체를 RawCopy·일반 복사로 받지 못하면 Save-IRRegistryHive(reg save)로 사본을 남기고 PARTIAL로 기록한다(발주처 Q7).
#>

#region 볼륨: $LogFile, $UsnJrnl:$J, $UsnJrnl:$Max, $MFT, $Secure:$SDS

<#
.SYNOPSIS
    수집 대상 볼륨 목록을 만든다(발주처 Q6).
.DESCRIPTION
    대상: 드라이브 문자가 있는 실제 로컬 디스크 볼륨(Win32_Volume DriveType 3). 네트워크·이동식 드라이브는 대상이 아니다.
    Win32_Volume은 실제 볼륨만 돌려주므로 subst나 가상 파일 시스템이 만든 드라이브 문자(원시 볼륨을 열 수 없음)는 빠진다.
    결과를 저장하는 외부 매체 드라이브는 제외한다. 단, 결과를 시스템 드라이브에 저장한 경우(사전 점검 경고 후 진행)
    시스템 볼륨은 필수 대상이므로 제외하지 않는다.
    파일 시스템을 알 수 없는 볼륨(BitLocker 잠김 등)과 NTFS가 아닌 볼륨도 목록에 넣고, 항목 단계에서 상태를 기록한다.
    Win32_Volume 조회가 실패하면 [IO.DriveInfo]로 대신 만들고 Warning을 남긴다.
.PARAMETER Context
    New-IRContext 결과.
.OUTPUTS
    배열 {Letter('C'), Root('C:\'), IsReady, Format('NTFS' 등, 읽지 못하면 빈 값), Message}. 예외 없음.
#>
function Get-NRTargetVolume {
    param([pscustomobject]$Context)
    $outputRoot = [IO.Path]::GetPathRoot([string]$Context.OutputRoot)
    $systemRoot = $env:SystemDrive.TrimEnd('\') + '\'

    # 후보: {Root, IsReady, Format, Message}
    $candidates = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($v in @(Get-CimInstance -ClassName Win32_Volume -Filter 'DriveType = 3' -ErrorAction Stop)) {
            $letter = [string]$v.DriveLetter   # 'C:', 드라이브 문자가 없는 볼륨(복구 파티션 등)은 빈 값
            if ($letter -notmatch '^[A-Za-z]:$') { continue }
            $fs = [string]$v.FileSystem
            $candidates.Add([pscustomobject]@{
                    Root    = $letter.ToUpperInvariant() + '\'
                    IsReady = [bool]$fs
                    Format  = $fs
                    Message = $(if ($fs) { '' } else { 'volume not ready or file system unknown (BitLocker locked, etc.)' })
                })
        }
    }
    catch {
        Write-Warning ('Win32_Volume 조회 실패, DriveInfo로 대신 만듦: ' + $_.Exception.Message)
        $candidates.Clear()
        $drives = @()
        try { $drives = @([IO.DriveInfo]::GetDrives()) }
        catch { Write-Warning ('드라이브 목록 조회 실패: ' + $_.Exception.Message) }
        foreach ($d in $drives) {
            if ($d.DriveType -ne [IO.DriveType]::Fixed) { continue }
            $isReady = $false; $format = ''; $message = ''
            try {
                $isReady = [bool]$d.IsReady
                if ($isReady) { $format = [string]$d.DriveFormat }
                else { $message = 'volume not ready (BitLocker locked, etc.)' }
            }
            catch { $message = $_.Exception.Message }
            $candidates.Add([pscustomobject]@{ Root = [string]$d.Name; IsReady = $isReady; Format = $format; Message = $message })
        }
    }

    $result = New-Object System.Collections.Generic.List[object]
    foreach ($c in ($candidates | Sort-Object Root)) {
        if ($outputRoot -and $c.Root -ieq $outputRoot -and $c.Root -ine $systemRoot) {
            Write-Verbose ('결과 저장 드라이브라 제외: {0}' -f $c.Root)
            continue
        }
        $result.Add([pscustomobject]@{
                Letter  = $c.Root.Substring(0, 1).ToUpperInvariant()
                Root    = $c.Root
                IsReady = $c.IsReady
                Format  = $c.Format
                Message = $c.Message
            })
    }
    return $result.ToArray()
}

# 목적: 볼륨이 메타파일을 받을 수 없는 상태인지 확인한다.
# 입력: Get-NRTargetVolume 항목.
# 출력: 문제가 있으면 항목 결과(@{Status; RecordCount; Reason; OutputFile}), 없으면 $null.
#       준비 안 됨(BitLocker 잠김 등) FAILED·QueryFailed, NTFS 아님 UNSUPPORTED·NotSupported.
function Get-NRVolumeProblem {
    param([pscustomobject]$Volume)
    if (-not $Volume.IsReady) {
        return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''
            Reason = ('QueryFailed: {0} {1}' -f $Volume.Root, $Volume.Message) }
    }
    if ($Volume.Format -ne 'NTFS') {
        return @{ Status = 'UNSUPPORTED'; RecordCount = 0; OutputFile = ''
            Reason = ('NotSupported: {0} file system is {1}' -f $Volume.Root, $Volume.Format) }
    }
    return $null
}

<#
.SYNOPSIS
    볼륨의 NTFS 메타파일 하나를 결과 폴더로 복사한다($LogFile, $MFT). 대체 데이터 스트림은 Invoke-NRStreamCollection.
.PARAMETER Volume
    Get-NRTargetVolume 항목.
.PARAMETER MetaPath
    볼륨 루트 기준 원본 경로(예: '$LogFile'). acquisition의 OriginalName에 그대로 남는다.
.PARAMETER OutputName
    결과 파일명(예: 'LogFile.bin'). 원래 이름에 파일명으로 쓸 수 없는 글자가 있어 문서에 정한 이름을 쓴다.
.OUTPUTS
    Invoke-IRCollectionItem 결과 형식 @{Status; RecordCount; Reason; OutputFile}.
      볼륨 준비 안 됨   FAILED       QueryFailed
      NTFS 아님         UNSUPPORTED  NotSupported
      확보              SUCCESS      RecordCount 1 (RawCopy·일반 복사 모두 원본 바이트 그대로)
      확보 실패         FAILED       Copy-IRFile의 ErrorCode
#>
function Copy-NRVolumeFile {
    param([pscustomobject]$Volume, [string]$MetaPath, [string]$OutputName)
    $problem = Get-NRVolumeProblem -Volume $Volume
    if ($problem) { return $problem }

    $source = $Volume.Root + $MetaPath
    $rel = '21_ntfs_registry\volumes\{0}\{1}' -f $Volume.Letter, $OutputName
    $r = Copy-IRFile -SourcePath $source -RelativeDestination $rel -ItemId 'FR-05' -OriginalName $MetaPath -Mode RawCopyFirst
    if ($r.Success) {
        # 첫 방식이 실패한 뒤 다른 방식으로 확보했으면 Message에 첫 방식의 실패 내용이 남는다.
        return @{ Status = 'SUCCESS'; RecordCount = 1; OutputFile = $rel; Reason = [string]$r.Message }
    }
    return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''
        Reason = ('{0}: {1}' -f $r.ErrorCode, $r.Message) }
}

<#
.SYNOPSIS
    볼륨의 USN 저널이 켜져 있는지 확인한다(fsutil usn queryjournal, 읽기 전용).
.PARAMETER Volume
    Get-NRTargetVolume 항목.
.OUTPUTS
    {Active, ExitCode, Output}. Active는 fsutil이 정상 종료했는지만 본다(출력 문구는 언어마다 달라 쓰지 않음). 예외 없음.
#>
function Test-NRUsnJournal {
    param([pscustomobject]$Volume)
    $exe = Join-Path $env:SystemRoot 'System32\fsutil.exe'
    try {
        # PS 5.1은 표준 오류의 빈 줄을 'System.Management.Automation.RemoteException' 문자열로 바꾸므로 걸러 낸다.
        $lines = & $exe usn queryjournal ($Volume.Letter + ':') 2>&1 | ForEach-Object { [string]$_ } |
            Where-Object { $_ -and $_ -ne 'System.Management.Automation.RemoteException' }
        $code = $LASTEXITCODE
        return [pscustomobject]@{ Active = ($code -eq 0); ExitCode = $code; Output = ((@($lines) -join ' ') -replace '\s+', ' ').Trim() }
    }
    catch {
        return [pscustomobject]@{ Active = $false; ExitCode = -1; Output = $_.Exception.Message }
    }
}

# 목적: 볼륨 하나의 $LogFile을 수집하고 collection_log에 한 행 남긴다.
# 입력: Get-NRTargetVolume 항목. 출력: 없음.
function Invoke-NRLogFileCollection {
    param([pscustomobject]$Volume)
    Invoke-IRCollectionItem -ItemId 'FR-05' -ItemName ('$LogFile ({0}:)' -f $Volume.Letter) -Source ($Volume.Root + '$LogFile') -ScriptBlock {
        Copy-NRVolumeFile -Volume $Volume -MetaPath '$LogFile' -OutputName 'LogFile.bin'
    }
}

<#
.SYNOPSIS
    RawCopy /AllAttr:1로 NTFS 메타파일의 모든 속성(대체 데이터 스트림 포함)을 작업 폴더로 뽑는다.
.DESCRIPTION
    RawCopy는 '$UsnJrnl:$J' 같은 스트림 경로를 받지 못한다(파일 이름으로 찾다 실패). 그래서 파일($UsnJrnl, $Secure)을 지정하고
    모든 속성을 뽑은 뒤, 필요한 스트림 파일(<파일>[ADS_<스트림>])만 골라 쓴다. 도구: tools.json Role RawFileCopyAllAttr.
    RawCopy는 실패해도 exit=0으로 끝나는 경우가 있어 성공 여부는 결과 파일이 있는지로 판단한다(Copy-NRExtractedStream).
.PARAMETER Volume
    Get-NRTargetVolume 항목.
.PARAMETER FileMetaPath
    볼륨 루트 기준 파일 경로(예: '$Extend\$UsnJrnl', '$Secure').
.PARAMETER WorkName
    결과 루트 아래 작업 폴더 이름(21_ntfs_registry\volumes\<드라이브>\<WorkName>). 수집이 끝나면 지운다.
.OUTPUTS
    {Executed, WorkDir, ErrorCode, Message}. Message: 실행하지 못한 이유 또는 RawCopy 출력. 예외 없음.
#>
function Invoke-NRAllAttrExtract {
    param([pscustomobject]$Volume, [string]$FileMetaPath, [string]$WorkName)
    $result = [pscustomobject]@{ Executed = $false; WorkDir = ''; ErrorCode = ''; Message = '' }
    $workDir = New-IROutputDirectory -RelativePath ('21_ntfs_registry\volumes\{0}\{1}' -f $Volume.Letter, $WorkName)
    if (-not $workDir) {
        $result.ErrorCode = 'QueryFailed'; $result.Message = '작업 폴더를 만들 수 없습니다.'
        return $result
    }
    $result.WorkDir = $workDir

    $r = Invoke-IRTool -Role 'RawFileCopyAllAttr' -Parameters @{ Source = ($Volume.Root + $FileMetaPath); OutputDir = $workDir }
    $out = (([string]$r.StdErr).Trim() + ' ' + ([string]$r.StdOut).Trim()) -replace '\s+', ' '
    if (-not $r.Executed) {
        $result.ErrorCode = $r.ErrorCode; $result.Message = $r.Message
        return $result
    }
    $result.Executed = $true
    $result.ErrorCode = if ($r.ExitCode -ne 0) { 'QueryFailed' } else { '' }
    $result.Message = if ($r.Message) { $r.Message } else { ('RawCopy: ' + $out.Trim()) }
    return $result
}

<#
.SYNOPSIS
    Invoke-NRAllAttrExtract가 뽑은 스트림 파일 하나를 문서에 정한 이름으로 옮기고 acquisition에 남긴다.
.PARAMETER Volume
    Get-NRTargetVolume 항목.
.PARAMETER Extract
    Invoke-NRAllAttrExtract 결과.
.PARAMETER ExtractedName
    RawCopy가 만든 파일 이름(예: '$UsnJrnl[ADS_$J]').
.PARAMETER MetaPath
    원래 이름(예: '$Extend\$UsnJrnl:$J'). acquisition의 OriginalName.
.PARAMETER OutputName
    결과 파일명(예: 'UsnJrnl_J.bin').
.OUTPUTS
    Invoke-IRCollectionItem 결과 형식. 확보 SUCCESS(원본 바이트 그대로, 희소 영역 포함 논리 크기 전체), 실패 FAILED.
#>
function Copy-NRExtractedStream {
    param([pscustomobject]$Volume, [pscustomobject]$Extract, [string]$ExtractedName, [string]$MetaPath, [string]$OutputName)
    if (-not $Extract.Executed) {
        $code = if ($Extract.ErrorCode) { $Extract.ErrorCode } else { 'QueryFailed' }
        return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''; Reason = ('{0}: {1}' -f $code, $Extract.Message) }
    }
    $src = Join-Path $Extract.WorkDir $ExtractedName
    if (-not [IO.File]::Exists($src)) {
        return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''
            Reason = ('QueryFailed: RawCopy did not produce {0}: {1}' -f $ExtractedName, $Extract.Message) }
    }

    $rel = '21_ntfs_registry\volumes\{0}\{1}' -f $Volume.Letter, $OutputName
    try {
        $dest = Resolve-IROutputPath -RelativePath $rel
        if ([IO.File]::Exists($dest)) { throw "대상 파일이 이미 있습니다: $dest" }
        [IO.File]::Move($src, $dest)
    }
    catch {
        return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''
            Reason = ('{0}: {1}' -f (Get-IRErrorCode -ErrorRecord $_), $_.Exception.Message) }
    }
    Write-IRAcquisitionLog -ItemId 'FR-05' -SourcePath ($Volume.Root + $MetaPath) -OriginalName $MetaPath -OutputFile $rel `
        -Method 'RawCopy' -Status 'SUCCESS' -AcquiredTime_UTC (Get-IRUtcNow)
    return @{ Status = 'SUCCESS'; RecordCount = 1; OutputFile = $rel; Reason = '' }
}

<#
.SYNOPSIS
    NTFS 메타파일 하나의 대체 데이터 스트림들을 수집한다. 스트림마다 collection_log 한 행.
.DESCRIPTION
    RawCopy /AllAttr:1은 파일당 한 번만 실행한다(첫 스트림 항목 안에서 실행해 그 항목 시간에 포함).
    스트림 외 속성 파일($STANDARD_INFORMATION 등)은 문서에 없으므로 작업 폴더째 지운다.
    -CheckUsnJournal: 스트림을 받지 못했고 fsutil로도 USN 저널이 꺼져 있으면 ABSENT(TargetAbsent).
.PARAMETER Volume
    Get-NRTargetVolume 항목.
.PARAMETER FileMetaPath
    볼륨 루트 기준 파일 경로(예: '$Extend\$UsnJrnl').
.PARAMETER Streams
    배열 @{ Stream = '$J'; OutputName = 'UsnJrnl_J.bin' }.
.OUTPUTS
    없음.
#>
function Invoke-NRStreamCollection {
    param([pscustomobject]$Volume, [string]$FileMetaPath, [object[]]$Streams, [switch]$CheckUsnJournal)
    $fileName = Split-Path -Path $FileMetaPath -Leaf       # '$UsnJrnl'
    $state = @{ Extract = $null }                          # 스트림 항목 사이에 공유(스크립트 블록은 자식 범위에서 실행됨)

    foreach ($s in $Streams) {
        $metaPath = '{0}:{1}' -f $FileMetaPath, $s.Stream  # '$Extend\$UsnJrnl:$J'
        $itemName = '{0}:{1} ({2}:)' -f $fileName, $s.Stream, $Volume.Letter
        Invoke-IRCollectionItem -ItemId 'FR-05' -ItemName $itemName -Source ($Volume.Root + $metaPath) -ScriptBlock {
            $problem = Get-NRVolumeProblem -Volume $Volume
            if ($problem) { return $problem }
            if ($null -eq $state.Extract) {
                $state.Extract = Invoke-NRAllAttrExtract -Volume $Volume -FileMetaPath $FileMetaPath -WorkName ('_rawcopy_' + $fileName.TrimStart('$'))
            }
            $r = Copy-NRExtractedStream -Volume $Volume -Extract $state.Extract -ExtractedName ('{0}[ADS_{1}]' -f $fileName, $s.Stream) `
                -MetaPath $metaPath -OutputName $s.OutputName
            if ($r.Status -eq 'FAILED' -and $CheckUsnJournal) {
                $q = Test-NRUsnJournal -Volume $Volume
                if (-not $q.Active) {
                    $r = @{ Status = 'ABSENT'; RecordCount = 0; OutputFile = ''
                        Reason = ('TargetAbsent: USN journal not active on {0}: fsutil exit={1} {2} / {3}' -f $Volume.Root, $q.ExitCode, $q.Output, $r.Reason) }
                }
            }
            $r
        }
    }

    # 작업 폴더(옮기지 않은 속성 파일) 정리
    if ($state.Extract -and $state.Extract.WorkDir -and [IO.Directory]::Exists($state.Extract.WorkDir)) {
        try { Remove-Item -LiteralPath $state.Extract.WorkDir -Recurse -Force -ErrorAction Stop }
        catch { Write-Warning ('작업 폴더 정리 실패: {0} ({1})' -f $state.Extract.WorkDir, $_.Exception.Message) }
    }
}

# 목적: 볼륨 하나의 $UsnJrnl:$J, $UsnJrnl:$Max를 수집한다(RawCopy 한 번). 저널이 꺼져 있으면 ABSENT.
# 입력: Get-NRTargetVolume 항목. 출력: 없음.
function Invoke-NRUsnJournalCollection {
    param([pscustomobject]$Volume)
    Invoke-NRStreamCollection -Volume $Volume -FileMetaPath '$Extend\$UsnJrnl' -CheckUsnJournal -Streams @(
        @{ Stream = '$J'; OutputName = 'UsnJrnl_J.bin' },
        @{ Stream = '$Max'; OutputName = 'UsnJrnl_Max.bin' }
    )
}

# 목적: 볼륨 하나의 $MFT를 수집하고 collection_log에 한 행 남긴다.
# 입력: Get-NRTargetVolume 항목. 출력: 없음.
function Invoke-NRMftCollection {
    param([pscustomobject]$Volume)
    Invoke-IRCollectionItem -ItemId 'FR-05' -ItemName ('$MFT ({0}:)' -f $Volume.Letter) -Source ($Volume.Root + '$MFT') -ScriptBlock {
        Copy-NRVolumeFile -Volume $Volume -MetaPath '$MFT' -OutputName 'MFT.bin'
    }
}

# 목적: 볼륨 하나의 $Secure:$SDS(보안 설명자, 파일 권한 정보)를 수집하고 collection_log에 한 행 남긴다.
# 입력: Get-NRTargetVolume 항목. 출력: 없음.
function Invoke-NRSecureSdsCollection {
    param([pscustomobject]$Volume)
    Invoke-NRStreamCollection -Volume $Volume -FileMetaPath '$Secure' -Streams @(
        @{ Stream = '$SDS'; OutputName = 'Secure_SDS.bin' }
    )
}

#endregion

#region 레지스트리 하이브: SYSTEM, SOFTWARE, SAM, SECURITY, DEFAULT, NTUSER.DAT, UsrClass.dat

<#
.SYNOPSIS
    원본 폴더에서 하이브 본체와 트랜잭션 로그(.LOG1, .LOG2)의 실제 파일 경로를 찾는다.
.DESCRIPTION
    원래 이름(대소문자 포함)을 그대로 쓰기 위해 디스크의 실제 이름을 읽는다(예: ntuser.dat.LOG1).
    원래 없는 LOG 파일은 목록에 넣지 않는다(acquisition에도 남기지 않는 보조 파일).
.PARAMETER SourceDir
    원본 폴더 전체 경로.
.PARAMETER HiveName
    본체 파일명(예: SYSTEM, NTUSER.DAT, UsrClass.dat).
.OUTPUTS
    {MainPath, LogPaths, ErrorCode, Message}. 본체가 없으면 MainPath는 빈 값. 예외 없음.
#>
function Get-NRHiveFile {
    param([string]$SourceDir, [string]$HiveName)
    $result = [pscustomobject]@{ MainPath = ''; LogPaths = @(); ErrorCode = ''; Message = '' }
    try {
        $mainPath = Join-Path $SourceDir $HiveName
        if (-not [IO.File]::Exists($mainPath)) { return $result }

        $all = @([IO.Directory]::GetFiles($SourceDir, $HiveName + '*'))
        $main = $all | Where-Object { [IO.Path]::GetFileName($_) -ieq $HiveName } | Select-Object -First 1
        $result.MainPath = if ($main) { [string]$main } else { $mainPath }
        $pattern = '^' + [regex]::Escape($HiveName) + '\.LOG[12]$'
        $result.LogPaths = @($all | Where-Object { [IO.Path]::GetFileName($_) -match $pattern } | Sort-Object)
    }
    catch {
        $result.ErrorCode = Get-IRErrorCode -ErrorRecord $_
        $result.Message = $_.Exception.Message
    }
    return $result
}

<#
.SYNOPSIS
    하이브 하나(본체 + .LOG1/.LOG2)를 결과 폴더로 복사한다. collection_log 한 행 단위.
.PARAMETER SourceDir
    원본 폴더 전체 경로.
.PARAMETER HiveName
    본체 파일명.
.PARAMETER RelativeDir
    결과 폴더(결과 루트 기준). 파일은 원래 이름 그대로 저장한다.
.PARAMETER RegistryPath
    본체 복사(RawCopy → 일반 복사)가 모두 실패했을 때 reg save로 저장할 키(예: 'HKLM\SAM', 'HKU\<SID>').
    빈 값이면 reg save를 하지 않는다(로드되지 않은 사용자 하이브 등).
.OUTPUTS
    Invoke-IRCollectionItem 결과 형식 @{Status; RecordCount; Reason; OutputFile}.
      본체 없음                     ABSENT   TargetAbsent
      폴더를 읽지 못함              FAILED   AccessDenied·QueryFailed
      대상 파일 모두 원본 그대로    SUCCESS
      본체를 reg save 사본으로 확보 PARTIAL  (원본이 아닌 사본, 문서 2.1)
      일부만 확보                   PARTIAL  (예: 본체는 확보, LOG1 실패)
      하나도 확보하지 못함          FAILED   본체 복사의 ErrorCode
    RecordCount: 확보한 파일 수. OutputFile: 본체 결과 경로(본체를 못 받았으면 결과 폴더).
    Reason: 원인이 같은 파일은 한 번만 적는다(예: 'SYSTEM, SYSTEM.LOG1: QueryFailed: ... '<file>' ...').
            원인 문장 안의 원본 경로는 '<file>'로 바꿔 파일 이름만 다른 같은 원인을 묶는다.
#>
function Copy-NRHive {
    param([string]$SourceDir, [string]$HiveName, [string]$RelativeDir, [string]$RegistryPath = '')
    $files = Get-NRHiveFile -SourceDir $SourceDir -HiveName $HiveName
    if ($files.ErrorCode) {
        return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''
            Reason = ('{0}: {1}' -f $files.ErrorCode, $files.Message) }
    }
    if (-not $files.MainPath) {
        return @{ Status = 'ABSENT'; RecordCount = 0; OutputFile = ''
            Reason = ('TargetAbsent: {0} not found' -f (Join-Path $SourceDir $HiveName)) }
    }

    $targets = @($files.MainPath) + @($files.LogPaths)
    $copied = 0
    $mainRel = ''
    $mainCode = ''
    $usedRegSave = $false
    # 원인 문장 → 해당 파일 이름 목록(처음 나온 순서 유지). 같은 원인은 한 번만 적기 위해 묶는다.
    $notes = New-Object System.Collections.Specialized.OrderedDictionary
    $addNote = {
        param([string]$Leaf, [string]$Text, [string]$Src)
        $key = [regex]::Replace($Text, [regex]::Escape($Src), '<file>', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
        if (-not $notes.Contains($key)) { $notes.Add($key, (New-Object System.Collections.Generic.List[string])) }
        $notes[$key].Add($Leaf)
    }
    foreach ($src in $targets) {
        $leaf = [IO.Path]::GetFileName($src)
        $rel = '{0}\{1}' -f $RelativeDir, $leaf
        $isMain = ($src -eq $files.MainPath)
        $r = Copy-IRFile -SourcePath $src -RelativeDestination $rel -ItemId 'FR-05' -Mode RawCopyFirst
        if ($r.Success) {
            $copied++
            if ($isMain) { $mainRel = $rel }
            if ($r.Message) { & $addNote $leaf ([string]$r.Message) $src }
            continue
        }
        & $addNote $leaf ('{0}: {1}' -f $r.ErrorCode, $r.Message) $src
        if (-not $isMain) { continue }

        # 본체 원본 확보 실패: 로드된 하이브면 reg save로 사본을 남긴다(발주처 Q7).
        $mainCode = [string]$r.ErrorCode
        if ($RegistryPath) {
            $s = Save-IRRegistryHive -RegistryPath $RegistryPath -RelativeDestination $rel -ItemId 'FR-05' -OriginalName $leaf
            if ($s.Success) {
                $copied++
                $mainRel = $rel
                $usedRegSave = $true
                & $addNote $leaf ('saved by reg save from {0} (copy, not original)' -f $RegistryPath) $src
            }
            else {
                & $addNote $leaf ('RegSave: {0}: {1}' -f $s.ErrorCode, $s.Message) $src
            }
        }
    }

    $reason = (@(foreach ($k in $notes.Keys) { '{0}: {1}' -f ($notes[$k] -join ', '), $k }) -join ' / ')
    if ($copied -eq $targets.Count -and -not $usedRegSave) {
        return @{ Status = 'SUCCESS'; RecordCount = $copied; OutputFile = $mainRel; Reason = $reason }
    }
    if ($copied -gt 0) {
        $out = if ($mainRel) { $mainRel } else { $RelativeDir }
        return @{ Status = 'PARTIAL'; RecordCount = $copied; OutputFile = $out; Reason = $reason }
    }
    $code = if ($mainCode) { $mainCode } else { 'QueryFailed' }
    return @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''; Reason = ('{0}: {1}' -f $code, $reason) }
}

# 목적: 시스템 하이브(SYSTEM, SOFTWARE, SAM, SECURITY, DEFAULT)를 하이브마다 한 행으로 수집한다.
#       SAM·SECURITY에는 계정 비밀번호 해시·저장된 자격 증명이 들어 있다(SYSTEM과 함께 있으면 해시 추출 가능).
# 입력: 없음. 출력: 없음.
function Invoke-NRSystemHiveCollection {
    $configDir = Join-Path $env:SystemRoot 'System32\config'
    # 하이브 파일 → reg save 대체 방식에 쓸 레지스트리 키
    $hives = [ordered]@{
        SYSTEM   = 'HKLM\SYSTEM'
        SOFTWARE = 'HKLM\SOFTWARE'
        SAM      = 'HKLM\SAM'
        SECURITY = 'HKLM\SECURITY'
        DEFAULT  = 'HKU\.DEFAULT'
    }
    foreach ($hive in @($hives.Keys)) {
        $regPath = $hives[$hive]
        Invoke-IRCollectionItem -ItemId 'FR-05' -ItemName $hive -Source (Join-Path $configDir $hive) -ScriptBlock {
            Copy-NRHive -SourceDir $configDir -HiveName $hive -RelativeDir '21_ntfs_registry\hives' -RegistryPath $regPath
        }
    }
}

<#
.SYNOPSIS
    사용자별 하이브(NTUSER.DAT, UsrClass.dat)를 사용자·하이브마다 한 행으로 수집한다.
.DESCRIPTION
    대상 사용자: Get-IRTargetUser(기본 계정 제외, 고아 프로필 포함). 로그인 중인 사용자의 하이브는 잠겨 있어 RawCopy로 받는다.
    결과: 21_ntfs_registry\users\<사용자명>_<RID>\ (고아 프로필은 <폴더 이름>_orphan).
    사용자 목록을 하나도 얻지 못하고 오류가 났으면 'user hives' 한 행을 FAILED로 남긴다.
.OUTPUTS
    없음.
#>
function Invoke-NRUserHiveCollection {
    $userErrors = $null
    $users = @(Get-IRTargetUser -ErrorAction SilentlyContinue -ErrorVariable userErrors)
    if ($users.Count -eq 0 -and $userErrors) {
        $message = ($userErrors | ForEach-Object { $_.Exception.Message }) -join ' / '
        Invoke-IRCollectionItem -ItemId 'FR-05' -ItemName 'user hives' -Source 'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' -ScriptBlock {
            @{ Status = 'FAILED'; RecordCount = 0; OutputFile = ''; Reason = ('QueryFailed: ' + $message) }
        }
        return
    }
    if ($userErrors) { Write-Verbose ('사용자 목록 일부 오류: ' + (($userErrors | ForEach-Object { $_.Exception.Message }) -join ' / ')) }

    foreach ($u in $users) {
        $relDir = '21_ntfs_registry\users\' + $u.FolderName
        # reg save 대체 방식은 하이브가 로드된(로그인 중인) 사용자만 가능하다. 로드되지 않은 하이브는 잠겨 있지 않아 일반 복사로 받는다.
        $canRegSave = ($u.HiveLoaded -and $u.UserSid)
        $hives = @(
            @{ Name = 'NTUSER.DAT'; Dir = $u.ProfilePath; Reg = $(if ($canRegSave) { 'HKU\' + $u.UserSid } else { '' }) },
            @{ Name = 'UsrClass.dat'; Dir = (Join-Path $u.ProfilePath 'AppData\Local\Microsoft\Windows'); Reg = $(if ($canRegSave) { 'HKU\' + $u.UserSid + '_Classes' } else { '' }) }
        )
        foreach ($h in $hives) {
            Invoke-IRCollectionItem -ItemId 'FR-05' -ItemName ('{0} ({1})' -f $h.Name, $u.FolderName) -Source (Join-Path $h.Dir $h.Name) -ScriptBlock {
                Copy-NRHive -SourceDir $h.Dir -HiveName $h.Name -RelativeDir $relDir -RegistryPath $h.Reg
            }
        }
    }
}

#endregion

<#
.SYNOPSIS
    FR-05 수집 진입 함수.
.PARAMETER Context
    New-IRContext 결과.
.OUTPUTS
    없음(collection_log, acquisition 기록).
#>
function Invoke-IRModule {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][pscustomobject]$Context)
    Set-StrictMode -Version 2.0

    # 1. 볼륨별 NTFS 메타파일: 빨리 덮어써지는 것부터($LogFile → $UsnJrnl:$J → $UsnJrnl:$Max → $MFT → $Secure:$SDS).
    $volumes = @(Get-NRTargetVolume -Context $Context)
    foreach ($v in $volumes) {
        Invoke-NRLogFileCollection -Volume $v
        Invoke-NRUsnJournalCollection -Volume $v
        Invoke-NRMftCollection -Volume $v
        Invoke-NRSecureSdsCollection -Volume $v
    }

    # 2. 시스템 하이브
    Invoke-NRSystemHiveCollection

    # 3. 사용자 하이브
    Invoke-NRUserHiveCollection
}
