# SkyLogis 변경 계획 안내

초기 구현 계획은 기존 커밋 이력에 보존되어 있다. 현재 시스템 기준 수집 정리 계획은 [system-scope-cleanup.md](system-scope-cleanup.md), 실제 정책은 [required-evidence.md](required-evidence.md)를 따른다.

공통 수집 모듈·CSV·인코딩·해시 최종화 구조를 유지하며, PC/DC의 OS 역할과 실제 애플리케이션/사용자 저장 위치에 맞춰 수집한다. 특정 공격 파일명·확장자·실행 파일 흔적이나 아직 발생하지 않은 공격 결과는 기본 요구로 사용하지 않는다.
