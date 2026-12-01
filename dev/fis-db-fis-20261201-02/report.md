# DB FIS 실험 결과 보고서 — `db-fis-20261201-02`

> 실험 전 양식입니다. 실행 후 원본 evidence로 채우고, 측정되지 않은 값은 숫자로 추정하지 않습니다.

## 실험 정보

| 항목 | 값 |
| --- | --- |
| FIS Experiment ID | 미실행 |
| FIS Template ID | `EXT2dSoWqYLPFCnL` 예정, 실행 직전 확인 필요 |
| k6 run ID | `db-fis-20261201-02` |
| cleanup tag | `120102` |
| 중지 대상 / DB 식별 | 실행 직전 기록 |
| Primary 중지 action 시작 / 종료 (UTC, KST) | 미실행 |
| k6 시작 / 종료 (UTC) | 미실행 |
| 실제 요청률 / VU / dropped iterations | 미실행 |

## RTO

- 기준: FIS Primary 중지 action 시작 시각 → 해당 `testRunId`의 첫 정상 DB API 응답에 대한 Backend ECS `http_response_audit` timestamp.
- 정상 응답은 k6에서 profile GET 응답 데이터 또는 account POST의 HTTP 201/account ID로 확인하고, 그 `request_id`를 Backend 로그의 `requestId`와 대조합니다.
- 최초 정상 응답 RTO: 미측정
- 30초 연속 정상 확인 시각/경과: 미측정
- DB writer 승격 시각(별도): 미측정
- ProxySQL writer 변경 시각(별도): 미측정

## RPO / 데이터 대사

- 20분 목표: write 0.6 RPS, read 0.4 RPS. 실제 k6/Backend 요청 수를 기입합니다.
- 확인된 writes (`HTTP 201`, `commit_confirmed`): 미측정
- 장애 action 전에 확인되고 승격 DB에서 발견된 writes: 미측정
- 확인된 손실 건수 / 시간 RPO: 미측정
- timeout·5xx 등 결과 불명 writes와 대사 방법: 미측정
- cleanup 전 DB 원본 보존 경로: 미수집

실패 요청 수만으로 데이터 손실을 계산하지 않습니다. k6 결과, Backend transaction audit, 승격된 writer의 run-tagged test accounts를 대조합니다.

## DB 장애·수동 복구

- Repman 장애 감지 / 승격 완료 시각: 미수집
- 장애 중 / 복구 후 writer 및 read-only 상태: 미수집
- 이전 Primary 재합류 전 `server_id`, `server_uuid`, GTID snapshot: 미수집
- DB 정합성 확인·수정 내용과 담당자 작업 시각: 미기록
- 복제 수동 재개 명령/시각 및 I/O·SQL·lag·GTID 결과: 미기록
- ProxySQL routing과 Semi-sync 런타임 상태: 미수집

수동 데이터 정합성 검사와 필요한 DB 수정이 복제 재개보다 먼저 수행됐는지 기록합니다. 자동 재합류나 자동 replication recovery로 표시하지 않습니다.

## 로그·리소스·결론

- Backend ECS 요청 및 transaction audit: `evidence/monitoring/`
- Prometheus/Loki/Repman/ProxySQL/CloudWatch: `evidence/monitoring/`
- k6 JSON, console JSONL, script/hash: `evidence/k6/`
- 결론 및 01 대비 측정 변화: 실험 후 작성
- 한계 / 미수집 자료: 실험 후 작성
- 테스트 데이터 cleanup dry-run 및 결과: 대사 완료 후 기록
