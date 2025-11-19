import json
import os
import random
import time
from datetime import datetime, timezone


def _generate_metric(name: str, minimum: float, maximum: float) -> dict:
    value = round(random.uniform(minimum, maximum), 3)
    return {
        "name": name,
        "value": value,
        "unit": "Count" if name.endswith("_count") else "Milliseconds",
    }


def lambda_handler(event, context):
    now = datetime.now(timezone.utc)
    app_name = os.environ.get("METRICS_APP_NAME", "example-app")

    payload = {
        "timestamp": now.isoformat(),
        "app": app_name,
        "metrics": [
            _generate_metric("latency_p50", 120, 180),
            _generate_metric("latency_p95", 200, 350),
            _generate_metric("latency_p99", 300, 500),
            _generate_metric("error_count", 0, 2),
            _generate_metric("request_count", 100, 130),
        ],
        "generated_at": int(time.time()),
    }

    return {
        "statusCode": 200,
        "headers": {
            "Content-Type": "application/json",
            "Cache-Control": "no-store",
        },
        "body": json.dumps(payload),
    }
