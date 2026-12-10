# windows-ir-collector

현대오토에버 모빌리티 SW 스쿨 IT 보안 과정 최종 프로젝트 — Windows 침해사고 초동대응 수집기.

하나의 Windows PowerShell 5.1 코드에 공통 설정과 PC/DC 차이 설정을 병합합니다. SkyLogis 대상은 x64 Windows 10 22H2(19045) 업무 PC와 Windows Server 2022(20348) DC이며, 기존 Windows 11 23H2/24H2(22631/26100) 경로도 유지합니다. 실제 Windows VM 통합 검증은 아직 수행하지 않았습니다.

관리자 **64비트 Windows PowerShell 5.1**에서 실행합니다. 수집기 공유는 읽기 전용으로 두고 결과 공유는 별도로 미리 만들고 쓰기 권한을 부여합니다. PC/DC는 사용 가능한 외부 UNC 또는 관리자 세션에 보이는 네트워크 드라이브가 필요합니다. 공유 실패 시 로컬 디스크로 대체하지 않습니다.

```powershell
# SKY-PC01 또는 SKY-DC01의 관리자 창에서 공유의 수집기 폴더를 열고 실행
.\Run.cmd -CaseId 'SKY-IR-001'
```

PC/DC의 Run.cmd는 호스트명으로 프로파일을 선택하고 결과를 VMware의 IR-Windows-Evidence 공유에 씁니다. 사건 메타데이터를 기록한 직후 WinPmem으로 라이브 RAM을 30_memory/memory.raw에 수집합니다. VMware 스냅샷 없이 실행할 수 있습니다. WinPmem은 `-Profile Default`에 남아 있습니다.

전체 상태는 COMPLETE(0), PARTIAL(2), FAILED(1)입니다. 메모리 이미지 누락 또는 불완전 등 필수 항목 실패는 다른 실질 증거가 있으면 PARTIAL입니다. 실질 증거가 없거나 사전 점검·최종화·해시 오류가 발생하면 FAILED입니다. 메모리 완료는 메타데이터의 Completed=true, 필수 physical_memory_image의 COLLECTED, 최종 SHA-256 검증으로 확인합니다. JSON/summary는 해시 직전 상태이므로 콘솔 종료 코드와 최종 manifest/독립 검증도 확인합니다.

실행 전 아래 사항을 확인합니다.

- 호스트에서 tools/Get-Tools.ps1을 이름 필터 없이 실행해 고정된 WinPmem과 RawCopy 역할 전체를 준비합니다. -VerifyOnly로 `config/tools.json` 해시를 검증합니다. 피해 VM에서의 다운로드는 피합니다.
- PC는 실제 사용자별 Thunderbird·Downloads·Temp·Documents를 파일명에 관계없이 기존 상한 안에서 복사합니다. 확인된 사용자 경로와 미확인 리디렉션은 [VM 경로 확인](docs/vm-path-checks.md)에 구분했습니다.
- DC는 확인된 hMailServer Logs/Data 및 실행 시 `Get-SmbShare Finance`로 조회한 경로를 수집합니다. 전체 볼륨 후보 탐색과 특정 공격 파일의 필수 판정을 제거했습니다.
- 모듈/설정/CSV의 `ScenarioArtifacts` 이름은 호환성을 위해 유지하지만 동작은 시스템별 설정 파일 수집입니다. 배포 시 코드와 설정을 함께 갱신합니다.
- 용량/파일 수 제한과 필수 증거 목록을 검토합니다. 수집 결과만으로 침해 여부나 전체 메일 확보 여부를 확정하지 않습니다.

[실행 안내서](docs/실행안내서.md) · [산출물 명세](docs/output-structure.md) · [테스트](tests/README.md) · [VM 인수 검증](tests/acceptance.md) · [후속 변경 결과](docs/skylogis-follow-up-report.md) · [필수 증거 조건](docs/required-evidence.md) · [VM 경로 확인](docs/vm-path-checks.md) · [6193b21 구현 보고서](docs/skylogis-implementation-report.md)
