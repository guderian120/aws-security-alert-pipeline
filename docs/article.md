# Building a CloudTrail security alert pipeline with EventBridge, SQS, Lambda and CloudWatch

CloudTrail records management activity in your AWS account, but it is an audit log, not an
alerting system. This lab turns selected CloudTrail events into real-time Slack alerts and
makes the full stream searchable in CloudWatch, using Terraform and AWS-native services
only.

![Architecture](images/architecture.png)

The trail feeds two paths:

- **Real-time alerting:** CloudTrail → EventBridge rules → encrypted SQS queue (+ DLQ) →
  Lambda → Slack incoming webhook.
- **Investigation and archive:** CloudTrail → CloudWatch Logs (saved Logs Insights queries
  and a CloudWatch dashboard) and CloudTrail → S3 (versioned, SSE-KMS, lifecycle-expired).

## What the Terraform builds

- **CloudTrail trail** in `eu-north-1` delivering management events to S3 and CloudWatch
  Logs, with log file validation enabled.
- **EventBridge rules:**
  - `management-changes` matches `AWS API Call via CloudTrail` events from `aws.ec2`,
    `aws.iam`, `aws.s3`, `aws.cloudtrail` and `aws.kms` whose `eventName` is in an
    allowlist (security-group edits, IAM key/profile/policy changes, CloudTrail logging
    changes, S3 policy/ACL/public-access changes, KMS key disable/delete/key-policy).
  - `root-login` matches `AWS Console Sign In via CloudTrail` where
    `userIdentity.type = "Root"`.
- **SQS alerts queue + DLQ**, encrypted with the project KMS key. The queue policy only
  allows `events.amazonaws.com` to send, restricted by `aws:SourceArn` and
  `aws:SourceAccount`.
- **Lambda `slack-notifier`** (Python 3.12, 128 MB, 30 s) with an SQS event source mapping
  (`batch_size = 10`, `ReportBatchItemFailures`). It reads the Slack webhook from SSM at
  runtime, formats a Block Kit message (event name, severity, actor, source IP, region,
  account, MFA flag for console sign-ins), and posts to Slack. High-risk event names and
  root console sign-ins are labeled `HIGH`; everything else is `MEDIUM`.
- **SSM `SecureString` parameter** holding the Slack webhook, encrypted with the project
  key. Names starting with `aws` or `ssm` are reserved, so the default is
  `/security-alert-pipeline/slack-webhook-url`.
- **Customer-managed KMS key** used by S3, SQS, CloudWatch Logs and SSM, with scoped
  service statements for CloudTrail, CloudWatch Logs and EventBridge.
- **S3 bucket** for CloudTrail log archival: versioned, public access blocked, SSE-KMS,
  365-day expiry for current objects and 30 days for noncurrent versions.
- **CloudWatch Logs group** `/aws/cloudtrail/aws-security-alert-pipeline` with 30-day
  retention, **six saved Logs Insights queries** and the dashboard
  `aws-security-alert-pipeline-security` (top event names, event volume, top source IPs,
  denied/failed calls, root activity, console logins, security-group changes, IAM changes,
  plus queue/Lambda/S3 metrics).
- **AWS Budget** (`monthly_budget_usd`, default 10 USD) with email alerts at 80% actual
  and 100% forecasted spend.

## Deploy

Prerequisites: Terraform 1.10 or newer, AWS CLI v2, a Slack incoming webhook, and AWS
credentials for the target account and region.

```bash
terraform init
cp terraform.tfvars.example terraform.tfvars
# set slack_webhook_url and budget_alert_email

# If using new aws login v2++
eval "$(aws configure export-credentials --profile <name> --format env)"

terraform plan
terraform apply
```

Useful outputs: `slack_notifier_function_name`, `slack_webhook_parameter_name`,
`alerts_queue_url`, `cloudtrail_log_group_name`, `cloudwatch_dashboard_url`,
`cloudtrail_bucket`, `cloudtrail_trail_arn`, `kms_key_arn`, `monthly_budget_name`.

## Demo 1 — real-time alert to Slack

Generate two harmless but alertable CloudTrail events: create and delete a security group.

```bash
aws ec2 create-security-group --group-name alert-pipeline-test \
  --description "test event for the alert pipeline" --region eu-north-1
aws ec2 delete-security-group --group-name alert-pipeline-test --region eu-north-1
```

Within seconds, two Slack messages arrived in the configured channel — one for
`CreateSecurityGroup` and one for `DeleteSecurityGroup` — both classified `MEDIUM` by the
handler.

Verify the Lambda processed both messages and the queue is healthy:

```bash
aws logs tail /aws/lambda/aws-security-alert-pipeline-slack-notifier --follow
aws sqs receive-message --queue-url <alerts-dlq-url>
```

![Lambda log evidence](images/evidence-lambda-logs.png)

In the live run, the Lambda logged `Sent alert for AWS API Call via CloudTrail` for each
message, the alerts queue drained, and the alerts DLQ stayed at zero messages.

## Demo 2 — investigate with CloudWatch

The same events are queryable with CloudWatch Logs Insights. Query the trail log group
over the last three days:


### From log group `/aws/cloudtrail/aws-security-alert-pipeline`
```
filter eventName = "CreateSecurityGroup" or eventName = "DeleteSecurityGroup"
| stats count() as events by eventName
```

![Logs Insights evidence](images/evidence-logs-insights.png)

The query returned `Complete` with one `CreateSecurityGroup` and one `DeleteSecurityGroup`
event. A broader query (`stats count() as events by eventName | sort events desc | limit
20`) returns the top event names across the account for triage.

Open the CloudWatch dashboard:

```bash
terraform output -raw cloudwatch_dashboard_url
```

The six saved Logs Insights queries in the console cover the same views without rewriting
the queries by hand: **Top event names**, **Denied and failed**, **Root activity**,
**Console logins**, **Security groups**, and **IAM changes**.

## Cost

| Component | Cost driver |
|---|---|
| CloudTrail management events | Free |
| S3 storage | Cents per GB per month, lifecycle-expired |
| SQS (alerts queue) | Free tier covers lab volume |
| Lambda | Free tier covers lab volume |
| KMS | About 1 USD per key per month |
| CloudWatch Logs | Per GB ingested and stored, 30-day retention |
| Logs Insights queries | Per GB scanned |
| AWS Budgets | Free |

CloudTrail data events are not enabled — they are the main cost risk if turned on. Set
`budget_alert_email` so the 10 USD monthly budget notifies you, and confirm the
subscription email after apply.

## Security notes and limitations

- No long-lived AWS credentials are created. The Lambda execution role can only read the
  alerts queue, decrypt with the project key, read the one SSM parameter and write its own
  logs.
- The Slack webhook is encrypted in SSM, but Terraform state still contains values passed
  in variables — protect state and `terraform.tfvars` as secrets.
- S3 public access is blocked, the bucket is versioned, and the trail has log file
  validation enabled.
- This first iteration has no de-duplication, enrichment or escalation. SQS/Lambda
  delivery is at-least-once, so a retry can post a duplicate Slack message.
- The trail is single-region (`eu-north-1`) and alerts only on management events in the
  configured allowlist.

## Cleanup

```bash
terraform destroy
```

The S3 bucket is force-destroyed for the lab and the KMS key enters a 7-day deletion
window. Remove the Slack webhook when you tear down the lab.

Source: https://github.com/guderian120/aws-security-alert-pipeline
