# Deployment Guide - EventBridge Pipe Polling System

## Prerequisites

- AWS CLI configured with appropriate credentials
- Terraform >= 1.4.0
- Python 3.12 (for local testing)

## Step 1: Review Configuration

Check `variables.tf` for customizable settings:

```hcl
variable "saas_name" {
  description = "Name of the SaaS application to monitor"
  default     = "example-app"
}

variable "aws_region" {
  description = "AWS region"
  default     = "us-east-1"
}
```

## Step 2: Initialize Terraform

```bash
cd envs/dev
terraform init
```

## Step 3: Plan Infrastructure

```bash
terraform plan -out=plan.tfplan
```

Review the plan. Key resources to verify:

- `aws_pipes_pipe.poller_pipe` - The EventBridge Pipe
- `aws_sqs_queue.poller_trigger_queue` - SQS trigger queue
- `aws_scheduler_schedule.app_schedule` - Scheduler
- `aws_lambda_function.poller` - Updated Lambda with new permissions

## Step 4: Deploy Infrastructure

```bash
terraform apply plan.tfplan
```

Expected output includes:

- Pipe ARN
- SQS Queue URL
- Lambda Function ARN

## Step 5: Seed DynamoDB Configuration

Create a configuration for your first app:

```bash
aws dynamodb put-item \
  --table-name ObservabilityAppConfig \
  --item file://config-example.json
```

**config-example.json:**

```json
{
  "appName": { "S": "example-app" },
  "method": { "S": "GET" },
  "url": { "S": "https://httpbin.org/status/200" },
  "headers": { "M": {} },
  "query": { "M": {} },
  "timeout": { "N": "30" },
  "secret_name": { "S": "observability/example-app/api" },
  "json_key": { "S": "api_key" },
  "auth_header": { "S": "Authorization" },
  "auth_prefix": { "S": "Bearer " },
  "retry": {
    "M": {
      "max_attempts": { "N": "3" },
      "backoff": { "N": "1.5" },
      "retry_on": {
        "L": [
          { "N": "429" },
          { "N": "500" },
          { "N": "502" },
          { "N": "503" },
          { "N": "504" }
        ]
      }
    }
  },
  "preprocess_name": { "S": "observability-preprocess-example-app" }
}
```

## Step 6: Store API Secrets

If your API requires authentication:

```bash
aws secretsmanager create-secret \
  --name observability/example-app/api \
  --description "API credentials for example-app polling" \
  --secret-string '{"api_key":"YOUR_API_KEY_HERE"}'
```

Or update existing secret:

```bash
aws secretsmanager put-secret-value \
  --secret-id observability/example-app/api \
  --secret-string '{"api_key":"YOUR_API_KEY_HERE"}'
```

## Step 7: Verify Deployment

### 7.1 Test the Lambda Directly

```bash
# Get the function name from Terraform output
FUNCTION_NAME="observability-poller"

# Test with SQS event format
aws lambda invoke \
  --function-name $FUNCTION_NAME \
  --payload '{"records":[{"messageId":"test-1","body":"{\"appName\":\"example-app\"}"}]}' \
  response.json

cat response.json
```

Expected response:

```json
{
  "status": "processed",
  "count": 1
}
```

### 7.2 Test the Full Pipeline

Send a message to the SQS queue:

```bash
# Get queue URL from Terraform output
QUEUE_URL=$(terraform output -raw poller_trigger_queue_url 2>/dev/null || \
  aws sqs get-queue-url --queue-name poller-trigger-queue --query 'QueueUrl' --output text)

aws sqs send-message \
  --queue-url $QUEUE_URL \
  --message-body '{"appName":"example-app"}'
```

### 7.3 Check Logs

```bash
# Watch logs in real-time
aws logs tail /aws/lambda/observability-poller --follow

# Or get recent logs
aws logs tail /aws/lambda/observability-poller --since 5m
```

### 7.4 Verify Metrics

Wait 1-2 minutes for metrics to appear, then:

```bash
aws cloudwatch get-metric-statistics \
  --namespace Observability/Poller \
  --metric-name PollSuccess \
  --dimensions Name=AppName,Value=example-app \
  --start-time $(date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 300 \
  --statistics Sum
```

## Step 8: Enable the Pipe (if not auto-enabled)

Check Pipe status:

```bash
aws pipes describe-pipe --name observability-poller-pipe
```

If `CurrentState` is not `RUNNING`:

```bash
aws pipes start-pipe --name observability-poller-pipe
```

## Step 9: Wait for Scheduled Execution

The schedule will trigger every 5 minutes. Monitor:

```bash
# Watch the queue
watch -n 5 'aws sqs get-queue-attributes \
  --queue-url $QUEUE_URL \
  --attribute-names ApproximateNumberOfMessages'

# Watch Lambda invocations
aws cloudwatch get-metric-statistics \
  --namespace AWS/Lambda \
  --metric-name Invocations \
  --dimensions Name=FunctionName,Value=observability-poller \
  --start-time $(date -u -d '30 minutes ago' +%Y-%m-%dT%H:%M:%S) \
  --end-time $(date -u +%Y-%m-%dT%H:%M:%S) \
  --period 300 \
  --statistics Sum
```

