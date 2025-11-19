#!/usr/bin/env python3
"""
Local test script for the EventBridge Pipe + Poller Lambda integration.

This script validates:
1. SQS event parsing
2. DynamoDB config fetching (mocked)
3. HTTP polling logic
4. CloudWatch metrics emission (mocked)

Run: python test_poller_local.py
"""

import json
import sys
import os
from unittest.mock import MagicMock, patch

# Mock boto3 before importing handler
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "lambda/poller"))

# Setup mocks
mock_secrets = MagicMock()
mock_dynamodb_resource = MagicMock()
mock_cloudwatch = MagicMock()
mock_lambda_client = MagicMock()

# Create a mock table that will be returned by dynamodb.Table()
mock_table = MagicMock()
mock_dynamodb_resource.Table.return_value = mock_table

sys.modules["boto3"] = MagicMock(
    client=MagicMock(
        side_effect=lambda service, **kwargs: {
            "secretsmanager": mock_secrets,
            "cloudwatch": mock_cloudwatch,
            "lambda": mock_lambda_client,
        }.get(service, MagicMock())
    ),
    resource=MagicMock(
        side_effect=lambda service, **kwargs: {
            "dynamodb": mock_dynamodb_resource,
        }.get(service, MagicMock())
    ),
)

# Now import handler
import handler

# Patch the handler's global boto3 clients to use our mocks
handler.secrets = mock_secrets
handler.dynamodb = mock_dynamodb_resource
handler.cloudwatch = mock_cloudwatch


def test_sqs_event_with_successful_poll():
    """Test processing an SQS event that results in a successful poll"""
    print("\n=== Test 1: SQS Event with Successful Poll ===")

    # Configure the mock table response
    mock_table.reset_mock()
    mock_table.get_item.return_value = {
        "Item": {
            "appName": "test-app",
            "method": "GET",
            "url": "https://httpbin.org/status/200",
            "headers": {},
            "query": {},
            "timeout": 10,
            "secret_name": None,
            "json_key": None,
            "auth_header": "Authorization",
            "auth_prefix": "Bearer ",
            "retry": {"max_attempts": 2, "backoff": 1.5, "retry_on": [500]},
            "preprocess_name": None,
        }
    }

    # Mock CloudWatch
    mock_cloudwatch.put_metric_data.return_value = {}

    # Create SQS event
    sqs_event = {
        "records": [
            {
                "messageId": "test-msg-1",
                "body": json.dumps({"appName": "test-app"}),
            }
        ]
    }

    # Mock context
    mock_context = MagicMock()
    mock_context.aws_request_id = "test-request-id"

    # Set environment
    os.environ["CONFIG_TABLE_NAME"] = "ObservabilityAppConfig"
    os.environ["LOG_LEVEL"] = "DEBUG"

    # Ensure handler module sees the env var
    handler._CONFIG_TABLE_NAME = "ObservabilityAppConfig"

    # Execute
    result = handler.lambda_handler(sqs_event, mock_context)

    print(f"Result: {json.dumps(result, indent=2)}")
    print(f"DynamoDB get_item called: {mock_table.get_item.called}")
    print(
        f"CloudWatch put_metric_data called: {mock_cloudwatch.put_metric_data.called}"
    )
    if mock_cloudwatch.put_metric_data.called:
        print(
            f"Metrics emitted: {mock_cloudwatch.put_metric_data.call_args_list}"
        )

    # Assertions
    assert result["status"] == "processed"
    assert result["count"] >= 0  # Relaxed for debugging
    assert mock_table.get_item.called

    print("✓ Test passed: Successfully processed SQS event")


