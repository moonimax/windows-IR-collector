# 필수 증거 조건과 전체 수집 상태

수집 성공은 시스템 자료 확보 여부다. 특정 공격 파일, 실행 흔적 또는 침해 여부를 판정하지 않는다. 정상 시스템에서도 적용 가능한 수집을 마치면 COMPLETE가 될 수 있다.

## 기본 정책

| 자료 | PC/DC 정책 |
| --- | --- |
| 이벤트·휘발성·NTFS·시스템 하이브 | collect.json의 공통 RequiredEvidence 유지. DC는 Directory Service 추가. 이벤트는 설정된 채널에 남아 있는 전체 EVTX를 내보냄 |
| Amcache·사용자 주 하이브 | 공통 File 조건 유지. Amcache.hve, 각 원본의 NTUSER.DAT와 UsrClass.dat 실제 사본 확인. LOG1만으로 주 하이브 확보로 판정하지 않음 |
| Prefetch | 두 프로필 모두 선택적인 *.pf. 특정 프로그램 실행이나 Prefetch 생성 정책을 전제하지 않음 |
| MOTW·브라우저·메일·업무 파일 | 존재하는 대상과 파일을 수집. 특정 첨부명·암호화 확장자·메일 내용·MOTW 존재를 필수로 요구하지 않음 |
| 메모리 | PC/DC는 사건 메타데이터 직후 WinPmem으로 라이브 RAM을 수집. 필수 physical_memory_image 조건은 완료된 30_memory/memory.raw를 확인 |

PC의 파일 대상은 Thunderbird, Downloads, Temp, Documents이고 파일명 패턴은 모두 `*`다. DC는 확인한 hMailServer Logs/Data와 실행 시 조회한 Finance 공유 경로를 사용한다. 전체 볼륨에서 특정 형식의 파일을 찾는 탐색은 하지 않는다. 선택 대상의 정상 미존재는 ABSENT/EMPTY이며 오류와 구분한다. 존재하는 대상의 접근 거부·복사 실패·상한 초과·확인된 외부 Thunderbird 프로필 미확보는 실패/부분 수집으로 남긴다.

## 판정 단위와 설정

- `RequiredEvidence`: 기존 항목 문자열을 원본 Source별로 평가하고 실제 출력 파일을 확인한다. NTFS는 원본 메타파일 경로로 실패 볼륨도 구분한다. System 이벤트와 SYSTEM 하이브를 구분한다. 정상 0건 EVTX/조회도 실제 출력이 있어야 COLLECTED다.
- `EvidenceConditions`: `Kind=File`만 지원한다. ItemId/LogItemPattern/SourcePattern으로 원본 로그를 정하고 acquisition의 원본·출력 연결과 실제 파일·최소 크기를 검증한다. RegSave 등 부분 확보는 REVIEW다. 사용자/볼륨의 성공으로 다른 원본 실패를 가리지 않는다.
- 특정 공격 파일에 사용하던 Kind=Scenario, Subjects, FileNames, RelativePatterns, RequireMOTW, AcrossSources 판정은 제거했다. 기존 설정에 남아 있는 Kind=Scenario는 오류로 처리되므로 배포 시 코드와 설정을 함께 갱신한다. 파일 원본·사본·해시·MOTW는 기존 manifest/acquisition에 계속 기록한다.

```json
{
  "Name": "ntuser_main_per_user",
  "Kind": "File",
  "Required": true,
  "ItemId": "FR-05",
  "LogItemPattern": "NTUSER.DAT (*)",
  "SourcePattern": "*\\NTUSER.DAT",
  "OutputPattern": "21_ntfs_registry\\users\\*\\NTUSER.DAT",
  "MinimumCount": 1,
  "MinimumBytes": 1
}
```

ItemId/LogItemPattern/OutputPattern은 필수이고 SourcePattern은 기본 `*`, 최소 개수는 기본 1, 최소 바이트는 기본 1이다. 개수는 1 이상, 바이트는 0 이상이어야 한다. 절대 출력 경로·`..`·ADS 경로·실제 사본 없는 성공 행은 인정하지 않는다. 이름 중복·잘못된 Kind·필드 누락·boolean 아닌 Required는 최종화 오류로 FAILED/1이다.

공통과 프로필 EvidenceConditions는 이름이 유일한 조건들을 추가 병합한다. EventChannels/RequiredEvidence는 추가 후 중복 제거하고 Targets는 교체한다. 공통 필수 조건 변경은 공통 설정에서 한다. 사용자 하이브 등의 실제 미존재도 필수 MISSING으로 보고될 수 있으므로 실행 결과의 원본별 사유를 확인한다. 이를 공격 흔적으로 해석하거나 통과를 위해 파일을 생성하지 않는다.

COLLECTED는 조건 충족, REVIEW는 부분 확보/대상 오류 동반, MISSING은 조건 미충족이다. Required=false의 정상 미존재는 전체 상태를 낮추지 않는다. 선택 항목이라도 실제 FAILED/PARTIAL은 수집 오류다.

## 전체 상태와 최종화

| 상태 | 기준 | 종료 코드 |
| --- | --- | --- |
| COMPLETE | 실질 수집 자료 확보 + 시스템 필수 조건 충족 + 수집 FAILED/PARTIAL 없음 + 최종화/해시 성공 | 0 |
| PARTIAL | 일부 자료 확보 + 필수 MISSING/REVIEW 또는 항목/모듈 FAILED/PARTIAL 또는 필요한 모듈 비활성 | 2 |
| FAILED | 실질 자료 없이 보고서만 생성, 또는 사전 점검/최종화/해시 오류 | 1 |

FR-02~07의 실제 출력으로 실질 자료를 확인한다. PC/DC 메모리가 누락되거나 불완전하면 physical_memory_image가 필수 조건을 충족하지 못한다. 다른 실질 증거가 있으면 PARTIAL/2이며 실질 증거가 없으면 FAILED/1이다. 선택 항목의 정상 ABSENT/UNSUPPORTED, Default의 명시적 메모리 제외 및 대상 없는 모듈 23 비활성은 정상 제외다. COMPLETE는 전체 디스크·모든 원격 메일·모든 과거 로그 확보의 보증이 아니다.

JSON/summary에는 해시 직전 상태를 저장한다. 로그 봉인 후 manifest를 마지막으로 만들고 기존 해시 대상 파일을 변경하지 않는다. 해시 오류는 콘솔 OverallStatus=FAILED/1과 manifest의 실패 행/미생성으로 확인한다. JSON의 IntegrityStatus는 REQUIRES_FINAL_MANIFEST_VERIFICATION이다. 종료 코드와 필수 결과를 확인한다. 메모리는 MemoryAcquisition.Completed=true 및 physical_memory_image=COLLECTED를 확인하고 최종 manifest의 memory.raw SHA-256을 독립 verifier로 대조한다. 무결성 PASS는 침해 여부나 수집 범위 밖의 완전성을 증명하지 않는다.
