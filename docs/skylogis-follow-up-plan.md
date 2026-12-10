# 6193b21 후속 보완 계획

범위: 기존 수집/CSV 스키마를 유지하고 필수 판정·전체 상태 및 VM 인수 절차만 보완한다. 다른 폴더는 읽기 전용이다. 완료 후 사용자 요청에 따라 커밋/푸시한다.

1. 기존 RequiredEvidence를 유지하며 각 로그 원본 단위로 판정하고 실제 결과 파일을 확인한다. NTFS 메타파일은 출력 이름만 보지 않고 볼륨별 원본 경로의 실패도 포함한다.
2. 추가 EvidenceConditions로 개별 파일/이름·상대 경로 패턴/최소 개수/최소 크기/MOTW 사본 조건을 설정한다. File 조건은 acquisition와 로그의 원본·출력 관계, Scenario 조건은 파일 manifest와 대상별 원본 루트/사용자 관계를 확인한다. 어떤 조건도 파일을 실행하거나 내용의 악성 여부를 판정하지 않는다.
3. 공통의 Amcache/사용자 하이브/휘발성 TXT, PC의 실행 Prefetch·특정 첨부·메일 저장소·피해 파일·MOTW, DC의 선택적 Prefetch와 메일·Finance·덤프 조건을 구분한다. 미확정 경로와 계정명은 추정하지 않는다.
4. 수집 전반 상태 COMPLETE/PARTIAL/FAILED, 종료 코드 0/2/1을 도입한다. 실질 증거 없이 보고서만 생성된 실행은 FAILED, 일부 확보 후 오류/필수 누락은 PARTIAL이다. 선택적 ABSENT/UNSUPPORTED 및 VMware 계획 제외는 실패가 아니다. 최종화 오류는 FAILED이다. JSON/summary의 수집 상태를 해시 전에 확정하고, 해시 실패 후에는 파일을 고치지 않고 콘솔/종료 코드와 manifest로 판별한다.
5. 회귀: 특정 ZIP 누락/다른 사용자나 볼륨의 성공/사본 누락/LOG1만 있는 하이브/RegSave 부분 확보/메일 저장소와 MOTW 조건/선택 미존재/모듈 실패/최종 해시 실패/봉인 후 변경 방지를 무해한 fixtures로 검증한다. 실제 PS5.1/VMware 검증과 분리한다.
6. hMail/덤프 및 사용자 폴더 리디렉션 읽기 전용 확인 절차와 RawCopy UNC·EVTX·MOTW·USN·긴 경로·공간 예외의 실제 VM 절차를 작성한다. 실행하지 않은 Windows 테스트는 미수행으로 남긴다.
