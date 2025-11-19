import json, os, datetime
import boto3

events = boto3.client("events")

def _now_iso():
    return datetime.datetime.utcnow().replace(microsecond=0).isoformat() + "Z"

def lambda_handler(event, context):
    app_name = os.environ.get("APP_NAME", "app-b")
    bus_name = os.environ.get("EVENT_BUS_NAME")

    # Minimal normalized JSON for testing - downstream rule forwards $.detail to SQS
    normalized = {
        "version": "1.0",
        "appName": app_name,
        "observedAt": _now_iso(),
        "overall": {
            "statusCategory": "OK",
            "availabilityPercent": 100.0,
            "degradedCount": 0,
            "outageCount": 0,
            "recoveringCount": 0,
            "investigatingCount": 0,
            "criticalScore": 0
        },
        "metrics": [
            { "name": "OverallAvailabilityPercent", "value": 100.0, "unit": "Percent" }
        ],
        "services": []
    }

    resp = events.put_events(
        Entries=[
            {
                "EventBusName": bus_name,
                "Source": f"observability.sample.{app_name}",
                "DetailType": "AppEvent",
                "Detail": json.dumps({ "appName": app_name, **normalized }),
            }
        ]
    )
    return {"ok": True, "result": resp}

