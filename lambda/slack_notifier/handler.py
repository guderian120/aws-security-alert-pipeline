"""Format CloudTrail events from SQS into Slack alerts."""

import json
import logging
import os
import urllib.error
import urllib.request

import boto3

LOG = logging.getLogger()
LOG.setLevel(os.environ.get("LOG_LEVEL", "INFO"))

_ssm = boto3.client("ssm")
_webhook_cache = None

HIGH_RISK_EVENTS = {
    "StopLogging",
    "DeleteTrail",
    "UpdateTrail",
    "PutEventSelectors",
    "CreateAccessKey",
    "CreateLoginProfile",
    "UpdateLoginProfile",
    "AttachUserPolicy",
    "AttachRolePolicy",
    "AttachGroupPolicy",
    "PutUserPolicy",
    "PutRolePolicy",
    "PutGroupPolicy",
    "CreatePolicyVersion",
    "SetDefaultPolicyVersion",
    "DisableKey",
    "ScheduleKeyDeletion",
    "PutKeyPolicy",
    "PutBucketPublicAccessBlock",
    "PutBucketPolicy",
    "DeleteBucketPolicy",
}

SEVERITY_EMOJI = {"HIGH": ":rotating_light:", "MEDIUM": ":warning:"}


def _get_webhook_url():
    global _webhook_cache
    if _webhook_cache:
        return _webhook_cache
    name = os.environ["SLACK_PARAM_NAME"]
    response = _ssm.get_parameter(Name=name, WithDecryption=True)
    _webhook_cache = response["Parameter"]["Value"]
    return _webhook_cache


def _severity(detail_type, detail):
    if detail_type == "AWS Console Sign In via CloudTrail":
        identity = detail.get("userIdentity") or {}
        if identity.get("type") == "Root":
            return "HIGH"
        return "MEDIUM"
    event_name = detail.get("eventName", "")
    return "HIGH" if event_name in HIGH_RISK_EVENTS else "MEDIUM"


def _actor(detail):
    identity = detail.get("userIdentity") or {}
    identity_type = identity.get("type", "Unknown")
    arn = identity.get("arn")
    user_name = identity.get("userName")
    if arn:
        return arn
    if user_name:
        return f"{user_name} ({identity_type})"
    return identity_type


def _build_message(envelope):
    detail_type = envelope.get("detail-type", "Unknown")
    detail = envelope.get("detail", {})
    event_name = detail.get("eventName", detail_type)
    severity = _severity(detail_type, detail)
    emoji = SEVERITY_EMOJI.get(severity, ":information_source:")

    source_ip = detail.get("sourceIPAddress", "unknown")
    region = detail.get("awsRegion") or envelope.get("region", "unknown")
    account = detail.get("recipientAccountId") or envelope.get("account", "unknown")
    event_time = envelope.get("time") or detail.get("eventTime", "unknown")
    actor = _actor(detail)

    additional = ""
    extra_data = detail.get("additionalEventData") or {}
    if "MFAUsed" in extra_data:
        additional = f" | MFA used: {extra_data['MFAUsed']}"

    summary = f"{emoji} *AWS {severity} alert — {event_name}*"

    fields = [
        {"type": "mrkdwn", "text": f"*Event*\n{event_name}"},
        {"type": "mrkdwn", "text": f"*Severity*\n{severity}{additional}"},
        {"type": "mrkdwn", "text": f"*Actor*\n{actor}"},
        {"type": "mrkdwn", "text": f"*Source IP*\n{source_ip}"},
        {"type": "mrkdwn", "text": f"*Region*\n{region}"},
        {"type": "mrkdwn", "text": f"*Account*\n{account}"},
    ]

    blocks = [
        {"type": "section", "text": {"type": "mrkdwn", "text": summary}},
        {"type": "section", "fields": fields},
        {
            "type": "context",
            "elements": [
                {"type": "mrkdwn", "text": f"CloudTrail event at {event_time} | {detail_type}"}
            ],
        },
    ]

    return {"text": summary, "blocks": blocks}


def _post_to_slack(payload):
    url = _get_webhook_url()
    body = json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(
        url,
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=10) as response:
            if response.status != 200:
                raise RuntimeError(f"Slack returned HTTP {response.status}")
    except urllib.error.HTTPError as error:
        raise RuntimeError(f"Slack returned HTTP {error.code}: {error.read()[:200]!r}") from error
    except urllib.error.URLError as error:
        raise RuntimeError(f"Failed to reach Slack: {error.reason}") from error


def lambda_handler(event, context):
    failures = []
    for record in event.get("Records", []):
        message_id = record.get("messageId")
        try:
            envelope = json.loads(record["body"])
            payload = _build_message(envelope)
            _post_to_slack(payload)
            LOG.info("Sent alert for %s", envelope.get("detail-type"))
        except Exception as error:  # noqa: BLE001
            LOG.exception("Failed to process message %s: %s", message_id, error)
            if message_id:
                failures.append({"itemIdentifier": message_id})

    return {"batchItemFailures": failures}
