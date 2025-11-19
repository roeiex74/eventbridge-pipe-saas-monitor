# EventBridge Pipe Implementation - Dynamic API Polling System

## Overview

This implementation uses **EventBridge Scheduler**, **EventBridge Pipes**, and a **single Lambda function** to create a scalable, dynamic API polling system that loads configuration from DynamoDB.

## Architecture

```
┌─────────────────┐
│  EventBridge    │
│   Scheduler     │  Triggers every X minutes
│  (rate/cron)    │
└────────┬────────┘
         │ Sends: {"appName": "xyz"}
         ▼
┌─────────────────┐
│   SQS Queue     │
│ (Trigger Queue) │  Buffer between Scheduler and Pipe
└────────┬────────┘
         │ Batch messages
         ▼
┌─────────────────┐
│  EventBridge    │
│      Pipe       │  Orchestrates flow
└────────┬────────┘
         │ Invokes with SQS batch
         ▼
┌─────────────────┐
│  Poller Lambda  │
│  (Single Fn)    │  1. Fetch config from DynamoDB
│                 │  2. Poll external API
│                 │  3. Emit CloudWatch metrics
│                 │  4. Invoke preprocessing (if configured)
└─────────────────┘
         │
         ▼
┌─────────────────┐
│   DynamoDB      │  Stores dynamic polling config
│  AppConfig      │  (URL, auth, params, etc.)
└─────────────────┘
```

## Components

### 1. DynamoDB Configuration Table

**Table Name:** `ObservabilityAppConfig`
**Partition Key:** `appName` (String)

**Schema:**

```json
{
  "appName": "example-app", // Unique identifier
  "method": "GET", // HTTP method
  "url": "https://api.example.com/metrics",
  "headers": {
    // Custom headers
    "Accept": "application/json"
  },
  "query": {
    // Query parameters
    "region": "us-east-1"
  },
  "timeout": 30, // Request timeout (seconds)
  "secret_name": "observability/example-app/api", // AWS Secrets Manager secret
  "json_key": "api_key", // Key within JSON secret
  "auth_header": "Authorization", // Header name for auth
  "auth_prefix": "Bearer ", // Auth prefix
  "retry": {
    "max_attempts": 3,
    "backoff": 1.5,
    "retry_on": [429, 500, 502, 503, 504]
  },
  "preprocess_name": "observability-preprocess-example-app" // Optional Lambda to invoke after poll
}
```

### 2. EventBridge Scheduler

- **Resource:** `aws_scheduler_schedule.app_schedule`
- **Expression:** `rate(5 minutes)` (configurable)
- **Target:** SQS Queue (`poller-trigger-queue`)
- **Input:** `{"appName": "example-app"}`

### 3. SQS Queue

- **Resource:** `aws_sqs_queue.poller_trigger_queue`
- **Purpose:** Decouples the Scheduler from the Pipe
- **Visibility Timeout:** 70 seconds (> Lambda timeout)

### 4. EventBridge Pipe

- **Resource:** `aws_pipes_pipe.poller_pipe`
- **Source:** SQS Queue
- **Target:** Poller Lambda
- **Batch Size:** 10 (configurable)
- **Features:**
  - Automatic retry on Lambda failures
  - Dead-letter queue support (via SQS DLQ)
  - Batching for efficiency

### 5. Poller Lambda

- **Resource:** `aws_lambda_function.poller`
- **Handler:** `handler.lambda_handler`
- **Runtime:** Python 3.12
- **Timeout:** 60 seconds

**Capabilities:**

1. **Dual Invocation Mode:**

   - SQS Event (from Pipe): Processes batch of `{"appName": "..."}` messages
   - Direct Invocation (legacy): Accepts full config payload

2. **Dynamic Configuration:**

   - Fetches app-specific config from DynamoDB
   - Supports per-app secrets from AWS Secrets Manager

3. **HTTP Polling:**

   - Configurable retry logic
   - Timeout handling
   - Header/query parameter support

4. **Metrics Emission:**

   - `PollSuccess` (Count)
   - `PollFailed` (Count)
   - `ConfigFetchFailed` (Count)
   - Namespace: `Observability/Poller`
   - Dimensions: `AppName`

5. **Preprocessing Integration:**
   - Optionally invokes another Lambda after successful poll
   - Passes poll results for custom processing

## IAM Permissions

### Poller Lambda Role

```json
{
  "dynamodb:GetItem": "arn:aws:dynamodb:*:*:table/ObservabilityAppConfig",
  "secretsmanager:GetSecretValue": "arn:aws:secretsmanager:*:*:secret:observability/*",
  "kms:Decrypt": "arn:aws:kms:*:*:key/*",
  "cloudwatch:PutMetricData": "*",
  "lambda:InvokeFunction": "arn:aws:lambda:*:*:function:observability-preprocess-*"
}
```

### Pipe Role

```json
{
  "sqs:ReceiveMessage": "arn:aws:sqs:*:*:poller-trigger-queue",
  "sqs:DeleteMessage": "arn:aws:sqs:*:*:poller-trigger-queue",
  "lambda:InvokeFunction": "arn:aws:lambda:*:*:function:observability-poller"
}
```

### Scheduler Role

```json
{
  "sqs:SendMessage": "arn:aws:sqs:*:*:poller-trigger-queue"
}
```

## Usage

### Adding a New App to Poll

1. **Create a DynamoDB Item:**

