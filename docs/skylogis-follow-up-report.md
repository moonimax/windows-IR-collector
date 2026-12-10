# SkyLogis 시스템 기준 수집 보완 결과

2026-12-07 KST. 변경은 windows-ir-collector 안으로 제한했다. 기존 사용자 제공 VM 경로 관측은 유지했다. 실제 Windows/VMware 인수 시험은 미실행이다.

## 최종 동작

- PC는 Thunderbird·Downloads·Temp·Documents를 파일명에 관계없이 기존 상한 안에서 수집한다. 특정 첨부명·추출 marker·암호화 확장자·피해 하위 폴더를 전제하지 않는다.
- DC는 확인된 hMailServer Logs/Data와 실행 시 Get-SmbShare Finance로 조회한 원본을 수집한다. 특정 업무 파일·유출 파일을 필수로 요구하지 않는다.
- Prefetch 전체 수집은 유지하고 특정 실행 파일의 Prefetch 필수 조건은 제거했다. 두 프로필에서 정상 미생성은 선택 항목이다.
- 모듈/설정 이름 ScenarioArtifacts와 scenario_files.csv·acquisition.csv 등 기존 CSV 구조는 유지한다. PC Target 이름은 downloads/temp/documents로 변경했다. 코드와 설정을 함께 배포한다.
- 특정 공격 파일 조건에만 쓰이던 Kind=Scenario 판정·사용자/파일명/MOTW 조건·원본 목록, 전체 볼륨 후보 탐색·합산·추출 경로 필터 및 전용 시험을 제거했다. 지원되는 EvidenceConditions는 Kind=File이다.
- Thunderbird profiles.ini 자체가 없다는 이유만으로 오류를 만들지 않는다. 외부 프로필 미확보 경고는 유지한다. IMAP 원격 본문 확보는 보증하지 않는다.
- 이벤트는 설정 채널의 전체 보존분을 EVTX로 내보낸다. 현재 시스템/파일시스템/레지스트리/활동 공통 수집과 실제 실패 기록을 유지했다.
- 최종 보고서/로그 봉인 후 해시를 생성하며, 해시 이후 기존 대상 파일을 수정하지 않는다. COMPLETE/0·PARTIAL/2·FAILED/1은 수집 상태이고 침해 판정이 아니다.

## 제거와 유지 판단

전체 볼륨 ZIP/SQL/CSV 탐색은 파일 이름 의존성을 일반적으로 해결하지 못하며 핵심 수집을 지연시킬 수 있어 제거했다. 해당 기능의 추가 큐·타이머·루트 예외·합산 상태를 함께 정리했다. RawCopy/RegSave와 기존 Windows 호환 대체 경로는 잠금·권한 등 실제 수집 제약에 필요하므로 유지했다. 모듈 23의 상한 복사는 RawCopy 우회를 사용하지 않으므로 해당 모듈만 활성화했을 때 불필요한 RawCopy 사전 요구를 제거했다.

## 검증과 한계

변경 전 Core 51 / RequiredEvidence 39 / RunStatus 23 및 Static 검증을 통과했다. 새 시스템 기준 회귀 시험은 변경 전 시나리오 설정에서 실패함을 확인한 후 구현했다. 변경 후 Core 51 / RequiredEvidence 29 / SystemScope 32 / RunStatus 23, 합계 135 assertion PASS. 28개 PowerShell 파일 구문/인코딩·JSON 검사 PASS, PS5.1 정적 호환성 대리 검사 0건, 변경 수집/시험 스크립트 Warning/Error 0건이다. 자세한 한계는 [정리 계획](system-scope-cleanup.md)을 따른다.

사용자 폴더 리디렉션 전부를 모듈 23이 자동 해석하지 않는다. 확인된 기본 경로는 유지하고 미확인 사용자/외부 저장소는 VM 경로 절차에서 구분했다. 설정 폴더 밖 원본·삭제 파일 내용·전체 원격 메일·회전된 과거 로그는 보증하지 않는다. 별도 메모리/디스크와 중앙 로그 인수는 운영 절차로 남는다.

실제 Windows 10 22H2/Server 2022의 RawCopy UNC 실행/출력·EVTX 공유 출력·ADS·대용량 USN·긴 경로·공간 부족은 [인수 절차](../tests/acceptance.md)를 수행해야 한다. 모의 시험 PASS를 VM PASS로 전사하지 않는다.

소비 코드가 없는 RegistryValues.Enabled 설정과 필수 키 검사도 제거했다. 레지스트리 원본 하이브 수집은 유지한다.


## DC 실환경 보고 후 수정 — 1.2.1-skylogis

운영자가 제공한 LAB-DC-002 요약은 필수 증거 COLLECTED, SUCCESS 70 / EMPTY 7 / ABSENT 9 / UNSUPPORTED 2 / PARTIAL 4 / FAILED 0, 종료 2였다. 이는 사용자 제공 실행 기록이며 수정본 검증 결과가 아니다. 실제 사본·최종 manifest의 독립 검증은 별도다.

- Precheck의 PS5.1 미지원 [ulong]을 [UInt64]로 교체했다. 4GiB 초과 용량과 unknown 반환을 모의 검사하고 정적 검사에서 [ulong] 사용을 금지했다.
- ARP에서 LinkLayerAddress 속성은 있지만 빈 값이면 원본 빈 값을 유지하고 NotApplicable 사유를 남긴다. 이는 루프백 등 정상 이웃 항목일 수 있다. 속성 자체 없음·IP 누락·다른 필수 값 누락은 계속 부분 수집이다.
- Windows에서 Zone.Identifier를 .NET Framework FileStream 문자열 경로로 열지 않고 FileSystem provider의 Get-Content -Stream으로 바이트를 읽는다. PS5.1은 Encoding Byte, PS6+는 AsByteStream이다. 최대 1MiB+1까지만 읽어 상한 초과를 판정하고, 원문은 기존 공유 결과의 일반 sidecar로 보존한다. 비존재와 접근 거부를 구분하며 상한 보장을 못 하는 RawCopy 대체는 추가하지 않았다.
- 기존 CSV 열/필수 증거/최종 해시 봉인 순서는 유지한다. 기존 결과를 덮어쓰거나 사후 수정하지 않는다.

macOS PowerShell7.4.6에서 Static(29개 소스), Core51 / RequiredEvidence29 / SystemScope32 / RunStatus23의 기존 135 assertion과 Test-VMRegression을 통과했다. 신규 검사는 실제 사본 바이트 보존·빈 스트림·1MiB 경계·초과·부재·거부, ARP 필수 값, UInt64 용량을 검사한다. ADS provider 및 native 용량 API는 모의다. 실제 Windows PowerShell5.1/DC/HGFS 수정본 시험은 운영자 재수행 대기다.

갱신은 호스트 Windows 저장소에서 status 확인, 로컬 변경이 있으면 stash로 보관, pull --ff-only, 최종 commit 확인 순서다. tools/bin은 Git 제외라 일반 pull로 삭제하지 않는다. 기존 stash는 바로 pop하지 않고 필요한 설정 변경만 검토한다. git reset --hard나 clean은 사용하지 않는다. DC는 새 CaseId로 실행하고 free_space의 타입 오류, arp의 실제 상태, scenario 파일의 MOTW와 본체 상태, 종료 코드, 호스트 Verify-Evidence를 확인한다. HGFS 자체가 공간을 반환하지 못하면 타입 오류와 구분된 unknown 경고가 남을 수 있다.
