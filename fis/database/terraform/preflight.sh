#!/usr/bin/env bash
set -Eeuo pipefail

ROLE="{{ Role }}"
EXPECTED_SERVER_ID="{{ ExpectedServerId }}"
MYSQL_CONTAINER="{{ MySQLContainerName }}"
PRIMARY_PRIVATE_IP="{{ PrimaryPrivateIp }}"
REPMAN_API_URL="{{ RepmanApiUrl }}"
PROXYSQL_HOST="{{ ProxySQLHost }}"
AWS_REGION="{{ AwsRegion }}"

fail() {
  printf 'DB FIS preflight failed: %s\n' "$1" >&2
  exit 1
}

[[ "$ROLE" == "primary" || "$ROLE" == "replica" ]] || fail "unexpected role=$ROLE"
[[ -x "$(command -v docker || true)" ]] || fail "docker is unavailable"
docker inspect "$MYSQL_CONTAINER" >/dev/null 2>&1 || fail "MySQL container is missing: $MYSQL_CONTAINER"
[[ "$(docker inspect --format '{{.State.Running}}' "$MYSQL_CONTAINER")" == "true" ]] || fail "MySQL container is not running"

mysql_root() {
  docker exec -i "$MYSQL_CONTAINER" sh -c \
    'export MYSQL_PWD="$(cat /run/secrets/mysql_root_password)"; exec mysql --no-defaults --protocol=TCP --host=127.0.0.1 --user=root --connect-timeout=5 --batch --skip-column-names --raw "$@"' \
    sh "$@"
}

mysql_root_with_headers() {
  docker exec -i "$MYSQL_CONTAINER" sh -c \
    'export MYSQL_PWD="$(cat /run/secrets/mysql_root_password)"; exec mysql --no-defaults --protocol=TCP --host=127.0.0.1 --user=root --connect-timeout=5 --batch --raw "$@"' \
    sh "$@"
}

identity="$(mysql_root --execute="SELECT CONCAT_WS('|', @@server_id, @@global.read_only, @@global.super_read_only, @@global.gtid_mode, @@global.log_bin)")" || fail "cannot query local MySQL identity"
IFS='|' read -r server_id read_only super_read_only gtid_mode log_bin <<< "$identity"
[[ "$server_id" == "$EXPECTED_SERVER_ID" ]] || fail "server_id=$server_id expected=$EXPECTED_SERVER_ID"
[[ "$gtid_mode" == "ON" && "$log_bin" == "1" ]] || fail "GTID or binary logging is not enabled"

status_value() {
  local name="$1"
  mysql_root --execute="SHOW GLOBAL STATUS LIKE '$name'" | awk -F '\t' 'NR == 1 { print $2 }'
}

if [[ "$ROLE" == "primary" ]]; then
  [[ "$read_only" == "0" && "$super_read_only" == "0" ]] || fail "the fixed Primary target is not writable"

  source_config="$(mysql_root --execute="SELECT CONCAT_WS('|', @@global.rpl_semi_sync_source_enabled, @@global.rpl_semi_sync_source_timeout, @@global.rpl_semi_sync_source_wait_for_replica_count, @@global.rpl_semi_sync_source_wait_point)")" || fail "cannot query Primary Semi-sync configuration"
  [[ "$source_config" == "1|10000|1|AFTER_SYNC" ]] || fail "Primary Semi-sync configuration differs from the expected baseline"
  [[ "$(status_value Rpl_semi_sync_source_status)" == "ON" ]] || fail "Primary Semi-sync source status is not ON"
  [[ "$(status_value Rpl_semi_sync_source_clients)" == "1" ]] || fail "Primary does not see one Semi-sync replica client"

  export ROLE EXPECTED_SERVER_ID MYSQL_CONTAINER PRIMARY_PRIVATE_IP REPMAN_API_URL PROXYSQL_HOST AWS_REGION
  python3 - <<'PY'
import datetime
import hashlib
import hmac
import json
import os
import ssl
import subprocess
import urllib.request


def get_url(url, method="GET", headers=None, data=None, timeout=8, context=None):
    request = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    with urllib.request.urlopen(request, timeout=timeout, context=context) as response:
        return response.read()


