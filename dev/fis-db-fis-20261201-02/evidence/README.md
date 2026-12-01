# 02 evidence 수집 위치

실험 전 폴더 준비용 안내입니다. 아래 자료는 아직 수집되지 않았습니다.

```text
evidence/
  fis-experiment.json
  fis-template.json
  cloudtrail-primary-events.json
  k6/
    db-path-rto.js
    <run_id>.json
    <run_id>.api.jsonl
    SHA256SUMS
  monitoring/
    prometheus-range.json
    loki-range.json
    backend-http-audit.json
    backend-write-audit.json
    repman-cloudwatch-events.json
    proxysql-cloudwatch-events.json
  database/
    db-state-before-manual-replication.json
    gtid-comparison-before-manual-replication.json
    db-state-after-manual-replication.json
    replication-status-after-manual-replication.json
```

수집 시 k6 run ID, FIS Experiment ID, UTC/KST 시간 범위, DB `server_id`/`server_uuid`를 함께 기록합니다. DB snapshot은 이전 Primary의 replication thread를 재개하기 **전에** 먼저 저장합니다. 이후 담당자가 DB 상태를 확인·수정하고 복제를 수동 재개한 시각과 실행 명령, 결과를 별도 runbook 기록에 남깁니다. 민감한 토큰, JWT secret, broker key, DB password는 저장하지 않습니다.
