# 시스템 기준 수집 정리 계획

범위는 windows-ir-collector 내부다. 특정 공격의 파일명·결과물을 모르는 상태에서도 시스템 원본 자료를 보존하는 수집기를 유지한다.

1. 기존 Core / RequiredEvidence / RunStatus / Static 검증을 먼저 실행하여 복사·원본별 판정·최종 해시 잠금 동작을 고정한다.
2. PC의 특정 첨부명·marker·암호화 확장자·실행 파일별 Prefetch 요구와 DC의 특정 피해 파일·유출 ZIP 요구를 제거한다. PC는 메일 프로필·Downloads·Temp·Documents 전체를 기존 상한 안에서 수집하고 DC는 확인된 hMailServer·Finance 경로를 유지한다.
3. 그 요구만을 위해 추가한 전체 볼륨 Discovery, AcrossSources 합산, 추출 경로 필터와 전용 시험을 제거한다. 공격 파일 조건 전용 판정 함수와 실행 컨텍스트의 원본 목록도 함께 제거한다. 사용 중인 주 하이브 파일 판정, MOTW 사본, 기존 모듈/설정 이름과 CSV 구조는 유지한다.
4. 일반 파일명·빈 대상·정상 미존재·실제 복사/상한 실패의 회귀 시험을 추가한다. Thunderbird의 profiles.ini 미존재만으로 실패하지 않으며 외부 저장소 미확보 경고는 유지한다.
5. 사용 문서와 VM 인수 절차를 현재 동작에 맞춘다. macOS 모의 검증과 실제 Windows VM 미실행을 명확히 구분한다.
6. 구문·인코딩·PS5.1 정적 호환성·회귀 시험과 최종 diff를 검토한 후 커밋하고 푸시한다.

## 대체 경로 검토

- RawCopy, RegSave, Windows API/CIM 대체 경로는 Windows 잠금·권한·버전 제약에 대응하는 기존 수집 경로다. 이번 정리에서 일괄 삭제하지 않는다.
- 실제 수집 실패·탐색 상한·외부 Thunderbird 저장소 미확보를 정상 성공으로 숨기지 않는다.
- 전체 볼륨 후보 탐색의 추가 큐·타이머·루트 예외 및 원본 합산은 기본 수집 요구에서 제거되어 삭제 대상이다. 공격 지표의 부재를 수집 실패로 해석하지 않는다.

## 검증 결과

- macOS ARM64 / PowerShell 7.4.6: Core 51, RequiredEvidence 29, SystemScope 32, RunStatus 23, 합계 135 assertion PASS.
- 28개 PowerShell 파일 구문/UTF-8 BOM·CRLF 및 JSON 검증 PASS. PSScriptAnalyzer PS5.1 구문·Windows 17763 명령 카탈로그 대리 검사 0건.
- 변경한 모듈 23/80 및 Core/RequiredEvidence/SystemScope 시험의 일반 Warning/Error 분석 0건. 실제 Windows/VMware 검증은 미실행이다.
- macOS 파일 잠금 시험을 Windows 복사 실패 증거로 사용하지 않았다. SystemScope의 복사 거부·EVTX·원본 Windows 경로는 명시적 모의이며, 파일 내용/해시/사용자 분리/크기 제한은 실제 무해한 파일로 검증했다.
- 원본별 하이브 판정과 보고서/해시 봉인 회귀는 유지했다. 함수 정의와 호출 AST를 대조하여 추가로 참조 없는 수집 함수는 발견하지 않았다.


소비 코드가 없는 RegistryValues.Enabled 설정과 필수 키 검사도 제거했다. 레지스트리 원본 하이브 수집은 유지한다.
