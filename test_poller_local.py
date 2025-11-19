import os
import json
import unittest
from unittest.mock import MagicMock, patch

# Set env vars BEFORE importing handler
os.environ["CONFIG_TABLE_NAME"] = "TestConfigTable"
os.environ["LOG_LEVEL"] = "DEBUG"

# Mock boto3 before importing handler
with patch("boto3.client"), patch("boto3.resource"):
    from envs.dev.lambda.poller import handler

class TestPollerHandler(unittest.TestCase):
    
    def setUp(self):
        # Reset mocks
        handler.secrets = MagicMock()
        handler.dynamodb = MagicMock()
        handler.cloudwatch = MagicMock()
        handler.boto3.client = MagicMock() # for invoke
        
    @patch("urllib.request.urlopen")
    def test_sqs_event_flow_success(self, mock_urlopen):
        # Mock DynamoDB Config Response
        mock_table = MagicMock()
        handler.dynamodb.Table.return_value = mock_table
        mock_table.get_item.return_value = {
            "Item": {
                "appName": "test-app",
                "url": "https://example.com/api",
                "method": "GET",
                "timeout": 5
            }
        }

        # Mock HTTP Response
        mock_response = MagicMock()
        mock_response.status = 200
        mock_response.read.return_value = b'{"status": "ok"}'
        mock_response.headers = {"Content-Type": "application/json"}
        mock_response.__enter__.return_value = mock_response
        mock_urlopen.return_value = mock_response

        # Simulate SQS Event
        event = {
            "records": [
                {
                    "messageId": "1",
                    "body": json.dumps({"appName": "test-app"})
                }
            ]
        }

        # Invoke Handler
        result = handler.lambda_handler(event, None)

        # Assertions
        self.assertEqual(result["status"], "processed")
        self.assertEqual(result["count"], 1)
        
        # Verify DynamoDB Call
        mock_table.get_item.assert_called_with(Key={"appName": "test-app"}, ConsistentRead=True)
        
        # Verify HTTP Call
        mock_urlopen.assert_called()
        
        # Verify Metrics
        handler.cloudwatch.put_metric_data.assert_called()
        # Check if PollSuccess was emitted
        calls = handler.cloudwatch.put_metric_data.call_args_list
        success_metric_found = False
        for call in calls:
            metric_data = call.kwargs['MetricData']
            if any(m['MetricName'] == 'PollSuccess' for m in metric_data):
                success_metric_found = True
                break
        self.assertTrue(success_metric_found, "PollSuccess metric not found")

    @patch("urllib.request.urlopen")
    def test_sqs_event_flow_failure(self, mock_urlopen):
        # Mock DynamoDB Config
        mock_table = MagicMock()
        handler.dynamodb.Table.return_value = mock_table
        mock_table.get_item.return_value = {
            "Item": {
                "appName": "fail-app",
                "url": "https://example.com/fail",
                "retry": {"max_attempts": 1}
            }
        }

        # Mock HTTP Failure (Exception)
        mock_urlopen.side_effect = Exception("Connection Error")

        # Simulate SQS Event
        event = {
            "records": [
                {
                    "messageId": "2",
                    "body": json.dumps({"appName": "fail-app"})
                }
            ]
        }

        # Invoke Handler
        result = handler.lambda_handler(event, None)

        # Verify Metrics (PollFailed)
        calls = handler.cloudwatch.put_metric_data.call_args_list
        fail_metric_found = False
        for call in calls:
            metric_data = call.kwargs['MetricData']
            if any(m['MetricName'] == 'PollFailed' for m in metric_data):
                fail_metric_found = True
                break
        self.assertTrue(fail_metric_found, "PollFailed metric not found")

if __name__ == '__main__':
    unittest.main()

