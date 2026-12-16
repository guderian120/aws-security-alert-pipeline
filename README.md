# AWS Security Alert Pipeline

Turn high-value AWS CloudTrail events into real-time Slack alerts and investigate the full
log stream with CloudWatch Logs Insights and a dashboard — built entirely with AWS-native
services and Terraform. The full write-up is in [docs/article.md](docs/article.md).

## The problem

AWS tells you *what* happened through CloudTrail, but CloudTrail is an audit log, not an
alerting system. By the time someone reviews it, a security group can have been opened to
the world, a new access key created, or logging quietly disabled.

This project builds two independent paths from the same source of truth:

- **Real-time alerting** for high-risk control-plane changes, delivered to Slack in seconds.
- **Investigation and archival** for the complete event history: CloudWatch Logs Insights
  saved queries and a CloudWatch dashboard for triage, plus a versioned S3 bucket for
  long-term retention.

It is deliberately built without GuardDuty: the goal is to show how far you can get with
CloudTrail, EventBridge, SQS and Lambda — the primitives every AWS account already has.

## Architecture

```
                        ┌─────────────────────────────┐
                        │         AWS CloudTrail       │
                        │  (management events, trail)  │
                        └───────────────┬─────────────┘
                                        │
        ┌───────────────────────────────┼───────────────────────────────┐
        │ (real-time)                   │ (investigation)               │ (archive)
        ▼                               ▼                               ▼
┌───────────────┐           ┌───────────────────────┐       ┌───────────────────────┐
│ EventBridge    │           │ CloudWatch Logs group │       │ S3 bucket (SSE-KMS,    │
│ management-    │           │ /aws/cloudtrail/...   │       │ versioned, lifecycle) │
│ changes +      │           └───────────┬───────────┘       └───────────────────────┘
│ root-login     │                       │
└───────┬───────┘                       ▼
        │ sqs:SendMessage     Logs Insights saved queries
        ▼                     + CloudWatch dashboard
┌───────────────┐
│ SQS alerts     │
│ queue (+ DLQ)  │
└───────┬───────┘
        ▼
┌───────────────┐
│ Lambda: slack- │
│ notifier       │
└───────┬───────┘
        ▼
┌───────────────┐
│ Slack webhook  │
└───────────────┘
```

The alerts queue is encrypted with a customer-managed KMS key and has a dead-letter queue.
CloudTrail also writes to CloudWatch Logs, which backs the dashboard and saved Logs
Insights queries.

## What it detects

The `management-changes` rule alerts on CloudTrail `eventName`s across `aws.ec2`, `aws.iam`,
`aws.s3`, `aws.cloudtrail` and `aws.kms`, including (see `variables.tf` for the full list):

- Security group ingress/egress changes and security group creation/deletion
- IAM access key creation, login profile changes, policy attachment
- CloudTrail `StopLogging`, `DeleteTrail`, `UpdateTrail`, `PutEventSelectors`
- S3 bucket policy, ACL and public-access-block changes
- KMS key disable and scheduled deletion

The `root-login` rule alerts whenever the account **root user** signs in to the console.

## Repository layout

```
.
├── versions.tf                 # Terraform + provider version pins
├── providers.tf                # AWS provider and default tags
├── variables.tf                # Inputs (detection scope, retention, Slack)
├── locals.tf                   # Derived names and ARNs
├── kms.tf                      # Customer-managed key + key policy
├── s3.tf                       # CloudTrail log bucket, policy, notification
├── sqs.tf                      # Ingest + alerts queues, DLQs, queue policies
├── cloudtrail.tf               # Trail + CloudWatch Logs delivery
├── cloudwatch.tf               # Dashboard + saved Logs Insights queries
├── eventbridge.tf              # Detection rules and SQS targets
├── iam.tf                      # Lambda execution role + SSM parameter
├── lambda.tf                   # Lambda function, logs, event source mapping
├── outputs.tf                  # Useful values after apply
├── lambda/slack_notifier/      # Lambda source (no external dependencies)
├── .github/workflows/ci.yml    # fmt / validate / tflint / checkov
└── terraform.tfvars.example
```

## Prerequisites

- Terraform >= 1.10 (the repo pins `~> 6.0` for the AWS provider)
- AWS credentials with permission to create CloudTrail, S3, SQS, KMS, Lambda, IAM,
  EventBridge, CloudWatch Logs and SSM resources
