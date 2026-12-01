# DB FIS 실험 기록: `db-fis-20261201-02`

## 상태

실험 전 준비 폴더입니다. **02 실험은 아직 실행하지 않았고, 이 폴더에는 01의 결과물을 복사하지 않았습니다.** 실행 뒤 원본 자료와 계산 결과를 `evidence/` 및 보고서에 추가합니다.

## 예정 식별자와 범위

| 항목 | 예정 값 |
| --- | --- |
| k6 run ID / sample tag | `db-fis-20261201-02` |
| FIS Template | 01과 같은 `EXT2dSoWqYLPFCnL` 예정. 실행 직전 AWS 조회 결과를 저장해 확인 |
| FIS Experiment ID | 실행 후 기록 |
| FIS 장애 액션 | `aws:ec2:stop-instances`, 중지 후 10분 뒤 시작 |
| k6 부하 시간 | 20분 |
| k6 부하 | 총 1 RPS: 쓰기 0.6 RPS, 읽기 0.4 RPS |
| 최대 VU | 3 |
| cleanup tag | `120102` |

02는 FIS/DB 복구 동작을 자동화하지 않습니다. 원래 Primary는 read-only로 격리하고, 담당자가 DB 정합성·GTID를 확인하고 필요한 DB 수정을 마친 뒤 복제를 수동으로 재개하는 순서를 유지합니다. 설정을 확인하고 데이터 수집을 끝내기 전에 테스트 계좌를 지우지 않습니다.

부하 스크립트·Grafana 변경은 [PR #382](https://github.com/100-hours-a-week/KTB4-11th-Cloud/pull/382)로 main에 merge됐습니다. 실행 전에 최신 스크립트를 loadgen EC2에 반영하고 대시보드 배포 상태, 실제 FIS Template 및 stop condition을 다시 확인합니다. 이 폴더는 02 실험의 사전 기록과 결과 보관용으로 준비했습니다.

## 문서

- [01 실험 대비 개선점 및 미해결 항목](improvements.md)
- [증거 수집 목록](evidence/README.md)
- [부하 실행·RTO/RPO 해석 안내](../../loadtest/fis-probe/README.md)

## 기록 원칙

- 모든 시간은 원본 UTC timestamp와 KST를 함께 기록합니다.
- FIS action 시작·종료, DB writer 승격, Backend 요청 성공, 복제 수동 재개 시각을 각각 구분합니다.
- k6 원본 출력·FIS·CloudTrail·Prometheus·Loki·CloudWatch·DB GTID를 같은 run ID로 연결합니다.
- HTTP 실패/timeout은 곧바로 쓰기 손실로 계산하지 않습니다. Backend transaction audit와 승격된 DB의 실제 계좌를 대사한 뒤 손실 건수와 시간 RPO를 나눠 기록합니다.