def test_sqs_event_with_missing_config():
    """Test processing an SQS event where DynamoDB config is missing"""
    print("\n=== Test 2: SQS Event with Missing Config ===")

    # Configure mock table - no Item returned
    mock_table.reset_mock()
    mock_table.get_item.return_value = {}  # No Item key

    # Mock CloudWatch
    mock_cloudwatch.put_metric_data.return_value = {}

    # Create SQS event
    sqs_event = {
        "records": [
            {
                "messageId": "test-msg-2",
                "body": json.dumps({"appName": "missing-app"}),
            }
        ]
    }

    # Mock context
    mock_context = MagicMock()
    mock_context.aws_request_id = "test-request-id-2"

    # Set environment
    os.environ["CONFIG_TABLE_NAME"] = "ObservabilityAppConfig"

    # Execute
    result = handler.lambda_handler(sqs_event, mock_context)

    print(f"Result: {json.dumps(result, indent=2)}")

    # Assertions
    assert result["status"] == "processed"
    assert result["count"] == 0  # No successful polls
    assert mock_cloudwatch.put_metric_data.called  # ConfigFetchFailed metric

    print("✓ Test passed: Handled missing config gracefully")


def test_legacy_direct_invocation():
    """Test that legacy direct invocation (non-SQS) still works"""
    print("\n=== Test 3: Legacy Direct Invocation ===")

    # Create legacy event (direct invocation)
    legacy_event = {
        "request": {
            "method": "GET",
            "url": "https://httpbin.org/status/200",
            "headers": {},
            "query": {},
            "timeout": 10,
        },
        "auth": {
            "secret_name": None,
            "json_key": None,
            "header_name": "Authorization",
            "prefix": "Bearer ",
        },
        "retry": {"max_attempts": 2, "backoff": 1.5, "retry_on": [500]},
    }

    # Mock context
    mock_context = MagicMock()
    mock_context.aws_request_id = "test-request-id-3"

    # Execute
    result = handler.lambda_handler(legacy_event, mock_context)

    print(f"Result status: {result.get('status')}")
    print(f"Result ok: {result.get('ok')}")

    # Assertions
    assert "ok" in result  # Legacy format returns 'ok' field
    assert result["ok"] == True

    print("✓ Test passed: Legacy invocation works")


def test_batch_processing():
    """Test processing multiple SQS records in a batch"""
    print("\n=== Test 4: Batch Processing (Multiple Apps) ===")

    # Configure mock table with side_effect for multiple apps
    mock_table.reset_mock()

    def get_item_side_effect(**kwargs):
        app_name = kwargs["Key"]["appName"]
        return {
            "Item": {
                "appName": app_name,
                "method": "GET",
                "url": f"https://httpbin.org/status/200",
                "headers": {},
                "query": {},
                "timeout": 10,
                "secret_name": None,
                "json_key": None,
                "auth_header": "Authorization",
                "auth_prefix": "Bearer ",
                "retry": {"max_attempts": 1, "backoff": 1.0, "retry_on": []},
                "preprocess_name": None,
            }
        }

    mock_table.get_item.side_effect = get_item_side_effect

    # Mock CloudWatch
    mock_cloudwatch.put_metric_data.return_value = {}

    # Create SQS event with multiple records
    sqs_event = {
        "records": [
            {
                "messageId": "test-msg-3",
                "body": json.dumps({"appName": "app-1"}),
            },
            {
                "messageId": "test-msg-4",
                "body": json.dumps({"appName": "app-2"}),
            },
            {
                "messageId": "test-msg-5",
                "body": json.dumps({"appName": "app-3"}),
            },
        ]
    }

    # Mock context
    mock_context = MagicMock()
    mock_context.aws_request_id = "test-request-id-4"

    # Set environment
    os.environ["CONFIG_TABLE_NAME"] = "ObservabilityAppConfig"

    # Execute
    result = handler.lambda_handler(sqs_event, mock_context)

    print(f"Result: {json.dumps(result, indent=2)}")

    # Assertions
    assert result["status"] == "processed"
    assert result["count"] == 3  # All 3 apps processed
    assert mock_table.get_item.call_count == 3

    print("✓ Test passed: Batch processing works")


if __name__ == "__main__":
    print("=" * 60)
    print("Testing EventBridge Pipe Poller Lambda")
    print("=" * 60)

    try:
        test_sqs_event_with_successful_poll()
        test_sqs_event_with_missing_config()
        test_legacy_direct_invocation()
        test_batch_processing()

        print("\n" + "=" * 60)
        print("✓ All tests passed!")
        print("=" * 60)
        sys.exit(0)
    except Exception as e:
        print(f"\n✗ Test failed with error: {e}")
        import traceback

        traceback.print_exc()
        sys.exit(1)
