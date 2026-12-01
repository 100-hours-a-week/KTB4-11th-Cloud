# DB FIS 읽기·쓰기 부하와 복구 관측

이 시나리오는 DB 의존 계좌 API를 통해 단일 DB 노드 장애 중 고객 요청 복구와 확인된 쓰기 보존 여부를 관측한다. FIS를 시작하거나 DB 상태를 변경하지 않는다. FIS는 별도로 시작한다.

## 부하 프로필

| 항목 | 설정 | 20분 목표량 |
| --- | ---: | ---: |
| 전체 요청률 | 1 RPS | 약 1,200건 |
| 쓰기 | 0.6 RPS, `POST /api/v1/users/me/accounts` | 약 720건 |
| 읽기 | 0.4 RPS, `GET /api/v1/users/me` | 약 480건 |
| 최대 VU | 3 | 읽기 1 + 쓰기 2 |
| 계좌 쓰기 사용자 | 첫 번째 토큰 브로커 fixture 사용자 1명 | 기존 fixture 계좌는 수정하지 않음 |

두 시나리오는 각각 10초당 읽기 4건, 쓰기 6건의 constant-arrival-rate로 동작한다. 요청 전송 시각이 겹칠 수 있으므로 1 RPS는 10초 구간 평균 목표다. 기본 외부 요청 timeout은 기존 probe와 같은 3초다. setup 단계의 CSRF·계좌 사전 확인 요청과 localhost 토큰 브로커 요청은 외부 API의 목표 RPS에 포함하지 않는다.

쓰기 비율을 올린 만큼 20분 동안 최대 약 720개의 테스트 계좌가 생성된다. 모든 계좌명은 지정한 cleanup tag로 시작하는 `A<cleanup_tag>...` 형식이고, 첫 fixture 사용자에게만 만들어진다. 실행별 cleanup tag를 재사용하지 않는다. 실행이 중단되거나 응답을 받지 못한 쓰기도 같은 이름 접두사로 DB에서 대사할 수 있다. 매 부하 읽기는 고정 크기의 사용자 프로필 endpoint를 사용하므로 생성한 계좌 수에 따라 계좌 목록 조회 비용이 계속 커지지 않는다.

2026-12-01 확인 기준으로 DB 메모리 사용률은 최근 30분 최대 약 43%, Backend ECS 메모리는 평균 약 54%, 기존 Backend 트래픽은 약 0.93 RPS였다. 이전 20분 FIS k6 실행은 0.5 RPS의 GET 전용이었으며 쓰기 안전성 근거로 쓰지 않는다. 별도 11월 25일 혼합 부하에서는 약 0.77 write RPS가 관측됐지만, 다른 실행 시점·데이터·DB 상태 결과라 현재 용량 보장을 뜻하지 않는다. 1 RPS는 **k6가 추가로 생성하는 목표 부하**다. 기존 0.93 RPS가 유지되면 Backend 합산 트래픽은 약 1.93 RPS가 될 수 있으며, 실제 총량은 실행 중 Prometheus로 확인한다. 첫 실행은 ECS/DB 메모리·CPU, MySQL 지연, Hikari 대기, ProxySQL 연결 실패를 보면서 진행한다. 30 RPS로 환산하거나 안전하다고 단정하지 않는다.

## 사전 조건

1. Primary/승격 후 writer가 하나뿐이고, Replica 복제 상태가 정상인지 읽기 전용 모니터링으로 확인한다.
2. 부하 생성 EC2에서 기존 토큰 브로커가 `127.0.0.1:18787`을 listen하는지 확인한다. 이미 실행 중이면 두 번째 브로커를 시작하지 않는다. 브로커가 없다면 이전 FIS 지침의 `token-broker.py`를 fixture 사용자 100명, 수명 900초, 교체 주기 600초로 시작한다. k6는 목록의 **첫 사용자 1명**만 사용하고 요청마다 브로커에서 최신 JWT를 받아 20분 수명 문제를 피한다.
3. 브로커 출력 파일과 키 파일은 각각 `/home/ubuntu/.config/stockspoon-k6/k6-users.json`, `/home/ubuntu/.config/stockspoon-k6/db-fis-broker-key.json`이며 권한은 `0600`이어야 한다. JWT·브로커 키는 출력·공유·커밋하지 않는다.
4. 브랜치의 `loadtest/fis-probe/db-path-rto.js`를 부하 EC2의 `/home/ubuntu/loadtest/fis-probe/db-path-rto.js`에 반영하고 `k6`가 설치되어 있는지 확인한다.
5. `DB_FIS_RUN_ID`는 Backend 로그용 고유 ID, `DB_FIS_CLEANUP_TAG`는 1–6자리 소문자 영숫자 cleanup ID로 정한다. 이 두 값은 다음 실행에서 재사용하지 않는다.

