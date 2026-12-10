# VM에서 확인할 증거 경로

프로젝트 문서 재확인 및 이후 사용자가 제공한 VM 조회 결과를 구분해 기록한다. 아래 명령은 **운영자가 Windows VM에서 수행할 읽기 전용 확인 절차이며 에이전트가 VM에서 실행한 결과가 아니다.** 확인 결과와 수정한 설정의 해시는 사건 인수 기록에 남긴다. 최종화된 수집 결과 안의 설정/보고서를 수정하지 않는다.

## 프로젝트 문서에서 확정한 범위

근거는 프로젝트 `skylogis-docs`의 다음 문서이다. 해당 문서는 수정하지 않았다.

| 근거 | 확인된 내용 | 확정되지 않은 내용 |
| --- | --- | --- |
| `01-infra/onprem-servers-dc-db-api.md` §1.4 | hMail 로그 `C:\Program Files (x86)\hMailServer\Logs` | 서비스가 실제 사용하는 DataFolder 및 INI 위치 |
| 프로젝트 인프라 문서 | Finance 공유, Thunderbird 및 사용자 폴더 구성 | 사용자별 실제 리디렉션·외부 메일 저장소는 VM 확인 필요 |

hMailServer의 실제 저장소와 사용자 경로는 아래 사용자 VM 조회 결과로 확인했다. 특정 공격 파일의 이름이나 위치를 수집 설정에 요구하지 않는다. 전체 볼륨 후보 탐색은 제거했고, 시스템 로그·NTFS 및 확인한 애플리케이션/사용자 폴더를 수집한다.

## 사용자가 제공한 VM 조회 결과

에이전트의 직접 실행이나 수집기 인수 시험 결과가 아닌, 사용자가 채팅에 제공한 조회 출력이다.

| 항목 | 확인된 값/범위 | 반영 |
| --- | --- | --- |
| DC hMail 서비스 | Running, `C:\Program Files (x86)\hMailServer\Bin\hMailServer.exe` RunAsService | 설치·실행 경로 관측 기록 |
| DC hMail INI | INI 파일 열거 결과와 DataFolder/LogFolder 값 제공. INI의 전체 경로 문자열은 첨부 출력에 없음 | INI 절대 경로는 별도 확정하지 않음 |
| DC DataFolder | `C:\Program Files (x86)\hMailServer\Data`, 폴더 조회 및 `skylogis.co\kang.hw` 하위 479바이트 .eml 조회 성공 | hmail_mailstore.Path 반영. 특정 피싱 메일/본문 분석 결과로 간주하지 않음 |
| DC LogFolder | `C:\Program Files (x86)\hMailServer\Logs`, 폴더 조회 성공 | 기존 Path 유지, 근거 갱신 |
| DC Finance | Get-SmbShare 결과 `C:\Finance`, 폴더 조회 성공 | ShareName=Finance 및 실행 시 로컬 Path 조회 유지. 빈 Target.Path는 Share 대상의 정상 설정 |
| DC 사용자 프로필 | `C:\Users\Administrator`, `C:\Users\svc_backup`, Loaded=True | 프로필 조회 관측값만 기록. 필수 사용자 범위 자동 축소 없음 |
| PC 사용자 프로필 | `C:\Users\Administrator`, `C:\Users\EMP-014` Loaded=True; `C:\Users\localadmin` Loaded=False | 동일. localadmin HKU 조회 출력 없음은 미로드 상태와 구분 |
| DC 사용자 폴더 | Administrator·svc_backup의 Documents, Downloads, Roaming/Local AppData, 현재 TEMP/TMP가 각 프로필 아래 표준 경로이며 존재 | 후속 전체 문자열/폴더 조회로 확인. Documents\결산은 두 사용자 모두 미존재 |
| PC 사용자 폴더 | Administrator·EMP-014에서 같은 표준 경로 및 존재 확인. localadmin은 하이브 미로드로 조회 건너뜀 | 기존 User Target 상대 경로 유지. localadmin의 리디렉션은 미확인 |
| PC Thunderbird | EMP-014의 profiles.ini, 두 프로필 폴더, default-release의 prefs.js 및 내부 메일 폴더 확인 | 기존 thunderbird Target이 확인된 두 프로필/메일 경로를 포함. 외부 Target 추가 불필요 |