def instance_role_credentials():
    token = get_url(
        "http://169.254.169.254/latest/api/token",
        method="PUT",
        headers={"X-aws-ec2-metadata-token-ttl-seconds": "21600"},
        timeout=3,
    ).decode()
    metadata_headers = {"X-aws-ec2-metadata-token": token}
    role_name = get_url(
        "http://169.254.169.254/latest/meta-data/iam/security-credentials/",
        headers=metadata_headers,
        timeout=3,
    ).decode().strip()
    credential_document = json.loads(get_url(
        "http://169.254.169.254/latest/meta-data/iam/security-credentials/" + role_name,
        headers=metadata_headers,
        timeout=3,
    ))
    return credential_document


def signing_key(secret, date_stamp, region, service):
    key_date = hmac.new(("AWS4" + secret).encode(), date_stamp.encode(), hashlib.sha256).digest()
    key_region = hmac.new(key_date, region.encode(), hashlib.sha256).digest()
    key_service = hmac.new(key_region, service.encode(), hashlib.sha256).digest()
    return hmac.new(key_service, b"aws4_request", hashlib.sha256).digest()


def get_secure_parameter(name):
    credentials = instance_role_credentials()
    now = datetime.datetime.now(datetime.timezone.utc)
    amz_date = now.strftime("%Y%m%dT%H%M%SZ")
    date_stamp = now.strftime("%Y%m%d")
    region = os.environ["AWS_REGION"]
    host = "ssm." + region + ".amazonaws.com"
    target = "AmazonSSM.GetParameter"
    body = json.dumps({"Name": name, "WithDecryption": True}, separators=(",", ":")).encode()
    headers = {
        "content-type": "application/x-amz-json-1.1",
        "host": host,
        "x-amz-date": amz_date,
        "x-amz-security-token": credentials["Token"],
        "x-amz-target": target,
    }
    canonical_headers = "".join(key + ":" + headers[key].strip() + "\n" for key in sorted(headers))
    signed_headers = ";".join(sorted(headers))
    payload_hash = hashlib.sha256(body).hexdigest()
    canonical_request = "\n".join([
        "POST",
        "/",
        "",
        canonical_headers,
        signed_headers,
        payload_hash,
    ])
    scope = date_stamp + "/" + region + "/ssm/aws4_request"
    string_to_sign = "\n".join([
        "AWS4-HMAC-SHA256",
        amz_date,
        scope,
        hashlib.sha256(canonical_request.encode()).hexdigest(),
    ])
    signature = hmac.new(
        signing_key(credentials["SecretAccessKey"], date_stamp, region, "ssm"),
        string_to_sign.encode(),
        hashlib.sha256,
    ).hexdigest()
    headers["Authorization"] = (
        "AWS4-HMAC-SHA256 Credential=" + credentials["AccessKeyId"] + "/" + scope
        + ", SignedHeaders=" + signed_headers + ", Signature=" + signature
    )
    response = json.loads(get_url("https://" + host + "/", method="POST", headers=headers, data=body, timeout=8))
    return response["Parameter"]["Value"]


def repman_login(api_password):
    context = ssl._create_unverified_context()
    url = os.environ["REPMAN_API_URL"] + "/api/login"
    body = json.dumps({"username": "admin", "password": api_password}).encode()
    headers = {
        "Accept": "application/json",
        "Content-Type": "application/json",
    }
    login = json.loads(get_url(
        url, method="POST", headers=headers, data=body, timeout=8, context=context
    ))
    token = login.get("token")
    if not isinstance(token, str) or not token:
        raise SystemExit("Repman login did not return a token")
    return token


def repman_get(path, api_token):
    headers = {
        "Accept": "application/json",
        "Authorization": "Bearer " + api_token,
    }
    context = ssl._create_unverified_context()
    url = os.environ["REPMAN_API_URL"] + "/api/" + path.lstrip("/")
    return json.loads(get_url(url, headers=headers, timeout=8, context=context))


api_password = get_secure_parameter("/stockspoon/v2/prod/repman/API_PASSWORD")
api_status = json.loads(get_url(
    os.environ["REPMAN_API_URL"] + "/api/status",
    timeout=8,
    context=ssl._create_unverified_context(),
))
if api_status.get("alive") != "running":
    raise SystemExit("Repman API is not running")