```bash
aws dynamodb put-item \
  --table-name ObservabilityAppConfig \
  --item '{
    "appName": {"S": "my-new-app"},
    "method": {"S": "GET"},
    "url": {"S": "https://api.myapp.com/health"},
    "headers": {"M": {}},
    "query": {"M": {}},
    "timeout": {"N": "30"},
    "secret_name": {"S": "observability/my-new-app/api"},
    "json_key": {"S": "api_key"},
    "auth_header": {"S": "X-API-Key"},
    "auth_prefix": {"S": ""},
    "retry": {"M": {
      "max_attempts": {"N": "3"},
      "backoff": {"N": "1.5"},
      "retry_on": {"L": [{"N": "500"}, {"N": "502"}]}
    }},
    "preprocess_name": {"S": "observability-preprocess-my-new-app"}
  }'
```

2. **Create a Schedule:**

```hcl
resource "aws_scheduler_schedule" "my_new_app" {
  name                = "observability-my-new-app-5m"
  group_name          = "default"
  schedule_expression = "rate(5 minutes)"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_sqs_queue.poller_trigger_queue.arn
    role_arn = aws_iam_role.scheduler_exec.arn
    input    = jsonencode({ appName = "my-new-app" })
  }
}
```

3. **Store the API Secret:**

```bash
aws secretsmanager create-secret \
  --name observability/my-new-app/api \
  --secret-string '{"api_key":"your-secret-key-here"}'
```

## Testing

### Local Unit Tests

Run the included test suite:

```bash
cd envs/dev
python test_poller_local.py
```

**Test Coverage:**

- ✓ SQS event processing with successful poll
- ✓ Handling missing configuration
- ✓ Legacy direct invocation compatibility
- ✓ Batch processing (multiple apps)

### Manual Testing

Send a test message to the SQS queue:

```bash
aws sqs send-message \
  --queue-url https://sqs.REGION.amazonaws.com/ACCOUNT/poller-trigger-queue \
  --message-body '{"appName":"example-app"}'
```

Check CloudWatch Logs:

```bash
aws logs tail /aws/lambda/observability-poller --follow
```

Check CloudWatch Metrics:

```bash
aws cloudwatch get-metric-statistics \
  --namespace Observability/Poller \
  --metric-name PollSuccess \
  --dimensions Name=AppName,Value=example-app \
  --statistics Sum \
  --start-time $(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 300
```

## Monitoring

### Key Metrics

1. **PollSuccess** (Count)

   - Successful API polls
   - Dimension: `AppName`

2. **PollFailed** (Count)

   - Failed API polls after all retries
   - Dimension: `AppName`

3. **ConfigFetchFailed** (Count)
   - DynamoDB config not found
   - Dimension: `AppName`

### Recommended Alarms

```hcl
# Alert if polls are failing
resource "aws_cloudwatch_metric_alarm" "poll_failures" {
  alarm_name          = "observability-poll-failures"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "PollFailed"
  namespace           = "Observability/Poller"
  period              = 300
  statistic           = "Sum"
  threshold           = 5
  treat_missing_data  = "notBreaching"
}
```

## Advantages of This Architecture

### vs. Step Functions

- **Lower Latency:** Direct Lambda invocation via Pipe
- **Lower Cost:** No Step Functions execution charges
- **Simpler:** Fewer moving parts

### vs. Lambda + EventBridge Rules

- **Better Retry Control:** Pipe handles retries automatically
- **Batching:** Process multiple polls efficiently
- **Dead-Letter Queue:** Built-in failure handling

### vs. Cron in Lambda

- **Scalability:** No single Lambda timeout constraint
- **Isolation:** App failures don't impact others
- **Observability:** Per-app metrics and logs

## Troubleshooting

### Polls Not Executing

1. Check Schedule:

   ```bash
   aws scheduler get-schedule --name observability-saas-monitor-example-app-5m
   ```

2. Check SQS Queue:

   ```bash
   aws sqs get-queue-attributes \
     --queue-url <QUEUE_URL> \
     --attribute-names All
   ```

3. Check Pipe Status:
   ```bash
   aws pipes describe-pipe --name observability-poller-pipe
   ```

### Config Fetch Failures

- Verify DynamoDB item exists
- Check Lambda IAM role has `dynamodb:GetItem` permission
- Review CloudWatch Logs for error details

### Auth Failures

- Verify secret exists in Secrets Manager
- Check `json_key` matches the secret structure
- Ensure Lambda has `secretsmanager:GetSecretValue` permission

## Migration from Step Functions

The Lambda function supports both:

1. **New Mode (SQS):** Receives `{"records": [{"body": "{\"appName\": \"...\"}"}]}`
2. **Legacy Mode (Direct):** Receives `{"request": {...}, "auth": {...}}`

To migrate:

1. Deploy the Pipe infrastructure
2. Create new Schedules pointing to SQS
3. Test in parallel
4. Retire old Step Functions schedules

## Performance Characteristics

- **Latency:** ~2-5 seconds per poll (network dependent)
- **Throughput:** 10 apps/Lambda invocation (batch size)
- **Concurrency:** Unlimited (Pipe auto-scales)
- **Cost:** ~$0.20 per 1M polls (Lambda + SQS + Pipe)

## Security Best Practices

1. **Secrets:** Always use AWS Secrets Manager, never hardcode
2. **IAM:** Follow least-privilege (table-level, secret prefix)
3. **Encryption:** KMS encryption enabled for secrets
4. **Network:** Use VPC endpoints if polling internal APIs
5. **Logging:** Credentials are automatically redacted from logs

## Future Enhancements

- [ ] Support for mTLS client certificates
- [ ] Webhook callback option (instead of preprocessing Lambda)
- [ ] Dynamic schedule adjustment based on poll results
- [ ] Multi-region polling with failover
- [ ] Integration with AWS X-Ray for distributed tracing