스크립트는 다음 경우 쓰기 부하를 시작하지 않는다: HTTPS가 아닌 API 주소, run ID/cleanup tag 누락, 브로커 키·사용자 파일 없음, 브로커 JWT가 fixture 사용자와 불일치, CSRF 준비 실패, 첫 fixture 사용자의 DB 계좌 조회 실패, `DB_FIS_CONFIRM_WRITES=YES` 누락.

## k6 실행

예시는 다음 실행에 쓸 새 ID를 보여준다. 실행할 때마다 둘 다 바꾼다. 20분과 1 RPS(쓰기 60%·읽기 40%)는 스크립트에 고정되어 있다.

```bash
RUN_ID=db-fis-20261201-02
CLEANUP_TAG=120102
RESULT_DIR=/home/ubuntu/loadtest-results

sudo -u ubuntu env \
  API_BASE_URL=https://stock-spoon.com \
  DB_FIS_RUN_ID="$RUN_ID" \
  DB_FIS_CLEANUP_TAG="$CLEANUP_TAG" \
  DB_FIS_CONFIRM_WRITES=YES \
  DB_FIS_TOKEN_BROKER_URL=http://127.0.0.1:18787 \
  DB_FIS_TOKEN_BROKER_KEY_FILE=/home/ubuntu/.config/stockspoon-k6/db-fis-broker-key.json \
  DB_FIS_TOKEN_USERS_FILE=/home/ubuntu/.config/stockspoon-k6/k6-users.json \
  k6 run \
    --tag "run_id=$RUN_ID" \
    --log-format raw \
    --console-output "$RESULT_DIR/$RUN_ID.api.jsonl" \
    --out "json=$RESULT_DIR/$RUN_ID.json" \
    /home/ubuntu/loadtest/fis-probe/db-path-rto.js
```

`tmux`에서 돌릴 때는 실행 전에 `unset TMUX`를 하고, 이미 세션이 있는지 `tmux ls`로 확인한 뒤 고유한 세션 이름을 사용한다. k6가 시작된 뒤 FIS를 별도 명령으로 시작한다. FIS action 시작·종료 시각과 `RUN_ID`를 함께 기록한다. 장애 중 API 실패는 예상 관측이므로 전체 요청 실패율 threshold로 k6 자체를 중단하지 않는다. FIS template의 안전 중단 조건과 운영자 모니터링을 사용한다.

20분 실험 결과에서는 실제 `iterations`, `dropped_iterations`, 읽기·쓰기 성공/실패 카운터를 확인한다. 목표는 읽기 약 480건, 쓰기 약 720건이다. scenario 종료 후 graceful stop으로 k6 프로세스는 약 20분 10초 실행될 수 있다. 실제 완료량이 다르면 그 수를 기준으로 분석한다.

## Backend 로그와 RTO 측정

ECS Alloy는 이미 `stockspoon-v2-prod-cluster`의 Backend Task 로그를 Loki로 수집한다. 이 변경은 DB FIS Grafana 대시보드에 Backend API/쓰기 로그 패널을 추가하며 Backend 런타임 코드는 수정하지 않는다.

- 모든 시험 API 요청은 `X-Flood-Test-Run: <DB_FIS_RUN_ID>`를 보내며, ECS `http_response_audit`의 `testRunId` 필드에 기록된다.
- 쓰기 요청은 `X-DB-Migration-Write-Id`를 보내며, Backend의 `db_migration_write_transaction` 로그 `writeId`와 연결된다. k6 응답 JSONL에는 write ID, 응답의 `X-Request-Id`, 계좌명, 상태, 시각이 들어간다.
- Grafana DB FIS 대시보드의 **Backend ECS · DB FIS API 및 쓰기 커밋 로그** 패널에서 `testRunId=<DB_FIS_RUN_ID>`를 검색한다. API 감사 로그의 시간은 Backend에서 요청 처리가 끝난 시각이다.

고객 관점 RTO는 다음으로 계산한다.

```text
Backend 서비스 RTO = 해당 FIS Primary 중단 action 시작 시각부터
                      해당 testRunId의 첫 정상 DB API 응답 완료 로그 시각까지
```