서비스 프로필(NetworkService/LocalService/systemprofile)의 값은 피해 사용자 폴더의 근거로 사용하지 않는다. 이후 사용자 폴더 조회는 일반 사용자 프로필을 대상으로 전체 문자열을 출력하고, 미로드 하이브는 새로 로드하지 않는다.

## 후속 사용자 폴더·Thunderbird 조회 상세 (2026-12-07 KST)

이번 첨부는 앞서 잘렸던 경로를 전체 문자열과 폴더 속성으로 보완한다. DC의 Administrator·svc_backup, PC의 Administrator·EMP-014에서 다음 상대 경로를 확인했다. 각 경로는 해당 사용자 프로필 기준이며, 다른 사용자나 과거 실행 당시 환경으로 일반화하지 않는다.

| 항목 | 확인된 프로필 기준 경로 | 관측 범위 |
| --- | --- | --- |
| Documents | `Documents` | 폴더 존재. 네 사용자 모두 하위 `결산` 폴더는 미존재 |
| Downloads | `Downloads` | 폴더 존재 |
| Roaming AppData | `AppData\Roaming` | 폴더 존재 |
| Local AppData | `AppData\Local` | 폴더 존재 |
| 현재 TEMP/TMP | `AppData\Local\Temp` | 환경 설정과 폴더 존재. 과거 침해 단계의 실행 환경은 미확인 |

조회한 폴더 자체의 속성에 ReparsePoint가 없고 LinkType/Target 연결 값이 없었다. 이 조회만으로 모든 상위·하위 경로의 링크 부재까지 보증하지 않는다. PC localadmin은 Loaded=False로 조회하지 않았으며 확인을 위해 하이브 로드나 로그온을 새로 수행하지 않는다.

PC Thunderbird의 확인 루트는 `C:\Users\EMP-014\AppData\Roaming\Thunderbird`다.

| 항목 | 루트 기준 경로 또는 결과 | 반영/한계 |
| --- | --- | --- |
| Profile0 | `Profiles\fytdegbg.default-release`, IsRelative=1 | 폴더와 prefs.js 확인 |
| Profile1 | `Profiles\ex04m5ll.default`, IsRelative=1, Default=1 | 폴더 존재, prefs.js는 파일 미존재 오류. 재생성하거나 제외하지 않음 |
| 설치별 기본값 | InstallD78BF5DD33499EC2의 Default는 `Profiles/fytdegbg.default-release`, Locked=1 | Profile1의 Default=1과 별개. 실제 사용 프로필을 단정하거나 한쪽만 수집하지 않음 |
| IMAP 저장소 | `Profiles\fytdegbg.default-release\ImapMail\10.20.30.10` | prefs.js 절대/상대 설정과 폴더 조회 일치. `INBOX` 567바이트 및 .msf 확인 |
| Local Folders | `Profiles\fytdegbg.default-release\Mail\Local Folders` | prefs.js 절대/상대 설정과 폴더 조회 일치. 조회된 Trash/Unsent Messages는 0바이트 |
| PC Administrator | Thunderbird profiles.ini 없음 | EMP-014의 설정으로 대체하지 않음 |

두 메일 저장소 모두 기존 Target 루트 내부이므로 별도 Machine Target이나 사용자 절대 경로 고정이 필요하지 않다. 파일 목록은 일부만 출력됐으며 INBOX 크기만으로 특정 피싱 메일 원문/첨부나 전체 IMAP 본문 동기화를 확인하지 않는다. 실제 사본·acquisition 기록을 갖춘 수집 전에는 COLLECTED로 표시하지 않는다.

### 남은 확인

- 확인된 네 사용자의 표준 Documents/Downloads/현재 Temp 경로는 반복 조회할 필요가 없다. Documents 전체를 수집하므로 특정 하위 폴더가 없어도 정상이다.
- PC localadmin의 리디렉션과 외부 애플리케이션 저장소는 미확인이다. 확인을 위해 하이브를 새로 로드하거나 앱을 시작하지 않는다.
- Thunderbird의 내부 두 프로필을 모두 유지한다. 메일 설정 파일·작은 INBOX만으로 전체 IMAP 본문이나 특정 메일 확보를 보증하지 않는다.
- Windows/VMware 인수 시험은 [acceptance.md](../tests/acceptance.md)에 따라 별도 수행한다. 기존 경로 조회는 수집 성공 검증이 아니다.

