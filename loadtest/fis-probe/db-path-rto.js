import http from "k6/http";
import encoding from "k6/encoding";
import { check } from "k6";
import { Counter, Trend } from "k6/metrics";

const apiBaseUrl = (__ENV.API_BASE_URL || "https://stock-spoon.com").replace(/\/+$/, "");
const tokenBrokerUrl = (__ENV.DB_FIS_TOKEN_BROKER_URL || "http://127.0.0.1:18787").replace(/\/+$/, "");
const tokenBrokerKeyFile = __ENV.DB_FIS_TOKEN_BROKER_KEY_FILE;
const tokenUsersFile = __ENV.DB_FIS_TOKEN_USERS_FILE;
const runId = __ENV.DB_FIS_RUN_ID || "";
const cleanupTag = (__ENV.DB_FIS_CLEANUP_TAG || "").toLowerCase();
const writeConfirmation = __ENV.DB_FIS_CONFIRM_WRITES || "";
const timeout = __ENV.REQUEST_TIMEOUT || "3s";

if (!/^https:\/\//.test(apiBaseUrl)) {
  throw new Error("API_BASE_URL must use HTTPS.");
}
if (!/^[A-Za-z0-9][A-Za-z0-9._:+-]{0,59}$/.test(runId)) {
  throw new Error("Set DB_FIS_RUN_ID to a unique 1-60 character log-safe value.");
}
if (!/^[a-z0-9]{1,6}$/.test(cleanupTag)) {
  throw new Error("Set DB_FIS_CLEANUP_TAG to a unique 1-6 character lowercase alphanumeric value.");
}
if (writeConfirmation !== "YES") {
  throw new Error("Account creation is enabled only when DB_FIS_CONFIRM_WRITES=YES.");
}
if (!tokenBrokerKeyFile || !tokenUsersFile) {
  throw new Error("Set DB_FIS_TOKEN_BROKER_KEY_FILE and DB_FIS_TOKEN_USERS_FILE.");
}

const brokerKey = String(JSON.parse(open(tokenBrokerKeyFile)).key || "");
const tokenUsers = JSON.parse(open(tokenUsersFile));
if (!brokerKey || !Array.isArray(tokenUsers) || tokenUsers.length < 1) {
  throw new Error("Token broker key or token user batch is empty/invalid.");
}

// Use one reserved fixture user for all iterations so the cleanup scope is narrow.
const testUserId = Number(tokenUsers[0] && tokenUsers[0].user_id);
if (!Number.isInteger(testUserId) || testUserId < 1) {
  throw new Error("The first token batch record must contain a positive numeric user_id.");
}

const apiReadSuccess = new Counter("db_fis_read_success_total");
const apiReadFailure = new Counter("db_fis_read_failure_total");
const apiWriteSuccess = new Counter("db_fis_write_acknowledged_total");
const apiWriteFailure = new Counter("db_fis_write_failure_total");
const readLatency = new Trend("db_fis_read_duration_ms", true);
const writeLatency = new Trend("db_fis_write_duration_ms", true);

export const options = {
  scenarios: {
    db_path_read: {
      executor: "constant-arrival-rate",
      exec: "readUserProfile",
      rate: 4,
      timeUnit: "10s",
      duration: "20m",
      startTime: "0s",
      preAllocatedVUs: 1,
      maxVUs: 1,
      gracefulStop: "10s",
    },
    db_path_write: {
      executor: "constant-arrival-rate",
      exec: "createMarkedAccount",
      rate: 6,
      timeUnit: "10s",
      duration: "20m",
      startTime: "500ms",
      preAllocatedVUs: 2,
      maxVUs: 2,
      gracefulStop: "10s",
    },
  },
  maxRedirects: 0,
  summaryTrendStats: ["avg", "min", "med", "p(95)", "p(99)", "max"],
};

function event(name, fields) {
  console.log(JSON.stringify({
    schema_version: 1,
    event: name,
    run_id: runId,
    ...fields,
  }));
}