## Adding More Apps

For each additional app:

1. **Create DynamoDB config:**

   ```bash
   aws dynamodb put-item \
     --table-name ObservabilityAppConfig \
     --item '{
       "appName": {"S": "app-2"},
       "url": {"S": "https://api.app2.com/health"},
       ...
     }'
   ```

2. **Create secret (if needed):**

   ```bash
   aws secretsmanager create-secret \
     --name observability/app-2/api \
     --secret-string '{"api_key":"..."}'
   ```

3. **Add Terraform schedule:**

   ```hcl
   resource "aws_scheduler_schedule" "app_2_schedule" {
     name                = "observability-app-2-10m"
     schedule_expression = "rate(10 minutes)"

     flexible_time_window {
       mode = "OFF"
     }

     target {
       arn      = aws_sqs_queue.poller_trigger_queue.arn
       role_arn = aws_iam_role.scheduler_exec.arn
       input    = jsonencode({ appName = "app-2" })
     }
   }
   ```

4. **Apply changes:**
   ```bash
   terraform apply
   ```

## Rollback Procedure

If issues arise:

### Disable Schedules

```bash
# List all schedules
aws scheduler list-schedules --group-name default

# Disable a specific schedule
aws scheduler update-schedule \
  --name observability-saas-monitor-example-app-5m \
  --group-name default \
  --state DISABLED \
  --flexible-time-window Mode=OFF \
  --schedule-expression "rate(5 minutes)" \
  --target Arn=<TARGET_ARN>,RoleArn=<ROLE_ARN>
```

### Stop the Pipe

```bash
aws pipes stop-pipe --name observability-poller-pipe
```

### Revert Terraform

```bash
# Show previous states
terraform state list

# Restore from backup
cp terraform.tfstate.backup terraform.tfstate
terraform apply
```

## Monitoring Dashboard

Create a CloudWatch Dashboard:

```bash
aws cloudwatch put-dashboard \
  --dashboard-name ObservabilityPoller \
  --dashboard-body file://dashboard.json
```

**dashboard.json:**

```json
{
  "widgets": [
    {
      "type": "metric",
      "properties": {
        "metrics": [
          ["Observability/Poller", "PollSuccess", { "stat": "Sum" }],
          [".", "PollFailed", { "stat": "Sum" }],
          [".", "ConfigFetchFailed", { "stat": "Sum" }]
        ],
        "period": 300,
        "stat": "Sum",
        "region": "us-east-1",
        "title": "Polling Status"
      }
    },
    {
      "type": "metric",
      "properties": {
        "metrics": [
          [
            "AWS/Lambda",
            "Invocations",
            {
              "stat": "Sum",
              "dimensions": { "FunctionName": "observability-poller" }
            }
          ],
          [".", "Errors", { "stat": "Sum" }],
          [".", "Duration", { "stat": "Average" }]
        ],
        "period": 300,
        "region": "us-east-1",
        "title": "Lambda Performance"
      }
    }
  ]
}
```

## Cost Estimation

For 10 apps polled every 5 minutes (288 polls/day per app):

| Service               | Usage                   | Monthly Cost     |
| --------------------- | ----------------------- | ---------------- |
| Lambda                | 2,880 invocations @ 60s | $0.10            |
| SQS                   | 2,880 messages          | $0.00            |
| EventBridge Pipes     | 2,880 messages          | $1.15            |
| EventBridge Scheduler | 10 schedules            | $0.00            |
| DynamoDB              | 2,880 reads (on-demand) | $0.00            |
| CloudWatch Logs       | 1 GB                    | $0.50            |
| CloudWatch Metrics    | 30 custom metrics       | $0.30            |
| **Total**             |                         | **~$2.05/month** |

## Troubleshooting

### Issue: Lambda Not Invoked

**Check:**

1. Pipe status: `aws pipes describe-pipe --name observability-poller-pipe`
2. SQS queue has messages: Check `ApproximateNumberOfMessages`
3. Pipe IAM role has `lambda:InvokeFunction` permission

### Issue: Config Not Found

**Check:**

1. DynamoDB item exists: `aws dynamodb get-item --table-name ObservabilityAppConfig --key '{"appName":{"S":"example-app"}}'`
2. Lambda has `dynamodb:GetItem` permission
3. `CONFIG_TABLE_NAME` environment variable is set

### Issue: Secrets Not Loading

**Check:**

1. Secret exists: `aws secretsmanager describe-secret --secret-id observability/example-app/api`
2. Lambda role has `secretsmanager:GetSecretValue` permission
3. KMS key permissions if using custom KMS key

## Support

For issues or questions:

- Check CloudWatch Logs: `/aws/lambda/observability-poller`
- Review metrics in CloudWatch console
- Refer to `EVENTBRIDGE_PIPE_IMPLEMENTATION.md` for architecture details
