# DB Primary EC2 FIS 실험

Terraform root은 [`terraform/`](terraform/)입니다. `app-server` state의 고정된 Primary EC2 한 대를 대상으로 수동 실행하는 AWS FIS 템플릿을 만듭니다. Terraform apply는 템플릿을 만들 뿐 실험을 시작하지 않습니다.

## 실험 순서

1. `AssertServiceAlarmsHealthy`가 Backend 5xx 비율 알람 `stockspoon-v2-prod-backend-target-5xx-rate`가 `OK`인지 확인합니다.
2. `CheckPrimaryRepmanAndProxySQL`이 Primary에서 SSM 사전 확인을 실행합니다. MySQL `server_id=104`가 쓰기 가능한지, Semi-sync source가 설정값 `10,000ms / replica 1대 / AFTER_SYNC`로 동작하는지, Repman이 이 EC2를 현재 master로 보고 오류 알람이 없는지, ProxySQL 쓰기 경로가 쓰기 가능한 `server_id=104`에 연결되는지 확인합니다. Repman API는 로그인 JWT로 호출하며, 백업 미설정 같은 경고는 단일 노드 failover 사전 점검을 막지 않습니다.
3. `CheckReplicaHealthy`가 Replica의 `server_id=105`, `read_only=1`, `super_read_only=1`, I/O·SQL 복제 thread, Semi-sync replica 상태 `ON`, `Seconds_Behind_Source=0`을 확인합니다.
4. 세 사전 확인이 모두 성공한 뒤 `StopPrimaryForTenMinutes`가 실행됩니다. `aws:ec2:stop-instances`와 `startInstancesAfterDuration=PT10M`을 사용합니다. `skipOsShutdown`은 지정하지 않아 EC2 기본 OS 종료 절차를 따릅니다.
5. `RecordTenMinuteFaultWindow`는 정지 action과 병렬로 10분간 실행되어 FIS 타임라인에 주입 구간 시작·종료 시각을 남깁니다. FIS와 EC2 이벤트는 인프라 타이밍 근거이며, 사용자 경로 복구 시점은 k6 probe로 측정합니다.

FIS 중단 조건에는 Backend 5xx 비율 알람 `stockspoon-v2-prod-backend-target-5xx-rate`만 설정되어 있습니다. 실험 도중 이 알람이 `ALARM`이 되면 FIS 실험을 중단합니다. `stockspoon-v2-prod-backend-no-healthy-targets` CloudWatch 알람은 모니터링에는 남아 있지만 FIS의 사전 확인 및 중단 조건에서는 제외했습니다. SSM 사전 확인에 실패하면 의존 관계에 따라 Primary 정지 action은 실행되지 않습니다.

FIS는 `StartExperiment` 요청으로 실험 실행 기록을 먼저 만듭니다. 따라서 사전 확인은 실행 기록 생성 자체를 막지는 못하지만, 조건을 통과하지 못한 경우 장애 주입 action이 시작되지 않게 합니다.

## 적용 순서

사전 확인은 Primary 인스턴스 역할로 Parameter Store의 Repman API 암호와 Backend DB 계정을 조회합니다. 또한 Primary에서 Repman API와 ProxySQL에 제한된 보안 그룹 경로로 접속합니다.

1. `app-server`를 적용해 Primary 역할에 사전 확인용 Parameter Store 읽기 권한을 추가합니다.
2. `ecs`를 적용해 DB Primary가 Repman API `10005`번 포트와 ProxySQL client `6033`번 포트로 접속하도록 합니다.
3. 이 root에서 Terraform 초기화 및 적용을 실행해 SSM 문서, FIS 역할, 로그 그룹, 실험 템플릿을 생성합니다.
4. FIS를 수동 시작하기 전에 k6 probe를 시작하고 서비스 기준 상태를 확인합니다. 사전 확인이 실패하면 Systems Manager Run Command 출력을 확인하고 원인을 해결한 뒤 다시 실행합니다.