## DC: hMailServer DataFolder

1. 관리자 Windows PowerShell 5.1에서 서비스의 실제 실행 경로를 조회한다. 서비스가 없으면 해당 사실을 기록하며 설치 경로를 추측하지 않는다.

```powershell
Get-CimInstance Win32_Service -Filter "Name='hMailServer'" |
    Select-Object Name,State,PathName
```

2. 확인한 실행 파일 폴더/설치 자료에서 **실제로 사용하는** `hMailServer.INI`를 확인한다. Bin 아래 파일은 확인 후보이며 운영 경로로 단정하지 않는다. 여러 INI가 있으면 서비스 버전·배포 기록과 대조한다. INI가 없거나 모호하면 설정은 비워 둔다.
3. 아래 `$ini`를 확인된 파일로 지정한다. 전체 INI에는 DB 자격증명이 있을 수 있으므로 `[Directories]`의 필요한 키만 표시한다. INI를 실행하지 않는다.

```powershell
$ini = '<확인한 hMailServer.INI의 전체 경로>'
$section = ''
Get-Content -LiteralPath $ini | ForEach-Object {
    $line = $_.Trim()
    if ($line -match '^\[([^\]]+)\]$') { $section = $Matches[1] }
    elseif ($section -eq 'Directories' -and $line -match '^(DataFolder|LogFolder)\s*=\s*(.*)$') {
        [pscustomobject]@{Key=$Matches[1];Value=$Matches[2]}
    }
}
```

4. DataFolder의 실제 존재/로컬 절대 경로/접근 권한을 `Get-Item -LiteralPath '<확인값>'`로 확인한다. 한정된 도메인·메일박스 하위 폴더에서 `.eml`이 있는지도 확인하고 `hmail_mailstore.Path`에 그 검증된 로컬 폴더를 입력한다. 서비스 설정·계정·로그 수준은 변경하지 않는다. 전 볼륨 재귀 검색이나 메일 앱 실행은 필요하지 않다.

