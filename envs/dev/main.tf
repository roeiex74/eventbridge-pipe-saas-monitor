    terraform {
      required_version = ">= 1.4.0"
      required_providers {
        aws = {
          source  = "hashicorp/aws"
          version = "~> 5.50"
        }
        archive = {
          source  = "hashicorp/archive"
          version = "~> 2.4"
        }
      }
    }

    provider "aws" {
      region  = var.aws_region
      profile = var.aws_profile
    }
    
    locals {
      secret_name = "${var.secret_path_prefix}/${var.saas_name}/api"
    }

    # Package lambda code
    data "archive_file" "lambda_poller_zip" {
      type        = "zip"
      source_dir  = "${path.module}/lambda/poller"
      output_path = "${path.module}/lambda_poller_zip.zip"
    }  

    data "archive_file" "lambda_preprocess_example_app_zip" {
      type        = "zip"
      source_dir  = "${path.module}/lambda/preprocess/example-app"
      output_path = "${path.module}/lambda_preprocess_example_app_zip.zip"
    }

data "archive_file" "lambda_metrics_app_zip" {
  type        = "zip"
  source_dir  = "${path.module}/lambda/metrics_app"
  output_path = "${path.module}/lambda_metrics_app_zip.zip"
}
    # IAM Role for lambda - execute role + secret manager access
    resource "aws_iam_role" "poller" {
      name = "poller-lambda-role"
      assume_role_policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Action = "sts:AssumeRole",
          Effect = "Allow",
          Principal = {
            Service = "lambda.amazonaws.com"
          }
        }]
      })
    }
    
    resource "aws_iam_role" "preprocess_example_app" {
      name = "preprocess-example-app-lambda-role"
      assume_role_policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Action = "sts:AssumeRole",
          Effect = "Allow",
          Principal = {
            Service = "lambda.amazonaws.com"
          }
        }]
      })
    }
    
# Simple metrics app role
resource "aws_iam_role" "metrics_app" {
  name = "observability-metrics-app-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [{
      Action = "sts:AssumeRole",
      Effect = "Allow",
      Principal = {
        Service = "lambda.amazonaws.com"
      }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "metrics_app_basic_logs" {
  role       = aws_iam_role.metrics_app.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

    # IAM attachments/policies for preprocess example app
    resource "aws_iam_role_policy_attachment" "preprocess_example_app_basic_logs" {
      role       = aws_iam_role.preprocess_example_app.name
      policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
    }

    resource "aws_iam_role_policy" "preprocess_example_app_put_metrics" {
      name = "preprocess-example-app-put-metrics"
      role = aws_iam_role.preprocess_example_app.id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Action = [
            "cloudwatch:PutMetricData"
          ],
          Resource = "*"
        }]
      })
    }

    # Secrets are created manually per app as needed
    # Example: aws secretsmanager create-secret --name observability/saas/my-app/api --secret-string '{"api_key":"..."}'

    # KMS key and alias for encrypting secrets in Secrets Manager
    resource "aws_kms_key" "secrets_key" {
      description             = "KMS key for Secrets Manager (observability)"
      deletion_window_in_days = 7
      enable_key_rotation     = true
    }

    resource "aws_kms_alias" "secrets_alias" {
      name          = "alias/observability/secrets"
      target_key_id = aws_kms_key.secrets_key.key_id
    }
    
    # Least-privilege read to a secrets prefix (supports multiple apps)
    data "aws_caller_identity" "current" {}
    
    resource "aws_iam_role_policy" "poller_secrets_read" {
      name = "poller-secrets-read"
      role = aws_iam_role.poller.id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [
          {
            Effect = "Allow",
            Action = [
              "secretsmanager:GetSecretValue",
              "secretsmanager:DescribeSecret"
            ],
            Resource = "arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:${var.secret_path_prefix}/*"
          },
          {
            Effect = "Allow",
            Action = [
              "kms:Decrypt"
            ],
            Resource = aws_kms_key.secrets_key.arn
          }
        ]
      })
    }
    
    resource "aws_iam_role_policy_attachment" "poller_basic_logs" {
      role       = aws_iam_role.poller.name
      policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
    }

    resource "aws_iam_role_policy" "poller_additional_permissions" {
      name = "poller-additional-permissions"
      role = aws_iam_role.poller.id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [
          {
            Effect = "Allow",
            Action = [
              "dynamodb:GetItem"
            ],
            Resource = aws_dynamodb_table.app_config.arn
          },
          {
            Effect = "Allow",
            Action = [
              "cloudwatch:PutMetricData"
            ],
            Resource = "*"
          },
           {
            Effect = "Allow",
            Action = [
              "lambda:InvokeFunction"
            ],
            Resource = "arn:aws:lambda:${var.aws_region}:${data.aws_caller_identity.current.account_id}:function:observability-preprocess-*"
          }
        ]
      })
    }

    # DynamoDB table for per-app configuration
    resource "aws_dynamodb_table" "app_config" {
      name         = "ObservabilityAppConfig"
      billing_mode = "PAY_PER_REQUEST"
      hash_key     = "appName"

      attribute {
        name = "appName"
        type = "S"
      }
    }

    resource "aws_cloudwatch_log_group" "poller" {
      name              = "/aws/lambda/observability-poller"
      retention_in_days = 7
    }

