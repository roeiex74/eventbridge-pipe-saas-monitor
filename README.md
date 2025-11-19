## SaaS Monitor – EventBridge Pipe Architecture (Dev Env)

This Terraform stack provisions a production-ready pipeline for polling external SaaS APIs on a fixed cadence, enriching the results, and emitting CloudWatch metrics.  

The current architecture is built around **EventBridge Scheduler + SQS + EventBridge Pipes**, replacing the older Step Functions workflow with something cheaper and easier to extend.

---

## Architecture Overview

```
EventBridge Scheduler (rate 5 minutes)
            │
            ▼
    SQS queue (poller-trigger-queue)
            │
            ▼
EventBridge Pipe (observability-poller-pipe)
            │
            ▼
  Lambda Poller (observability-poller)
            │
            ├─ HTTP request to SaaS API (config in DynamoDB)
            └─ Optional preprocess Lambda (per-app KPIs / alerts)
```

**Step-by-step**
1. Scheduler publishes `{ "appName": "<saas_name>" }` every 5 minutes.
2. Messages land in an SQS queue and are consumed by the EventBridge Pipe.
3. The Pipe invokes the Poller Lambda in batches (up to 10 app configs per invocation).
4. The Poller Lambda:
   - Reads config from DynamoDB (`ObservabilityAppConfig`).
   - Resolves secrets (if defined) from Secrets Manager.
   - Executes the HTTP request with retry/backoff, structured logging, and optional debug payloads.
   - Emits CloudWatch metrics (`PollSuccess`, `PollFailed`, `ConfigFetchFailed`).
   - Optionally invokes a per-app preprocess Lambda.

---

## Terraform Components

| Category | Resources |
|----------|-----------|
| Scheduling & transport | `aws_scheduler_schedule.app_schedule`, `aws_sqs_queue.poller_trigger_queue`, `aws_pipes_pipe.poller_pipe` |
| Compute | `observability-poller` Lambda, `observability-preprocess-example-app`, `observability-metrics-app` (sample API) |
| Config & data | DynamoDB table `ObservabilityAppConfig` plus a seed item for the sample app |
| Observability | CloudWatch log groups for each Lambda, metrics emitted by the poller/preprocess |
| Security | IAM roles for scheduler, pipe, poller, preprocess, metrics app. Secrets Manager + KMS wiring ready for production secrets |

All resources live under `envs/dev/main.tf`. The code for each Lambda function lives in `envs/dev/lambda/...`.

---

## Sample Metrics App & Auto-Seeded Config

To make testing trivial, Terraform deploys `observability-metrics-app`, a Lambda Function URL that returns randomly generated latency/error metrics.  
The DynamoDB table is auto-seeded with a configuration pointing at this endpoint, so the pipeline starts running immediately after `terraform apply`.

```json
{
  "appName": { "S": "example-app" },
  "method": { "S": "GET" },
  "url": { "S": "<metrics_app_url>" },
  "timeout": { "N": "10" },
  "retry": {
    "M": {
      "max_attempts": { "N": "3" },
      "backoff": { "N": "1.5" },
      "retry_on": {
        "L": [
          { "N": "429" }, { "N": "500" },
          { "N": "502" }, { "N": "503" }, { "N": "504" }
        ]
      }
    }
  },
  "headers": { "M": {} },
  "query": { "M": {} },
  "secret_name": { "S": "" },
  "json_key": { "S": "" },
  "auth_header": { "S": "Authorization" },
  "auth_prefix": { "S": "Bearer " },
  "preprocess_name": { "S": "" }
}
```

Swap this config with your real SaaS endpoint by editing the DynamoDB item (or by updating Terraform).

---

## Poller Lambda Highlights

- Accepts both legacy direct invocations and the new Pipe batch format.
- Structured logging with automatic header redaction.
- Secret resolution + caching from Secrets Manager (with KMS decryption).
- Retry/backoff logic with customizable status-code list.
- Emits `PollSuccess`, `PollFailed`, and `ConfigFetchFailed` metrics in the `Observability/Poller` namespace.
- Optional asynchronous invocation of a preprocess Lambda (defined in DynamoDB).