function requestId(response) {
  if (!response || !response.headers) return "missing";
  for (const key of Object.keys(response.headers)) {
    if (key.toLowerCase() === "x-request-id") return String(response.headers[key]);
  }
  return "missing";
}

function tokenForTestUser() {
  const response = http.get(`${tokenBrokerUrl}/token?user_id=${testUserId}`, {
    headers: { "X-Token-Broker-Key": brokerKey },
    timeout: "2s",
    tags: { name: "GET local FIS token broker", probe: "db-path-rto-token" },
  });
  if (response.status !== 200) return "";

  let token = "";
  try {
    token = String(response.json("access_token") || "");
    const parts = token.split(".");
    if (parts.length !== 3) return "";
    const claims = JSON.parse(encoding.b64decode(parts[1], "rawurl", "s"));
    if (String(claims.sub) !== String(testUserId) || claims.type !== "access"
        || claims.actor !== "USER" || claims.k6_test !== true) return "";
  } catch (_) {
    return "";
  }
  return token;
}

function csrfHeaders(csrf, token) {
  return {
    Cookie: `access_token=${token}; XSRF-TOKEN=${csrf.cookie}`,
    "X-XSRF-TOKEN": csrf.token,
    "X-Flood-Test-Run": runId,
    Accept: "application/json",
  };
}

export function setup() {
  const csrfResponse = http.get(`${apiBaseUrl}/api/v1/auth/csrf`, {
    tags: { name: "GET /api/v1/auth/csrf", kind: "setup", run_id: runId },
    timeout,
  });
  if (csrfResponse.status !== 200) {
    throw new Error(`CSRF setup failed with HTTP ${csrfResponse.status}; no write load started.`);
  }

  let csrfBody = null;
  try { csrfBody = csrfResponse.json(); } catch (_) { /* Refuse writes without valid CSRF state. */ }
  const csrfCookies = csrfResponse.cookies["XSRF-TOKEN"] || [];
  const csrfCookie = csrfCookies.length ? String(csrfCookies[csrfCookies.length - 1].value || "") : "";
  if (!csrfBody || !csrfBody.token || !csrfCookie) {
    throw new Error("Could not obtain CSRF token and XSRF-TOKEN cookie; no write load started.");
  }

  const token = tokenForTestUser();
  if (!token) throw new Error("Token broker did not return the reserved fixture user's valid token; no write load started.");
  const accountResponse = http.get(`${apiBaseUrl}/api/v1/users/me/accounts`, {
    headers: csrfHeaders({ token: csrfBody.token, cookie: csrfCookie }, token),
    tags: { name: "GET /api/v1/users/me/accounts", kind: "setup", run_id: runId },
    timeout,
  });
  let accounts = null;
  try { accounts = accountResponse.status === 200 ? accountResponse.json() : null; } catch (_) { /* Fail closed. */ }
  if (!Array.isArray(accounts) || accounts.length === 0) {
    throw new Error(`Fixture account preflight failed with HTTP ${accountResponse.status}; no write load started.`);
  }
  const existingRunAccount = accounts.find((account) => {
    const name = String(account && (account.account_name || account.name) || "");
    return name.startsWith(`A${cleanupTag}`);
  });
  if (existingRunAccount) {
    throw new Error("This cleanup tag already exists on the fixture user; choose a new DB_FIS_CLEANUP_TAG.");
  }

  console.log(`DBMIG_CLEANUP ${JSON.stringify({
    version: 2,
    run_tag: cleanupTag,
    type: "identity",
    participant: 1,
    user_id: testUserId,
  })}`);
  event("db_fis_preflight_passed", {
    observed_at_utc: new Date().toISOString(),
    test_user_count: 1,
    read_rps: 0.4,
    write_rps: 0.6,
    max_vus: 3,
    duration: "20m",
    setup_request_id: requestId(accountResponse),
  });
  return { csrfToken: csrfBody.token, csrfCookie };
}