resource "aws_cloudwatch_log_group" "preprocess_example_app" {
      name              = "/aws/lambda/observability-preprocess-example-app"
      retention_in_days = 7
    }

resource "aws_cloudwatch_log_group" "metrics_app" {
  name              = "/aws/lambda/observability-metrics-app"
  retention_in_days = 7
}

    resource "aws_lambda_function" "poller" {
      function_name = "observability-poller"
      role          = aws_iam_role.poller.arn
      runtime       = "python3.12"
      handler       = "handler.lambda_handler"

      filename         = data.archive_file.lambda_poller_zip.output_path
      source_code_hash = data.archive_file.lambda_poller_zip.output_base64sha256

      timeout = 60
      environment {
        variables = {
          # Optional defaults; Step Functions event can override
          API_KEY_HEADER    = "Authorization"
          API_KEY_PREFIX    = "Bearer "
          LOG_LEVEL         = "DEBUG"           # DEBUG for verbose logs
          RETURN_DEBUG      = "true"          # true to embed debug in response
          CONFIG_TABLE_NAME = aws_dynamodb_table.app_config.name
        }
      }
      depends_on = [
        aws_iam_role_policy_attachment.poller_basic_logs
      ]
    }

    resource "aws_lambda_function" "preprocess_example_app" {
      function_name = "observability-preprocess-example-app"
      role          = aws_iam_role.preprocess_example_app.arn
      runtime       = "python3.12"
      handler       = "handler.lambda_handler"

      filename         = data.archive_file.lambda_preprocess_example_app_zip.output_path
      source_code_hash = data.archive_file.lambda_preprocess_example_app_zip.output_base64sha256

      timeout = 20
      environment {
        variables = {
          METRIC_NAMESPACE = "Observability/ExampleApp"
          ALERTS_SQS_URL   = var.enable_event_bus ? aws_sqs_queue.alerts[0].url : ""
        }
      }

      depends_on = [
        aws_iam_role_policy_attachment.preprocess_example_app_basic_logs
      ]
    }

    resource "aws_lambda_function" "metrics_app" {
      function_name = "observability-metrics-app"
      role          = aws_iam_role.metrics_app.arn
      runtime       = "python3.12"
      handler       = "handler.lambda_handler"

      filename         = data.archive_file.lambda_metrics_app_zip.output_path
      source_code_hash = data.archive_file.lambda_metrics_app_zip.output_base64sha256

      timeout = 5
      environment {
        variables = {
          METRICS_APP_NAME = var.saas_name
        }
      }

      depends_on = [
        aws_iam_role_policy_attachment.metrics_app_basic_logs,
      ]
    }

    resource "aws_lambda_function_url" "metrics_app" {
      function_name      = aws_lambda_function.metrics_app.function_name
      authorization_type = "NONE"
    }

    #############################################
    # EventBridge Pipe & SQS Trigger
    #############################################

    # 1. SQS Queue for triggering polls
    resource "aws_sqs_queue" "poller_trigger_queue" {
      name                       = "poller-trigger-queue"
      visibility_timeout_seconds = 70 # > Lambda timeout (60s)
      message_retention_seconds  = 345600 # 4 days
    }

    # 2. IAM Role for Pipe
    resource "aws_iam_role" "pipe_role" {
      name = "observability-pipe-role"
      assume_role_policy = jsonencode({
        Version = "2012-10-17"
        Statement = [{
          Effect = "Allow"
          Principal = { Service = "pipes.amazonaws.com" }
          Action = "sts:AssumeRole"
        }]
      })
    }

    resource "aws_iam_role_policy" "pipe_policy" {
      name = "observability-pipe-policy"
      role = aws_iam_role.pipe_role.id
      policy = jsonencode({
        Version = "2012-10-17"
        Statement = [
          {
            Effect = "Allow"
            Action = [
              "sqs:ReceiveMessage",
              "sqs:DeleteMessage",
              "sqs:GetQueueAttributes"
            ]
            Resource = aws_sqs_queue.poller_trigger_queue.arn
          },
          {
            Effect = "Allow"
            Action = [
              "lambda:InvokeFunction"
            ]
            Resource = aws_lambda_function.poller.arn
          }
        ]
      })
    }

    # 3. EventBridge Pipe
    resource "aws_pipes_pipe" "poller_pipe" {
      name     = "observability-poller-pipe"
      role_arn = aws_iam_role.pipe_role.arn
      source   = aws_sqs_queue.poller_trigger_queue.arn
      target   = aws_lambda_function.poller.arn

      source_parameters {
        sqs_queue_parameters {
          batch_size = 10
          maximum_batching_window_in_seconds = 5
        }
      }
    }

    # 4. Scheduler Role (to send to SQS)
    resource "aws_iam_role" "scheduler_exec" {
      name = "scheduler-observability-exec"
      assume_role_policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Principal = { Service = "scheduler.amazonaws.com" },
          Action = "sts:AssumeRole"
        }]
      })
    }

    resource "aws_iam_role_policy" "scheduler_exec_policy" {
      name = "scheduler-observability-permissions"
      role = aws_iam_role.scheduler_exec.id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Action = [
            "sqs:SendMessage"
          ],
          Resource = aws_sqs_queue.poller_trigger_queue.arn
        }]
      })
    }

    # 5. Schedule
    resource "aws_scheduler_schedule" "app_schedule" {
      name                         = "observability-saas-monitor-example-app-5m"
      group_name                   = "default"
      schedule_expression          = "rate(5 minutes)"
      flexible_time_window {
        mode = "OFF"
      }
      target {
        arn      = aws_sqs_queue.poller_trigger_queue.arn
        role_arn = aws_iam_role.scheduler_exec.arn
        input    = jsonencode({ appName = var.saas_name })
      }
    }

    # Seed DynamoDB config for the current SaaS app. This provides the Poller with the
    # endpoint and settings to call the sample metrics app over HTTP.
    resource "aws_dynamodb_table_item" "app_config_seed" {
      table_name = aws_dynamodb_table.app_config.name
      hash_key   = "appName"
      
      item = jsonencode({
        appName = { S = var.saas_name }
        method  = { S = "GET" }
        url     = { S = aws_lambda_function_url.metrics_app.function_url }
        headers = { M = {} }
        query   = { M = {} }
        timeout = { N = "10" }
        retry = {
          M = {
            max_attempts = { N = "3" }
            backoff      = { N = "1.5" }
            retry_on     = {
              L = [
                { N = "429" },
                { N = "500" },
                { N = "502" },
                { N = "503" },
                { N = "504" }
              ]
            }
          }
        }
        secret_name   = { S = "" }
        json_key      = { S = "" }
        auth_header   = { S = "Authorization" }
        auth_prefix   = { S = "Bearer " }
        preprocess_name = { S = "" }
      })
    }

    #############################################
    # Event-driven Alerts: Buses, Rules, and SQS
    #############################################

    # Per-app EventBridge bus
    resource "aws_cloudwatch_event_bus" "app_bus" {
      count = var.enable_event_bus ? 1 : 0
      name  = "observability-app-${var.saas_name}"
    }

    # Main EventBridge bus (ShobOps)
    resource "aws_cloudwatch_event_bus" "main_bus" {
      count = var.enable_event_bus ? 1 : 0
      name  = var.main_bus_name
    }

    # SQS FIFO queues for normalized alerts
    resource "aws_sqs_queue" "alerts_dlq" {
      count                           = var.enable_event_bus ? 1 : 0
      name                            = "observability-alerts-dlq.fifo"
      fifo_queue                      = true
      content_based_deduplication     = true
      visibility_timeout_seconds      = 120
      message_retention_seconds       = 345600 # 4 days
    }

    resource "aws_sqs_queue" "alerts" {
      count                           = var.enable_event_bus ? 1 : 0
      name                            = var.alerts_queue_name
      fifo_queue                      = true
      content_based_deduplication     = true
      visibility_timeout_seconds      = 120
      message_retention_seconds       = 345600 # 4 days
      redrive_policy                  = jsonencode({
        deadLetterTargetArn = aws_sqs_queue.alerts_dlq[0].arn,
        maxReceiveCount     = 5
      })
    }

    # Allow EventBridge to send to SQS (policy on the queue)
    resource "aws_sqs_queue_policy" "alerts_policy" {
      count     = var.enable_event_bus ? 1 : 0
      queue_url = aws_sqs_queue.alerts[0].url
      policy    = jsonencode({
        Version = "2012-10-17",
        Statement = [
          {
            Sid       = "AllowEventBridgeToSend",
            Effect    = "Allow",
            Principal = { Service = "events.amazonaws.com" },
            Action    = "sqs:SendMessage",
            Resource  = aws_sqs_queue.alerts[0].arn,
            Condition = {
              ArnEquals = {
                "aws:SourceArn" = aws_cloudwatch_event_rule.main_to_sqs[0].arn
              }
            }
          }
        ]
      })
      depends_on = [aws_cloudwatch_event_rule.main_to_sqs]
    }

    # App bus -> Main bus forwarding rule
    resource "aws_cloudwatch_event_rule" "app_to_main" {
      count          = var.enable_event_bus ? 1 : 0
      name           = "observability-app-to-main-${var.saas_name}"
      event_bus_name = aws_cloudwatch_event_bus.app_bus[0].name
      event_pattern  = jsonencode({
        detail = {
          appName = [var.saas_name]
        }
      })
    }

    # Role to allow EventBridge to forward events from app bus to main bus
    resource "aws_iam_role" "app_to_main_forwarder" {
      count = var.enable_event_bus ? 1 : 0
      name  = "eventbridge-app-to-main-forwarder"
      assume_role_policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Principal = { Service = "events.amazonaws.com" },
          Action = "sts:AssumeRole"
        }]
      })
    }

    resource "aws_iam_role_policy" "app_to_main_forwarder_put_events" {
      count = var.enable_event_bus ? 1 : 0
      name  = "eventbridge-app-to-main-put-events"
      role  = aws_iam_role.app_to_main_forwarder[0].id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Action = [
            "events:PutEvents"
          ],
          Resource = aws_cloudwatch_event_bus.main_bus[0].arn
        }]
      })
    }

    resource "aws_cloudwatch_event_target" "app_to_main_target" {
      count      = var.enable_event_bus ? 1 : 0
      rule       = aws_cloudwatch_event_rule.app_to_main[0].name
      event_bus_name = aws_cloudwatch_event_rule.app_to_main[0].event_bus_name
      arn        = aws_cloudwatch_event_bus.main_bus[0].arn
      role_arn   = aws_iam_role.app_to_main_forwarder[0].arn
    }

    # Main bus -> SQS FIFO routing rule
    resource "aws_cloudwatch_event_rule" "main_to_sqs" {
      count          = var.enable_event_bus ? 1 : 0
      name           = "observability-main-to-sqs-${var.saas_name}"
      event_bus_name = aws_cloudwatch_event_bus.main_bus[0].name
      # Accept all events from this account; forward its detail (verbatim JSON) to SQS
      event_pattern  = jsonencode({
        account = [data.aws_caller_identity.current.account_id]
      })
    }

    resource "aws_cloudwatch_event_target" "main_to_sqs_target" {
      count      = var.enable_event_bus ? 1 : 0
      rule       = aws_cloudwatch_event_rule.main_to_sqs[0].name
      event_bus_name = aws_cloudwatch_event_rule.main_to_sqs[0].event_bus_name
      arn        = aws_sqs_queue.alerts[0].arn
      input_path = "$.detail" # forward only the normalized JSON detail to SQS
      sqs_target {
        message_group_id = var.saas_name
      }
    }

    # Give preprocess Lambda permission to send to SQS alerts queue
    resource "aws_iam_role_policy" "preprocess_example_app_send_sqs" {
      count = var.enable_event_bus ? 1 : 0
      name  = "preprocess-example-app-send-sqs"
      role  = aws_iam_role.preprocess_example_app.id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Action = [
            "sqs:SendMessage"
          ],
          Resource = aws_sqs_queue.alerts[0].arn
        }]
      })
    }

    # (removed placeholder resources; env var is set in the main preprocess lambda resource)

    ##############################
    # Sample App B emitter Lambda
    ##############################

    data "archive_file" "lambda_app_b_emitter_zip" {
      count       = var.enable_event_bus ? 1 : 0
      type        = "zip"
      source_dir  = "${path.module}/lambda/app-b-emitter"
      output_path = "${path.module}/lambda_app_b_emitter_zip.zip"
    }

    resource "aws_iam_role" "app_b_emitter" {
      count = var.enable_event_bus ? 1 : 0
      name  = "app-b-emitter-lambda-role"
      assume_role_policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Action = "sts:AssumeRole",
          Effect = "Allow",
          Principal = {
            Service = "lambda.amazonaws.com"
          }
        }]
      })
    }

    resource "aws_iam_role_policy_attachment" "app_b_emitter_basic_logs" {
      count      = var.enable_event_bus ? 1 : 0
      role       = aws_iam_role.app_b_emitter[0].name
      policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
    }

    resource "aws_iam_role_policy" "app_b_emitter_put_events" {
      count = var.enable_event_bus ? 1 : 0
      name  = "app-b-emitter-put-events"
      role  = aws_iam_role.app_b_emitter[0].id
      policy = jsonencode({
        Version = "2012-10-17",
        Statement = [{
          Effect = "Allow",
          Action = [
            "events:PutEvents"
          ],
          Resource = aws_cloudwatch_event_bus.app_bus[0].arn
        }]
      })
    }

    resource "aws_cloudwatch_log_group" "app_b_emitter" {
      count             = var.enable_event_bus ? 1 : 0
      name              = "/aws/lambda/observability-app-b-emitter"
      retention_in_days = 7
    }

    resource "aws_lambda_function" "app_b_emitter" {
      count         = var.enable_event_bus ? 1 : 0
      function_name = "observability-app-b-emitter"
      role          = aws_iam_role.app_b_emitter[0].arn
      runtime       = "python3.12"
      handler       = "handler.lambda_handler"

      filename         = data.archive_file.lambda_app_b_emitter_zip[0].output_path
      source_code_hash = data.archive_file.lambda_app_b_emitter_zip[0].output_base64sha256

      timeout = 10
      environment {
        variables = {
          EVENT_BUS_NAME = aws_cloudwatch_event_bus.app_bus[0].name
          APP_NAME       = var.saas_name
        }
      }
      depends_on = [
        aws_iam_role_policy_attachment.app_b_emitter_basic_logs,
        aws_iam_role_policy.app_b_emitter_put_events
      ]
    }

    #################################
    # Alarms for SQS and EventBridge
    #################################

    # Alarm if messages are aging in the alerts queue
    resource "aws_cloudwatch_metric_alarm" "alerts_queue_oldest_age" {
      count                     = var.enable_event_bus ? 1 : 0
      alarm_name                = "observability-alerts-queue-oldest-age"
      comparison_operator       = "GreaterThanOrEqualToThreshold"
      evaluation_periods        = 1
      metric_name               = "ApproximateAgeOfOldestMessage"
      namespace                 = "AWS/SQS"
      period                    = 60
      statistic                 = "Maximum"
      threshold                 = 300
      treat_missing_data        = "notBreaching"
      dimensions = {
        QueueName = aws_sqs_queue.alerts[0].name
      }
    }

    # Alarm if DLQ has any visible messages
    resource "aws_cloudwatch_metric_alarm" "alerts_dlq_has_messages" {
      count                     = var.enable_event_bus ? 1 : 0
      alarm_name                = "observability-alerts-dlq-has-messages"
      comparison_operator       = "GreaterThanOrEqualToThreshold"
      evaluation_periods        = 1
      metric_name               = "ApproximateNumberOfMessagesVisible"
      namespace                 = "AWS/SQS"
      period                    = 60
      statistic                 = "Sum"
      threshold                 = 1
      treat_missing_data        = "notBreaching"
      dimensions = {
        QueueName = aws_sqs_queue.alerts_dlq[0].name
      }
    }

    # Alarm on EventBridge failed invocations for the main_to_sqs rule
    resource "aws_cloudwatch_metric_alarm" "events_failed_invocations" {
      count                     = var.enable_event_bus ? 1 : 0
      alarm_name                = "observability-events-failed-invocations-main-to-sqs"
      comparison_operator       = "GreaterThanOrEqualToThreshold"
      evaluation_periods        = 1
      metric_name               = "FailedInvocations"
      namespace                 = "AWS/Events"
      period                    = 60
      statistic                 = "Sum"
      threshold                 = 1
      treat_missing_data        = "notBreaching"
      dimensions = {
        RuleName     = aws_cloudwatch_event_rule.main_to_sqs[0].name
        EventBusName = aws_cloudwatch_event_bus.main_bus[0].name
      }
    }