이 실험에는 백업 action이 없습니다. 백업 복원 시험이 아니라 EC2 정지·재시작 및 DB 자동 복구 경로를 확인합니다. 첫 운영 실행 전에 최근 백업의 복구 가능성과 대응 담당자의 대기 상태를 확인합니다.

Repman은 Replica 승격을 자동으로 수행하지만, 이전 Primary의 crash recovery 재합류(`autorejoin`)는 자동화하지 않습니다. 이전 Primary는 데이터와 GTID를 점검한 뒤 운영자가 새 Primary에 수동으로 복제 재연결합니다.

## RTO·RPO 측정 근거

- **서비스 RTO:** DB를 사용하는 k6 요청이 처음 실패한 시각부터 합의된 연속 성공 조건이 충족되는 시각까지 계산합니다. 10분은 장애 주입 시간이며 RTO 목표값이 아닙니다.
- **RPO:** 애플리케이션이 성공 응답한 고유 쓰기 마커를 DB 외부에 기록하고, 복구 후 DB에 남은 마커와 대조합니다. Semi-sync 설정과 GTID 위치는 보조 진단 자료이며 성공 응답된 쓰기 비교를 대체하지 않습니다.
- **호스트 복구:** FIS action 시작·종료 로그와 EC2 상태 변경 이력으로 stop/start 시각을 기록합니다. EC2가 `running`이라고 해서 MySQL, Repman, ProxySQL 또는 사용자 요청 경로까지 복구됐다고 판단할 수는 없습니다.

기존 [`OBSERVABILITY.md`](OBSERVABILITY.md)에 DB 대시보드, 이벤트 타임라인, k6 probe 설명이 있습니다. 문서의 읽기 probe만으로는 RPO를 측정할 수 없으며, 응답 성공한 쓰기의 외부 마커가 필요합니다.

## 범위와 한계

- 대상은 Terraform state의 `db_migration_host` EC2로 고정됩니다. 사전 확인은 이 인스턴스가 여전히 `server_id=104`이며 Repman의 현재 master인지 검사합니다. 이전 failover로 역할이 바뀌었다면 이전 Primary를 정지하지 않고 사전 확인이 실패합니다.
- Replica EC2는 상태만 확인하며 정지하지 않습니다.
- EC2 기본 graceful shutdown 절차로 정지한 뒤 10분 후 재시작합니다. 갑작스러운 전원 차단이나 커널 장애를 재현하지는 않습니다. 이 실험은 단일 노드 정지·재시작 상황에서 설정된 EC2 및 DB failover 경로를 확인합니다.
- Primary 정지 중 Repman이 Replica를 승격할 때 애플리케이션 쓰기가 중단될 수 있습니다. ProxySQL, Backend, 네트워크 또는 Availability Zone 장애는 주입하지 않습니다.
- 템플릿과 관련 Terraform 변경은 아직 AWS에 적용하거나 실행하지 않았습니다.

## 참고 자료

- [AWS FIS action 참조: EC2 정지, SSM 명령, CloudWatch 알람 확인](https://docs.aws.amazon.com/fis/latest/userguide/fis-actions-reference.html)
- [AWS FIS에서 Systems Manager 문서 사용](https://docs.aws.amazon.com/fis/latest/userguide/actions-ssm-agent.html)
- [AWS FIS 중단 조건](https://docs.aws.amazon.com/fis/latest/userguide/stop-conditions.html)
- [AWS FIS 실험 로그](https://docs.aws.amazon.com/fis/latest/userguide/monitoring-logging.html)
- [Amazon EC2 정지 및 재시작: 기본 OS 종료 절차](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/Stop_Start.html)
- [Signal18 Replication Manager API](https://docs.signal18.io/usage/api/latest)
- [Signal18 토폴로지 및 문제 해결 API](https://docs.signal18.io/architecture/troubleshooting)