Environment variables (defaults set in Terraform):
- `API_KEY_HEADER`, `API_KEY_PREFIX`
- `LOG_LEVEL` (`INFO` / `DEBUG`)
- `RETURN_DEBUG` (embed sanitized request/attempt logs in response)
- `CONFIG_TABLE_NAME`, `MAX_BODY_CHARS`, etc.

---

## Local Unit Tests

`envs/dev/test_poller_local.py` mocks AWS services and covers:
1. SQS event processing with a successful HTTP call.
2. Missing config scenarios.
3. Legacy direct invocation mode.
4. Batch processing with multiple apps.

Run them with:

```bash
cd envs/dev
python test_poller_local.py
```

As of the latest update, all tests pass.

---

## Deployment Instructions

```bash
cd envs/dev
terraform init
terraform apply \
  -auto-approve \
  -var 'saas_name=example-app'
```

Important outputs:
- `poller_trigger_queue_url`
- `poller_pipe_arn`
- `lambda_function_arn`
- `metrics_app_url`
- `app_config_table_name`

You can override the schedule cadence, SQS batching settings, or app name via Terraform variables.

---

## Manual End-to-End Test

1. Manually enqueue a poll request:

```bash
AWS_PROFILE=509615516105_SSO-MyDepartment-Admin \
AWS_REGION=eu-central-1 \
aws sqs send-message \
  --queue-url https://sqs.eu-central-1.amazonaws.com/509615516105/poller-trigger-queue \
  --message-body '{"appName":"example-app"}'
```

2. Watch the poller logs:

```bash
AWS_PROFILE=509615516105_SSO-MyDepartment-Admin \
AWS_REGION=eu-central-1 \
aws logs tail /aws/lambda/observability-poller --since 1m --format json
```

You should see logs indicating the app was processed and the metrics Function URL returned `200 OK`.

The EventBridge Scheduler does the same automatically every 5 minutes.

---

## Repository Layout

```
README.md
envs/dev/
  main.tf
  variables.tf
  outputs.tf
  test_poller_local.py
  lambda/
    poller/handler.py
    metrics_app/handler.py
    preprocess/example-app/handler.py
```

---

## Publishing to GitHub (via MCP)

When you’re ready to publish:
1. Create a new GitHub repository (or ask me to run `mcp_GitHub_create_repository`).
2. `git init && git add . && git commit -m "Initial EventBridge pipe stack"`
3. `git remote add origin <repo-url>`
4. `git push -u origin main`

Let me know when to run the MCP GitHub commands and I’ll automate the repo creation/push.

---

## Next Steps

- Add more SaaS configs by inserting additional DynamoDB items (one per `appName`).
- Wire Secrets Manager secrets and set `secret_name`/`json_key` for authenticated APIs.
- Point `preprocess_name` at your own Lambda to fan out alerts or write to data lakes.
- Tune the schedule cadence, batch sizes, retry policy, and metrics as your requirements evolve.

Happy polling!
## SaaS Monitor - Terraform (Dev Env)

An AWS reference stack to poll third‑party SaaS health endpoints on a schedule, preprocess results, and expose operational metrics/alarms.

### Architecture

- EventBridge Scheduler sends `{ appName }` on a cadence (default: every 5 minutes).
- Step Functions state machine `observability-saas-monitor-sm`:
  - GetConfig: reads per‑app config from DynamoDB `ObservabilityAppConfig` by `appName`.
  - InvokePoller: calls Lambda `observability-poller` to execute the HTTP request (URL, headers, query, auth, timeout, retry).
  - ChoiceAfterPoller: if `poll.Payload.ok` then invoke preprocess; otherwise branch to failure reporting.
  - InvokePreprocess: invokes per‑app preprocess Lambda provided by config to normalize/compute KPIs and emit metrics.
  - ReportFailure: emits `Observability/Poller:PollFailed` metric.
- Secrets: API tokens are stored in Secrets Manager under a KMS key with rotation.
- CloudWatch: log groups for Lambdas and an alarm on state machine failed executions.

Flow summary:
1) Scheduler → 2) Step Functions: GetConfig → 3) Lambda Poller → 4) Choice → 5a) Preprocess Lambda → end, or 5b) PutMetricData failure → end.