- A Slack workspace where you can create an incoming webhook

> This lab is designed for a single region (`eu-north-1` by default). Do not enable
> CloudTrail data events — management events are free; data events are not.

## Deploy

```bash
terraform init
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars: set slack_webhook_url (or pre-create the SSM parameter)
terraform plan
terraform apply
```

If `slack_webhook_url` is set, Terraform stores it as an SSM `SecureString` encrypted with
the project KMS key. Leave it empty to manage the parameter yourself at
`slack_webhook_param_name`. Set `budget_alert_email` to create the monthly AWS Budget
(80% actual / 100% forecasted); confirm the subscription email after apply.

## Test it

Generate a harmless but alertable CloudTrail event — create and delete a security group:

```bash
aws ec2 create-security-group --group-name alert-pipeline-test \
  --description "test event for the alert pipeline" --region eu-north-1

aws ec2 delete-security-group --group-name alert-pipeline-test --region eu-north-1
```

Within a few seconds you should receive a Slack alert for `CreateSecurityGroup` and
`DeleteSecurityGroup`. Inspect the Lambda logs with:

```bash
aws logs tail /aws/lambda/aws-security-alert-pipeline-slack-notifier --follow
```

Check the dead-letter queues if an alert does not arrive:

```bash
aws sqs receive-message --queue-url <alerts-dlq-url>
```

## Investigation with CloudWatch

Both paths are AWS-native — no external SIEM or agent required.

- **CloudWatch Logs** (`/aws/cloudtrail/aws-security-alert-pipeline`, 30-day retention,
  encrypted with the project key) backs the CloudWatch dashboard
  (`aws-security-alert-pipeline-security`) and six saved Logs Insights queries:
  top event names, denied/failed calls, root activity, console logins, security-group
  changes and IAM changes.
- **S3** (`cloudtrail_bucket`, versioned, lifecycle-expired) is the durable archive.

After generating an alertable event:

1. Open the dashboard: `terraform output -raw cloudwatch_dashboard_url`
2. In **CloudWatch → Logs Insights**, select `/aws/cloudtrail/aws-security-alert-pipeline`,
   load a saved query, or run:
   ```
   fields @timestamp, eventName, userIdentity.arn, sourceIPAddress
   | filter eventName = "CreateSecurityGroup" or eventName = "DeleteSecurityGroup"
   | sort @timestamp desc
   ```

## Cost

At lab scale this is inexpensive:

| Component | Cost driver |
|---|---|
| CloudTrail management events | Free |
| S3 storage | Cents per GB per month, lifecycle-expired |
| SQS | Free tier covers lab volume |
| Lambda | Free tier covers lab volume |
| KMS | ~$1/month per key |
| CloudWatch Logs | Per GB ingested/stored |
| Logs Insights queries | Per GB scanned |
| AWS Budgets | Free |

CloudTrail data events are **not** enabled — they are the main cost risk.

## Security considerations

- No secrets in code: the Slack webhook lives in SSM `SecureString`.
- Customer-managed KMS key with a scoped key policy; queues and bucket encrypted at rest.
- Least-privilege IAM: the Lambda role can only read the alerts queue, decrypt with the
  project key, read the one SSM parameter and write its own logs.
- S3 public access fully blocked; bucket versioned; log file validation enabled on the trail.
- CloudWatch Logs group encrypted with the project key; queries return management events only.
- Queue policies restrict senders by `aws:SourceArn` / `aws:SourceAccount`.
- `force_destroy` is enabled on the bucket for easy lab teardown — review before production use.

## Cleanup

```bash
terraform destroy
```

The KMS key enters a 7-day deletion window. The S3 bucket is force-destroyed.

## Design notes and limitations

- **Why not GuardDuty?** GuardDuty is unavailable in the target account (SCP-managed deny).
  CloudTrail-driven detection is more portable and teaches the underlying mechanics.
- **Root sign-in detection** relies on CloudTrail console sign-in events, which are
  delivered with `detail-type` `AWS Console Sign In via CloudTrail`.
- Alert de-duplication, enrichment and severity tuning are intentionally left out of the
  first iteration — see the companion article for the reasoning and next steps.

## License

MIT — see [LICENSE](LICENSE).