정상 요청은 k6에서 `GET /api/v1/users/me`의 2xx 응답과 유효한 프로필 데이터 또는 `POST /api/v1/users/me/accounts`의 201 및 account ID를 확인한 요청이다. setup 단계에서 실행된 사전 계좌 확인 성공은 RTO에서 제외한다. FIS action 시작 이후 k6가 확인한 정상 요청의 `request_id`를 Backend ECS 로그의 `requestId`와 대조하고, 그 로그 timestamp를 종료 시각으로 쓴다. 첫 성공을 RTO 관측값으로 남기고, 이후 연속 성공 구간을 별도 지속성 지표로 남긴다. DB의 writer 전환 시각, ProxySQL 라우팅 변경 시각은 DB 경로의 복구 관측값으로 따로 기록하며 서비스 RTO를 대신하지 않는다.

## 쓰기 대사와 RPO 해석

`db_fis_write_result`는 각 계좌 생성 시도와 HTTP 응답을 기록한다. **201 응답은 클라이언트 확인 쓰기**, Backend 트랜잭션 로그 `outcome=commit_confirmed`는 서버 측 커밋 증거다. 장애 복구 뒤 승격된 writer에서 해당 사용자의 `A<cleanup_tag>%` 계좌가 실제 조회되는지 대조한다.

- k6 201 + Backend `commit_confirmed` + 복구 DB 계좌 존재: 확인된 쓰기가 보존됨.
- 201 미수신/timeout/5xx: 쓰기 실패로 단정할 수 없다. k6 write ID와 Backend 트랜잭션 로그, 계좌명 접두사로 커밋 여부를 대사한다.
- 장애 action 시작 전에 완료된 `commit_confirmed` 쓰기 중 복구 DB에 없는 건수는 확인된 손실 건수에 포함한다. 시간 RPO는 action 시작 시각에서 복구 DB에 보존된 최신 장애 전 확인 커밋 시각을 뺀 값으로 계산한다.

쓰기 요청 실패 개수만으로 RPO를 계산하지 않는다. RPO 시간 목표, 확인된 손실 데이터 건수, 결과가 불명확한 쓰기 건수를 분리해 보고한다. HTTP 201, 트랜잭션 로그, 복구된 DB 상태가 모두 확보되어야 데이터 보존 결론을 낼 수 있다.

## 테스트 계좌 정리

실행이 끝나고 k6가 멈춘 뒤 `DBMIG_CLEANUP` 로그를 보존한다. 로그에는 1개의 `identity`와 각 확인된 생성 계좌의 `account` 이벤트가 있고, 누락·불명확한 응답으로 k6 이벤트가 없는 계좌도 DB의 `A<cleanup_tag>%` 접두사로 찾을 수 있다.

삭제는 실험 결과·GTID/DB 복구 대사를 보존한 뒤에만 수행한다. 기존 Backend `cleanup_db_migration_test.py`는 DB 서버 ID와 UUID를 고정 확인한다. 현재 승격된 writer의 식별 정보가 도구의 허용 대상과 일치하는지 먼저 검토한다. 불일치하면 도구가 안전하게 거부하므로, 식별 검증을 우회하거나 곧바로 SQL DELETE를 실행하지 않는다. 반드시 dry-run 미리보기에서 대상 사용자·계좌·서버 ID를 검토하고, 승인된 경우에만 helper의 확인 인자를 사용한다.

## 한계

- 1 RPS 혼합 부하에서 현재 리소스 상태를 관찰하는 실험이지, 최대 처리량이나 30 RPS 용량 시험이 아니다.
- 이 시나리오는 계좌 생성 API만 쓰므로 주문·체결·관심종목·모든 DB 테이블의 정합성을 대표하지 않는다.
- RPO를 위해 Backend 응답·트랜잭션 로그와 복구 writer의 계좌 데이터를 대사해야 한다. k6 결과만으로 영속성을 증명하지 않는다.
- Loki ECS 로그 수집 지연이 있으므로 실험 중의 RTO는 원본 로그 timestamp와 k6 JSONL timestamp를 함께 보존한 뒤 계산한다.
- 20분 60% 쓰기는 최대 약 720개의 계좌 행을 만들 수 있으므로, 사후 정리 전까지 테스트 데이터가 남는다. 요청이 지연되어 VU 3개가 모두 사용 중이면 k6가 arrival을 drop할 수 있다. `dropped_iterations`가 0이 아니면 실제 전송 RPS가 목표보다 낮을 수 있으므로 보고서에 함께 남기고 RTO 관측 간격도 실제 Backend 요청 간격 기준으로 해석한다.