### Components and used AWS resources

- Lambda functions
  - `observability-poller` (Python 3.12) — generic HTTP poller with Secrets Manager auth resolution, retry/backoff, and structured logs.
  - `observability-preprocess-example-app` (Python 3.12) — example normalization + CloudWatch metrics emission.
- Step Functions
  - `observability-saas-monitor-sm` — orchestrates config fetch, poller invoke, preprocess, and failure metric.
- DynamoDB
  - Table `ObservabilityAppConfig` — single‑table config keyed by `appName`.
- Secrets Manager + KMS
  - Secret name: `${var.secret_path_prefix}/${var.saas_name}/api`
  - KMS key with alias `alias/observability/secrets`, rotation enabled.
- CloudWatch
  - Log groups: `/aws/lambda/observability-poller`, `/aws/lambda/observability-preprocess-example-app` (retention 7 days).
  - Alarm: `observability-sfn-executions-failed` on `AWS/States:ExecutionsFailed`.
- EventBridge Scheduler
  - Schedule `observability-saas-monitor-example-app-5m` to start state machine executions.
- Terraform data sources
  - `archive_file` to package both Lambda functions from `envs/dev/lambda/...`.

### IAM roles and permissions

- Lambda execution role: `poller-lambda-role`
  - Trust: `lambda.amazonaws.com`
  - Managed policy: `service-role/AWSLambdaBasicExecutionRole`
  - Inline policy: least‑privilege read to secrets path prefix + decrypt on stack KMS key:
    - `secretsmanager:GetSecretValue`, `secretsmanager:DescribeSecret` on `arn:...:secret:${var.secret_path_prefix}/*`
    - `kms:Decrypt` on the created KMS key
- Lambda execution role: `preprocess-example-app-lambda-role`
  - Trust: `lambda.amazonaws.com`
  - Managed policy: `service-role/AWSLambdaBasicExecutionRole`
  - Inline policy: `cloudwatch:PutMetricData` on `*` (metrics namespace is controlled by env var)
- Step Functions execution role: `sfn-observability-exec`
  - `dynamodb:GetItem` on `ObservabilityAppConfig`
  - `lambda:InvokeFunction` on `observability-poller` (including versions/aliases)
  - `lambda:InvokeFunction` on `arn:aws:lambda:...:function:observability-preprocess-*`
  - `cloudwatch:PutMetricData` (for failure branch)
- Scheduler execution role: `scheduler-observability-exec`
  - `states:StartExecution` on the state machine
- KMS key: `secrets_key` with alias `alias/observability/secrets`
  - Rotation enabled, 7‑day deletion window

### Configuration (DynamoDB item)

Table: `ObservabilityAppConfig` (PK: `appName`)

Expected attributes (DynamoDB AttributeValue shapes):
- `method (S)`, `url (S)`, `headers (M)`, `query (M)`, `timeout (N)`
- `secret_name (S)`, `json_key (S)`, `auth_header (S)`, `auth_prefix (S)`
- `retry (M)`: `{ max_attempts (N), backoff (N), retry_on (L of N) }`
- `preprocess_name (S)` — e.g., `observability-preprocess-example-app`

Example:

```json
{
  "appName": { "S": "example-app" },
  "method": { "S": "GET" },
  "url": { "S": "https://graph.microsoft.com/v1.0/admin/serviceAnnouncement/healthOverviews" },
  "headers": { "M": { "Accept": { "S": "application/json" } } },
  "query": { "M": { "$expand": { "S": "issues($filter=startDateTime gt '2025-09-10T00:00:00Z')" } } },
  "timeout": { "N": "10" },
  "secret_name": { "S": "observability/saas/example-app/api" },
  "json_key": { "S": "api_key" },
  "auth_header": { "S": "Authorization" },
  "auth_prefix": { "S": "Bearer " },
  "retry": {
    "M": {
      "max_attempts": { "N": "3" },
      "backoff": { "N": "1.5" },
      "retry_on": { "L": [ { "N": "429" }, { "N": "500" }, { "N": "502" }, { "N": "503" }, { "N": "504" } ] }
    }
  },
  "preprocess_name": { "S": "observability-preprocess-example-app" }
}
```