hMailServer 소스의 [INI 설정 구현](https://github.com/hmailserver/hmailserver/blob/master/hmailserver/source/Server/Common/Application/IniFileSettings.cpp)은 `[Directories]`의 `DataFolder`를 읽는다. 이 근거는 **VM의 실제 설치 경로를 보증하지 않는다.** 확인한 VM 버전/INI와 대조해야 한다.

## DC: Finance

Finance는 `Get-SmbShare -Name Finance`로 실제 로컬 Path를 조회한다. UNC를 원본 Path로 입력하지 않는다. 특정 업무 파일이나 공격 후 생성될 파일의 이름을 요구하지 않는다. 이름을 모르는 파일·삭제 파일의 추가 분석에는 원본 로그와 별도 디스크 증거를 사용한다.

## PC/DC: 사용자 프로필과 폴더 리디렉션

관리자 자신의 `$env:USERPROFILE`, `$env:APPDATA`, `$env:TEMP`는 피해 사용자 경로가 아니다. 먼저 실제 SID/프로필을 확인한다.

```powershell
Get-ChildItem -LiteralPath 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' |
    ForEach-Object {
        $v = Get-ItemProperty -LiteralPath $_.PSPath
        [pscustomobject]@{SID=$_.PSChildName;ProfileImagePath=$v.ProfileImagePath}
    }
```

확인한 사용자 SID의 하이브가 **이미 로드돼 있을 때만** 다음을 읽는다. 확인을 위해 로그온시키거나 `reg load`로 하이브를 새로 로드하지 않는다. 로드되지 않았으면 먼저 확보한 하이브 사본의 오프라인 분석 또는 기존 운영 기록으로 확인한다.

```powershell
$sid = '<확인한 사용자 SID>'
$shell = 'Registry::HKEY_USERS\'+$sid+'\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
# REG_EXPAND_SZ는 관리자 환경으로 확장하지 않고 원문을 읽는다.
foreach ($path in @($shell,('Registry::HKEY_USERS\'+$sid+'\Environment'),('Registry::HKEY_USERS\'+$sid+'\Volatile Environment'))) {
    if (Test-Path -LiteralPath $path) {
        $key = Get-Item -LiteralPath $path
        try {
            foreach ($name in @('Personal','{374DE290-123F-4565-9164-39C4925E467B}','AppData','Local AppData','TEMP','TMP','USERPROFILE','APPDATA','LOCALAPPDATA') | Select-Object -Unique) {
                [pscustomobject]@{Key=$path;Name=$name;RawValue=$key.GetValue($name,$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)}
            }
        } finally { $key.Close() }
    }
}
# Personal=Documents, GUID=Downloads. 값에 환경 변수/UNC/OneDrive가 있는지 확인한다.
```

`%USERPROFILE%` 등은 해당 SID의 실제 프로필 기준으로 해석한다. 관리자 프로세스의 `ExpandEnvironmentVariables`로 다른 사용자의 값을 일괄 치환하지 않는다. 값이 없으면 프로필 아래 기본 경로는 **후보**로만 확인한다. Documents 리디렉션이 확인되면 실제 문서 폴더의 위치를 기록한다. Temp는 사용자/세션마다 다를 수 있으므로 실제 실행 당시 환경과 현재 값을 구분한다.

## PC: Thunderbird의 프로필과 메일 별도 위치

1. 위에서 확인한 **그 사용자**의 실제 Roaming AppData 아래 `Thunderbird\profiles.ini`를 읽는다. 자동으로 Thunderbird를 시작하지 않는다.

```powershell
Get-Content -LiteralPath '<사용자 실제 AppData>\Thunderbird\profiles.ini'
```

2. 각 프로필의 `IsRelative`, `Path`를 대조한다. 상대 경로는 Thunderbird 설정 루트 기준, 절대 경로는 그 경로의 존재를 확인한다. 프로필 폴더의 `prefs.js`에서는 메일 디렉터리 설정 문자열만 읽는다. JS로 실행하지 않는다.

```powershell
Select-String -LiteralPath '<확인한 프로필>\prefs.js' `
    -Pattern 'mail\.server\.server\d+\.directory(-rel)?"'
```

3. Mail/ImapMail 또는 별도 mail directory의 실제 mbox/Maildir 파일을 확인한다. `.msf`/`profiles.ini`만 있어서는 메일 본문 확보 조건을 만족하지 않는다. IMAP 본문이 로컬에 내려오지 않았으면 수집기로 원격 전체 메일을 확보했다고 할 수 없다. 이 확인을 위해 온라인 동기화를 새로 실행하지 않는다.

Mozilla의 [프로필 문서](https://support.mozilla.org/en-US/kb/profiles-where-thunderbird-stores-user-data)와 [계정 Local Directory 문서](https://support.mozilla.org/en-US/kb/dangerous-directories-Thunderbird-account-settings)를 참고하되 VM의 profiles.ini/prefs.js를 근거로 한다.

## 확인 결과를 설정에 적용

- 동일 프로필 아래의 확인한 상대 경로는 User Target.Path에 반영한다. 사용자마다 다르거나 외부 로컬 저장소이면 고유 Name을 가진 Machine Target으로 확인한 경로만 추가한다. 파일명은 사전 공격 지표로 제한하지 않는다.
- 모듈 23은 사용자 폴더 리디렉션을 전부 자동 해석하지 않는다. 등록된 각 프로필과 실제 저장 위치가 포함되는지 확인한다. 활동 모듈의 일부 MOTW 리디렉션 지원과 구분한다.
- Thunderbird 프로필 외부 저장소는 별도 대상 또는 외부 획득으로 보완한다. 원격 IMAP 미동기화 메일은 로컬 사본의 확보 범위 밖이다. Subject/특정 메일 이름의 필수 조건은 사용하지 않는다.
- UNC 원본·junction/symlink·드라이브 루트·수집기/출력과 겹치는 원본은 허용하지 않는다. 다른 서버의 리디렉션 대상은 해당 서버/디스크의 별도 획득 절차를 사용한다.
- 호스트 준비용 사본에서 코드/설정을 함께 갱신하고 읽기 전용 실행 공유로 배포한다. 실제 확인 근거·사용자·시각을 남긴다. 운영 경로를 추정하지 않는다.