api_token = repman_login(api_password)
master = repman_get("clusters/stockspoon/topology/master", api_token)
master_ip = master.get("ip") or master.get("host")
if isinstance(master_ip, str) and ":" in master_ip:
    master_ip = master_ip.rsplit(":", 1)[0]
if master_ip != os.environ["PRIMARY_PRIVATE_IP"]:
    raise SystemExit("Repman does not identify the fixed Primary EC2 as the current master")

alerts = repman_get("clusters/stockspoon/topology/alerts", api_token)
if not isinstance(alerts, dict) or not isinstance(alerts.get("errors"), list):
    raise SystemExit("Repman returned an unexpected alerts response")
errors = alerts["errors"]
if errors:
    error_ids = [
        str(item.get("number", "unknown")) if isinstance(item, dict) else "unknown"
        for item in errors
    ]
    raise SystemExit("Repman has active errors: " + ", ".join(error_ids))

app_user = get_secure_parameter("/stockspoon/v2/prod/backend/MYSQL_USER")
app_password = get_secure_parameter("/stockspoon/v2/prod/backend/MYSQL_PASSWORD")
mysql_command = [
    "docker", "exec", "-i", os.environ["MYSQL_CONTAINER"], "sh", "-c",
    'IFS= read -r MYSQL_USER || exit 21; IFS= read -r MYSQL_PWD || exit 22; '
    'export MYSQL_PWD; exec mysql --no-defaults --protocol=TCP --connect-timeout=5 '
    '--host="$1" --port=6033 --user="$MYSQL_USER" --batch --skip-column-names --raw '
    '--execute="START TRANSACTION; SELECT CONCAT_WS(\'|\', @@server_id, @@read_only); ROLLBACK"',
    "sh", os.environ["PROXYSQL_HOST"],
]
proxy_result = subprocess.run(
    mysql_command,
    input=(app_user + "\n" + app_password + "\n").encode(),
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    timeout=12,
    check=False,
)
if proxy_result.returncode != 0:
    raise SystemExit("ProxySQL writer-route query failed")
rows = [line.strip() for line in proxy_result.stdout.decode().splitlines() if "|" in line]
if rows != [os.environ["EXPECTED_SERVER_ID"] + "|0"]:
    raise SystemExit("ProxySQL transaction did not reach the expected writable Primary")

print("Primary, Repman topology, and ProxySQL writer-route preflight passed")
PY

elif [[ "$ROLE" == "replica" ]]; then
  [[ "$read_only" == "1" && "$super_read_only" == "1" ]] || fail "Replica is not protected by read_only and super_read_only"

  replica_config="$(mysql_root --execute="SELECT CONCAT_WS('|', @@global.rpl_semi_sync_replica_enabled)")" || fail "cannot query Replica Semi-sync configuration"
  [[ "$replica_config" == "1" ]] || fail "Replica Semi-sync is not enabled"
  [[ "$(status_value Rpl_semi_sync_replica_status)" == "ON" ]] || fail "Replica Semi-sync status is not ON"

  receiver="$(mysql_root --execute="SELECT COALESCE(MAX(SERVICE_STATE), '') FROM performance_schema.replication_connection_status WHERE CHANNEL_NAME = ''")" || fail "cannot query Replica I/O thread"
  applier="$(mysql_root --execute="SELECT COALESCE(MAX(SERVICE_STATE), '') FROM performance_schema.replication_applier_status WHERE CHANNEL_NAME = ''")" || fail "cannot query Replica SQL thread"
  [[ "$receiver" == "ON" && "$applier" == "ON" ]] || fail "Replica I/O or SQL thread is not ON"

  replica_status="$(mysql_root_with_headers --execute='SHOW REPLICA STATUS')" || fail "cannot query SHOW REPLICA STATUS"
  seconds_behind="$(awk -F '\t' 'NR == 1 { for (i = 1; i <= NF; i++) if ($i == "Seconds_Behind_Source") column = i } NR == 2 && column { print $column }' <<< "$replica_status")"
  [[ "$seconds_behind" == "0" ]] || fail "Replica Seconds_Behind_Source is not 0 (value=${seconds_behind:-missing})"
  printf 'DB FIS preflight passed: Replica server_id=%s, I/O and SQL threads ON, lag 0, Semi-sync ON\n' "$server_id"
fi