### Lambda behavior and environment variables

- Poller (`observability-poller`)
  - Resolves credentials from Secrets Manager (optional JSON key), builds request, retries on configured status codes, logs structured entries, and can include debug data when enabled.
  - Env vars:
    - `API_KEY_HEADER` (default: Authorization)
    - `API_KEY_PREFIX` (default: Bearer )
    - `LOG_LEVEL` (INFO/DEBUG)
    - `RETURN_DEBUG` (true/false) — embed sanitized request/attempts in response
    - `MAX_BODY_CHARS` (default 240000) — guard to fit Step Functions 256KB state limit
- Preprocess (`observability-preprocess-example-app`)
  - Parses poll response (e.g., Microsoft Graph), normalizes status categories, computes KPIs, emits metrics.
  - Env vars:
    - `METRIC_NAMESPACE` (e.g., `Observability/ExampleApp`)

### Variables (from `variables.tf`)

- `aws_region` (string) — AWS region. Default: `eu-central-1`
- `aws_profile` (string) — AWS shared config/credentials profile. Default: `509615516105_SSO-MyDepartment-Admin`
- `saas_name` (string, required) — SaaS identifier (e.g., `office-365`, `example-app`)
- `secret_path_prefix` (string) — Secrets Manager path prefix. Default: `observability/saas`

### Outputs (from `outputs.tf`)

- `lambda_function_name`, `lambda_function_arn` — Poller Lambda identifiers
- `preprocess_example_function_name`, `preprocess_example_function_arn` — Example preprocess Lambda identifiers
- `app_config_table_name` — DynamoDB table
- `state_machine_arn` — Step Functions ARN
- `step_functions_role_arn` — SFN execution role ARN
- `scheduler_role_arn`, `scheduler_name` — Scheduler target role and schedule name
- `sfn_failed_alarm_name` — CloudWatch alarm name

### Deployment

Prereqs: Terraform >= 1.4, AWS credentials for target account/profile.

In `envs/dev`:

```
terraform init
terraform apply -auto-approve -var 'saas_name=example-app'
```

After deploy:
- Put the secret value into Secrets Manager at `${var.secret_path_prefix}/${var.saas_name}/api`
  - Store as a string or JSON; when JSON, set `json_key` in DynamoDB (e.g., `"api_key"`).
- Insert/update app config item in DynamoDB table `ObservabilityAppConfig`.
- Verify executions start on schedule and metrics appear in CloudWatch.

Notes:
- Packaging of Lambda code is automatic via Terraform `archive_file`; no manual zipping is required.
- The Step Functions definition places poller output at `$.poll.Payload`.

### Security and operational notes

- Least privilege: poller can only read secrets under `${var.secret_path_prefix}/*` and decrypt with the stack’s KMS key.
- KMS rotation is enabled; key has a 7‑day deletion window.
- Logs retain for 7 days; adjust per your compliance requirements.
- Keep `RETURN_DEBUG=false` in production to reduce state payload size and avoid verbose data in state history.

### Extending the solution

- Add new preprocess functions by deploying additional Lambdas and setting `preprocess_name` to their function name.
- Current SFN permissions allow invoking functions matching `observability-preprocess-*`.
- If your secret naming or layout differs, update the DynamoDB item’s `secret_name`, `auth_header`, `auth_prefix`, and `json_key` accordingly.

### Troubleshooting

- State machine failures:
  - Alarm `observability-sfn-executions-failed` will trigger on any failed executions.
  - Inspect execution history to see `GetConfig`, `InvokePoller`, and `InvokePreprocess` results.
- Poller errors:
  - Check `/aws/lambda/observability-poller` logs; enable `LOG_LEVEL=DEBUG` temporarily for verbose output.
  - Large bodies are truncated to `MAX_BODY_CHARS` to stay within Step Functions limits.
- Metrics not visible:
  - Confirm preprocess Lambda ran and `METRIC_NAMESPACE` is as expected.
  - Validate IAM permission `cloudwatch:PutMetricData` exists on the preprocess role.

### Repo layout

```
envs/dev/
  lambda/
    poller/handler.py
    preprocess/example-app/handler.py
  main.tf
  variables.tf
  outputs.tf
```

