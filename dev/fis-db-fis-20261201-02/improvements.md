# 02 실험 개선점 — 01 결과 대비

이 문서는 01의 실제 관측값과 02에 반영할 변경을 구분합니다. 02의 변경은 현재 [PR #382](https://github.com/100-hours-a-week/KTB4-11th-Cloud/pull/382)에 구현돼 있지만, PR이 merge·loadgen에 반영되고 실험을 마치기 전까지는 **실측 개선 결과가 아닙니다.**

## 측정 결과 비교

| 영역 | 01에서 확인한 사실 | 02에서 개선할 점 |
| --- | --- | --- |
| 부하와 쓰기 관측 | 20분 동안 DB API 요청 600회(외부 API 기준 0.5 RPS), `GET /api/v1/users/me/accounts`만 실행. HTTP 200 592회, 503 2회, timeout 6회. 쓰기는 0회여서 RPO는 미측정. | k6 생성 부하를 총 1 RPS로 설정하고, 쓰기 0.6 RPS·읽기 0.4 RPS로 실제 쓰기 실패와 커밋을 관측. 목표는 쓰기 약 720회·읽기 약 480회이며 실제 완료량과 `dropped_iterations`를 보고. 최대 VU는 2에서 3으로 제한적으로 증가. |
| RPO 결론 | 실패한 쓰기 0회는 쓰기를 보내지 않았기 때문이므로 RPO 0의 근거가 아님. | 고유 write ID, 계좌명, 요청 ID를 k6와 Backend transaction audit에 기록하고, 장애 action 전에 확인된 커밋을 승격 DB의 계좌와 대사. 확인된 손실 건수와 시간 RPO, 불명확한 쓰기를 따로 보고. |
| 요청 상관관계 | k6 콘솔 JSONL이 0바이트. Backend 감사 로그 요청은 `testRunId=none`이어서 k6 요청과 Backend 로그를 1:1 연결하지 못함. | 요청에 `X-Flood-Test-Run`을 넣어 `testRunId`를 남기고, 쓰기에 `X-DB-Migration-Write-Id`를 넣어 `writeId`와 연결. 응답의 `X-Request-Id`도 k6 JSONL에 기록. 동일 Grafana 대시보드에 Backend ECS 로그 패널 추가. |
| 서비스 RTO | k6 샘플에서 마지막 실패 뒤 첫 성공까지 20.446초, 첫 성공 뒤 30초 연속 성공 확인까지 52.361초로 계산. 개별 Backend 요청 ID로 검증하지 못함. | FIS Primary 중지 action 시작부터 Backend ECS의 해당 run ID 정상 API 응답 완료 로그까지를 서비스 RTO로 계산. k6가 검증한 정상 응답의 request ID와 Backend `requestId`를 연결. DB writer 전환 시간과 연속 정상 구간은 별도로 기록. |
| 운영자/정합성 증거 | 복구 후 원래 Primary는 read-only였고 `autorejoin=false`가 관측됨. 재합류 전 GTID 비교와 후속 복제 확인은 있었지만, 복제 channel을 시작한 주체·정확한 시각은 보존 자료만으로 특정하지 못함. | 기존 Primary를 자동 재합류시키지 않음. 수동 작업에서 DB 상태 수정·GTID 대사 후 복제를 시작한 명령과 시각, 전후 GTID/replication status를 남겨 복구 순서를 재현 가능하게 기록. |
| 테스트 데이터 범위 | 쓰기 없음. | 첫 fixture 사용자 1명에게 run tag가 붙은 테스트 계좌만 생성. 기존 계좌는 변경하지 않으며, 결과·GTID 대사 후 cleanup helper의 대상 DB 검증과 dry-run을 거쳐 정리. 최대 약 720행이 남을 수 있음. |

## 01의 RTO 기준값

01의 k6 분석 파일 기준 시각은 다음과 같습니다.

- FIS 중지 action 시작: `2026-12-01T10:00:29.236Z`
- k6 마지막 실패: `2026-12-01T10:00:48.503Z`
- k6 첫 성공: `2026-12-01T10:00:49.682Z`
- 기존 방식으로 계산한 첫 성공 RTO: `20.446s`
- 30초 연속 성공 확인: action 시작 후 `52.361s`
- API 성공률: `592 / 600 = 98.67%`
- 쓰기 요청 수: `0`; RPO 측정 상태: `not_measured`

02의 Backend 로그 기반 RTO는 이 01 수치와 같은 방식으로 자동 비교하지 않습니다. 01의 값은 k6 probe 관측치로 남기고, 02는 Backend 로그에서 계산한 결과를 별도 항목으로 보고합니다.

## 02에서 그대로 유지할 사항

- Primary EC2 단일 노드 중지 가정과 10분 뒤 자동 시작 설정을 사용합니다. 실행 직전 Template 조회 결과를 evidence에 보존합니다.
- Repman의 `autorejoin=false`와 원래 Primary read-only 격리를 유지합니다. `fix/381-autojoin`에 새 코드를 중복 생성하지 않습니다. 설정은 이미 `main`에 있습니다.
- 원래 Primary의 복제 재개는 DB 정합성과 GTID를 확인하고 필요한 수정이 끝난 뒤 운영자가 수행합니다. 복제 재합류 자동화는 추가하지 않습니다.
- 장애 실패를 정상 성공률 threshold로 오인해 k6가 조기 종료되지 않도록 하고, FIS의 stop condition을 별도로 확인합니다.

## 02 전에 확인할 미해결 항목

1. [PR #382](https://github.com/100-hours-a-week/KTB4-11th-Cloud/pull/382)이 merge됐는지 확인하고, k6 스크립트와 Grafana 대시보드를 loadgen/monitoring 환경에 반영합니다.
2. 01 보고서의 실제 Template에는 Backend target 5xx CloudWatch alarm **하나**만 stop condition으로 확인됐습니다. 02 실행 전에 현재 Template의 stop condition을 다시 조회하고, 다른 DB/probe 안전장치가 추가돼 있는지 또는 별도 운영 판단이 필요한지 기록합니다. PR #382는 FIS Template 조건을 변경하지 않습니다.
3. 첫 fixture 사용자, cleanup tag `120102`, 토큰 broker, Backend 60/min 제한, 현재 DB/Backend 지표와 기존 트래픽을 확인합니다. 1 RPS는 k6 추가 부하이므로 당시 기존 약 0.93 RPS가 유지되면 Backend 합산은 약 1.93 RPS일 수 있습니다.
4. 대시보드·로그 수집이 실제로 `testRunId`와 write ID를 보이는지 확인합니다. 이 단계는 코드의 static check만으로 대체하지 않습니다.
5. 복제 수동 재개 전 원래 Primary의 GTID가 승격 Primary의 부분집합인지 확인하고, 정합성 문제 해결 전에는 `START REPLICA`하지 않습니다.

## 01 결과 원본 위치

비교는 기존 로컬 실험 기록의 `dev/fis-db-fis-20261201-01/report.md`, `improvements.md`, `evidence/k6-analysis.json`, `evidence/rpo-analysis.json`, `evidence/restoration-verification.md`를 바탕으로 했습니다. 이 파일들은 01 실험 디렉터리에 보관하며 02 폴더에 복제하지 않습니다.