export function readUserProfile(data) {
  const startedAt = new Date().toISOString();
  const token = tokenForTestUser();
  if (!token) {
    apiReadFailure.add(1, { reason: "token_broker_error" });
    event("api_probe_result", {
      operation: "user-profile-read",
      started_at_utc: startedAt,
      completed_at_utc: new Date().toISOString(),
      success: false,
      status: "token_broker_error",
      request_id: "missing",
    });
    return;
  }

  const response = http.get(`${apiBaseUrl}/api/v1/users/me`, {
    headers: csrfHeaders(data, token),
    timeout,
    tags: { name: "GET /api/v1/users/me", probe: "db-path-rto", kind: "read" },
  });
  let validProfile = false;
  if (response.status === 200) {
    try {
      const profile = response.json();
      validProfile = Boolean(profile && typeof profile.nickname === "string"
        && profile.nickname.length > 0 && profile.onboarding_completed === true);
    } catch (_) { /* Invalid body is a failed DB-backed request. */ }
  }

  const healthy = response.status === 200 && validProfile;
  event("api_probe_result", {
    operation: "user-profile-read",
    started_at_utc: startedAt,
    completed_at_utc: new Date().toISOString(),
    duration_ms: response.timings.duration,
    success: healthy,
    status: response.status,
    request_id: requestId(response),
  });
  check(response, { "DB-backed user profile returned data": () => healthy });
  readLatency.add(response.timings.duration, { outcome: healthy ? "success" : "failure" });
  if (healthy) apiReadSuccess.add(1);
  else apiReadFailure.add(1, { status: String(response.status) });
}

export function createMarkedAccount(data) {
  const startedAt = new Date().toISOString();
  const token = tokenForTestUser();
  const accountName = `A${cleanupTag}w${Number(__VU).toString(36)}${Number(__ITER).toString(36).padStart(4, "0")}`;
  const writeId = `${runId}-write-${__VU}-${__ITER}`;
  if (!token) {
    apiWriteFailure.add(1, { reason: "token_broker_error" });
    event("db_fis_write_result", {
      operation: "account-create",
      write_id: writeId,
      account_name: accountName,
      started_at_utc: startedAt,
      completed_at_utc: new Date().toISOString(),
      acknowledged: false,
      status: "token_broker_error",
      request_id: "missing",
    });
    return;
  }

  const response = http.post(`${apiBaseUrl}/api/v1/users/me/accounts`, JSON.stringify({
    account_name: accountName,
    initial_capital: 1000000,
  }), {
    headers: {
      ...csrfHeaders(data, token),
      "Content-Type": "application/json",
      "X-DB-Migration-Write-Id": writeId,
    },
    timeout,
    tags: { name: "POST /api/v1/users/me/accounts", probe: "db-path-rto", kind: "write" },
  });

  let created = null;
  try { created = response.status === 201 ? response.json() : null; } catch (_) { /* Preserve ambiguous outcome. */ }
  const accountId = created && Number(created.account_id);
  const acknowledged = response.status === 201 && Number.isInteger(accountId) && accountId > 0;
  const completedAt = new Date().toISOString();

  event("db_fis_write_result", {
    operation: "account-create",
    sequence: `${__VU}-${__ITER}`,
    write_id: writeId,
    account_name: accountName,
    account_id: acknowledged ? accountId : null,
    started_at_utc: startedAt,
    completed_at_utc: completedAt,
    duration_ms: response.timings.duration,
    acknowledged,
    status: response.status,
    request_id: requestId(response),
  });
  if (acknowledged) {
    apiWriteSuccess.add(1);
    writeLatency.add(response.timings.duration, { outcome: "acknowledged" });
    console.log(`DBMIG_CLEANUP ${JSON.stringify({
      version: 2,
      run_tag: cleanupTag,
      type: "account",
      user_id: testUserId,
      account_id: accountId,
      account_name: String(created.account_name || accountName),
    })}`);
  } else {
    apiWriteFailure.add(1, { status: String(response.status) });
    writeLatency.add(response.timings.duration, { outcome: "unconfirmed" });
  }
  check(response, { "DB-backed account write returned 201 with account_id": () => acknowledged });
}
