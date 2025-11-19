    output "lambda_function_name" {
      value = aws_lambda_function.poller.function_name
    }

    output "lambda_function_arn" {
      value = aws_lambda_function.poller.arn
    }

    output "app_config_table_name" {
      value = aws_dynamodb_table.app_config.name
    }

    # EventBridge Pipe outputs
    output "poller_trigger_queue_url" {
      value       = aws_sqs_queue.poller_trigger_queue.url
      description = "SQS queue URL for triggering polls"
    }

    output "poller_trigger_queue_arn" {
      value       = aws_sqs_queue.poller_trigger_queue.arn
      description = "SQS queue ARN for triggering polls"
    }

    output "poller_pipe_arn" {
      value       = aws_pipes_pipe.poller_pipe.arn
      description = "EventBridge Pipe ARN"
    }

    output "poller_pipe_name" {
      value       = aws_pipes_pipe.poller_pipe.name
      description = "EventBridge Pipe name"
    }

    output "scheduler_role_arn" {
      value = aws_iam_role.scheduler_exec.arn
    }

    output "scheduler_name" {
      value = aws_scheduler_schedule.app_schedule.name
    }

    output "pipe_role_arn" {
      value       = aws_iam_role.pipe_role.arn
      description = "IAM role ARN for EventBridge Pipe"
    }

output "metrics_app_url" {
  value       = aws_lambda_function_url.metrics_app.function_url
  description = "Public Function URL for sample observability metrics app"
}

    output "preprocess_example_function_name" {
      value = aws_lambda_function.preprocess_example_app.function_name
    }

    output "preprocess_example_function_arn" {
      value = aws_lambda_function.preprocess_example_app.arn
    }

    # Event-driven outputs
    output "app_event_bus_arn" {
      value       = var.enable_event_bus ? aws_cloudwatch_event_bus.app_bus[0].arn : null
      description = "Per-app EventBridge bus ARN"
    }

    output "main_event_bus_arn" {
      value       = var.enable_event_bus ? aws_cloudwatch_event_bus.main_bus[0].arn : null
      description = "Main ShobOps EventBridge bus ARN"
    }

    output "alerts_queue_url" {
      value       = var.enable_event_bus ? aws_sqs_queue.alerts[0].url : null
      description = "SQS FIFO queue URL for normalized alerts"
    }

    output "alerts_queue_arn" {
      value       = var.enable_event_bus ? aws_sqs_queue.alerts[0].arn : null
      description = "SQS FIFO queue ARN for normalized alerts"
    }

    output "alerts_dlq_arn" {
      value       = var.enable_event_bus ? aws_sqs_queue.alerts_dlq[0].arn : null
      description = "SQS FIFO DLQ ARN for normalized alerts"
    }

    output "rule_app_to_main_name" {
      value       = var.enable_event_bus ? aws_cloudwatch_event_rule.app_to_main[0].name : null
      description = "EventBridge rule name: app bus to main bus"
    }

    output "rule_main_to_sqs_name" {
      value       = var.enable_event_bus ? aws_cloudwatch_event_rule.main_to_sqs[0].name : null
      description = "EventBridge rule name: main bus to SQS"
    }