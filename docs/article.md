# Your CloudTrail is a log, not an alarm: building a real-time security alert pipeline with EventBridge, SQS and Lambda

CloudTrail records almost everything that happens in an AWS account, but it does not tell
you when something dangerous happens. By the time someone opens the console and reads the
event history, a security group can already be open to `0.0.0.0/0`, a new access key can
be in use, or logging can be switched off.

This article builds a small, reproducible pipeline that closes that gap using only AWS
primitives: a CloudTrail trail, EventBridge rules, an encrypted SQS queue with a
dead-letter queue, a Lambda function that posts to Slack, S3 archival, a CloudWatch
dashboard and saved Logs Insights queries — all in Terraform.

It is written from a live deployment in an AWS project account in `eu-north-1` (December
2026). Every claim below was exercised against real resources.

## Why not GuardDuty?

GuardDuty is the obvious first answer for AWS threat detection, and it is a good service.
In this environment it was not an option: the account is governed by an Organizations SCP
that denies GuardDuty in every region, and the new AWS project experience does not enable
it by default. Activating advanced services there is an irreversible account-level
change, which is not something to do casually in a lab account.

That constraint turned into a useful exercise. CloudTrail is the source of truth every
account already has, and building the detection path yourself forces you to understand
what the events actually look like. The result is portable to any AWS account.

Two practical environment details matter if you follow along:

- The SCP in this account pins resources to `eu-north-1`; calls to `us-east-1` for regional
  services such as SQS, KMS, Lambda and EventBridge are denied. All resources are regional
  and deployed to the project's selected region.
- The account has no root user in the new AWS experience. The root-login rule is still
  implemented because the trail can record those events if the account ever has one.

## Architecture

```mermaid
flowchart LR
  ct[AWS CloudTrail trail] -->|management events| eb[EventBridge rules]
  eb -->|sqs:SendMessage| q[SQS alerts queue + DLQ]
  q -->|event source mapping| fn[Lambda slack-notifier]
  fn -->|GetParameter WithDecryption| ssm[SSM SecureString webhook]
  fn -->|HTTPS POST| slack[Slack incoming webhook]

  ct -->|log delivery| logs[CloudWatch Logs group]
  logs --> insights[Logs Insights saved queries + CloudWatch dashboard]

  ct -->|log delivery| s3[S3 bucket, SSE-KMS, versioned, lifecycle]
```

There is one source of truth and two independent consumers:

1. **Real-time alerting:** CloudTrail → EventBridge → SQS alerts queue → Lambda → Slack.
2. **Investigation and archive:** CloudTrail → CloudWatch Logs (dashboard and saved Logs
   Insights queries) and CloudTrail → S3 (durable archive with lifecycle expiry).

## What gets alerted on

The `management-changes` rule matches EventBridge events with
`detail-type = "AWS API Call via CloudTrail"`, an event source in `aws.ec2`, `aws.iam`,
`aws.s3`, `aws.cloudtrail` or `aws.kms`, and an `eventName` in an explicit allowlist
(see `variables.tf`). The list is grouped around actions an attacker or a mistaken change
would use:

- Security group ingress/egress edits, and create/delete.
- IAM access key creation, login-profile changes, and policy attachment or replacement.
- CloudTrail `StopLogging`, `DeleteTrail`, `UpdateTrail`, `PutEventSelectors`.
- S3 bucket policy, ACL and public-access-block changes.
- KMS key disable, scheduled deletion and key-policy changes.

A second rule, `root-login`, matches `AWS Console Sign In via CloudTrail` events where
`userIdentity.type = "Root"`. It is separate because the event shape is different; mixing
the two patterns into one rule would make neither of them precise.

The allowlist approach means the pipeline alerts on a known set of high-signal control
plane actions, not every API call. CloudTrail management events themselves are free;
everything else in the pipeline is cheap at lab scale.

## Design decisions

**A queue between EventBridge and Lambda.** EventBridge can invoke targets directly, but
an SQS queue gives retries, buffering during a Slack outage, and a dead-letter queue after
five failed receives. The Lambda event source mapping is configured with
`ReportBatchItemFailures`, and the handler returns only the failed message IDs, so one bad
message does not force the whole batch to be redelivered.

**A webhook in SSM Parameter Store.** The Slack webhook is a secret. Terraform accepts it
as a sensitive variable, stores it in an SSM `SecureString` parameter encrypted with the
project KMS key, and the Lambda reads it at runtime with `ssm:GetParameter` using
`WithDecryption`. The handler caches it in memory across warm invocations. One gotcha:
SSM rejects parameter names that start with `aws` or `ssm` as reserved. The default name
is therefore `/security-alert-pipeline/slack-webhook-url`, not `/aws/...`.

**One customer-managed KMS key.** The key encrypts S3, SQS, CloudWatch Logs and the SSM
parameter. Its key policy grants account-root administration, and scoped service
statements for CloudTrail, CloudWatch Logs (conditioned on the exact log-group encryption
context) and EventBridge (conditioned on `aws:SourceAccount`). SSE-KMS is on for the S3
bucket and SQS queues.

**A zero-dependency Lambda.** The handler uses Python 3.12 with `boto3` and `urllib` only,
formats the event into Slack Block Kit, labels severity (HIGH for a defined set of
high-risk event names and root console sign-ins, MEDIUM otherwise), and posts. No Slack
SDK or layer is needed, which keeps the deployment package tiny and auditable.

**Archive and investigation stay native.** S3 holds the full log history with versioning,
public-access block and lifecycle expiry. CloudWatch Logs holds 30 days for fast
operational queries, with six saved Logs Insights queries and a CloudWatch dashboard.

## Trying Elastic first, and dropping it

The original plan paired the alert path with an Elastic Cloud deployment: ship CloudTrail
through S3 notifications to an SQS queue and let Elastic's CloudTrail integration read
it. The AWS side of that path worked — S3 objects arrived, and the queue received
notification messages.

What did not work smoothly was the Elastic side. The integration UI exposed agent-based
credential options (direct access keys, temporary keys, shared credentials, instance or
pod IAM role). The agentless Identity Federation option was feature-gated and did not
appear. An agentless deployment also needs a managed agent path, while an agent-based
deployment needs a healthy enrolled Elastic Agent running the right integration policy.
After the static-key IAM user was created and the agent was live, the key had still never
been used and the queue kept growing; the integration was not attached to the policy the
agent ran. At that point the question was whether a blog demo about CloudTrail alerting
needed an external SIEM at all.

It does not. CloudWatch Logs Insights over the same trail answers the investigation
questions this lab cares about, and a dashboard can be created by Terraform alongside it.
Elastic was removed: the ingest queue, S3 notification and IAM user were destroyed, and
the native path replaced them. The trade-off is real — you lose SIEM correlation and
detection rules — but for a self-contained, reproducible lab it is a better fit. The
lesson is not that Elastic is bad; it is that external platforms add an authentication
and deployment layer that has to be working before the data path matters.

## Repository layout

```
.
├── versions.tf                 # Terraform + provider version pins
├── providers.tf                # AWS provider and default tags
├── variables.tf                # Detection scope, retention, Slack, budget
├── locals.tf                   # Derived names and ARNs
├── kms.tf                      # Customer-managed key + key policy
├── s3.tf                       # CloudTrail log bucket, policy, lifecycle
├── sqs.tf                      # Alerts queue, DLQ, queue policy
├── cloudtrail.tf               # Trail + CloudWatch Logs delivery
├── eventbridge.tf              # Detection rules and SQS targets
├── iam.tf                      # Lambda execution role + SSM parameter
├── lambda.tf                   # Lambda function, logs, event source mapping
├── cloudwatch.tf               # Dashboard + saved Logs Insights queries
├── budget.tf                   # Monthly AWS Budget with 80%/100% alerts
├── outputs.tf                  # Useful values after apply
├── lambda/slack_notifier/      # Handler source (no external dependencies)
├── docs/article.md             # This article
├── .github/workflows/ci.yml    # fmt / validate / tflint / checkov
└── terraform.tfvars.example
```

## Deploying it

Prerequisites: Terraform 1.10 or newer, AWS CLI v2, and a Slack incoming webhook for a
channel you can post to. For the new AWS experience, run `aws login` so the CLI has
temporary credentials; confirm the project's selected region before applying.

```bash
terraform init
cp terraform.tfvars.example terraform.tfvars
# Set slack_webhook_url (or pre-create the SSM SecureString yourself),
# and optionally budget_alert_email / monthly_budget_usd.
terraform plan
terraform apply
```

Then use the outputs:

- `cloudtrail_bucket`, `cloudtrail_trail_arn`, `kms_key_arn`
- `alerts_queue_url`
- `slack_notifier_function_name`, `slack_webhook_parameter_name`
- `cloudwatch_dashboard_url`, `cloudtrail_log_group_name`
- `monthly_budget_name`

## Validating the alert path

Generate two harmless but alertable CloudTrail management events — create and delete a
security group:

```bash
aws ec2 create-security-group --group-name alert-pipeline-test \
  --description "test event for the alert pipeline" --region eu-north-1
aws ec2 delete-security-group --group-name alert-pipeline-test --region eu-north-1
```

Result in the live run: two Slack alerts arrived within seconds, one for
`CreateSecurityGroup` and one for `DeleteSecurityGroup`. The Lambda logs showed a
successful send and Slack HTTP 200 for each, the alerts queue drained, and the alerts DLQ
stayed empty.

If an alert does not arrive, watch the Lambda logs and check the DLQ:

```bash
aws logs tail /aws/lambda/aws-security-alert-pipeline-slack-notifier --follow
aws sqs receive-message --queue-url <alerts-dlq-url>
```

## Validating investigation

The same events are visible in CloudWatch Logs Insights. A query run after deployment
returned `Complete` with one `CreateSecurityGroup` and one `DeleteSecurityGroup` event in
the last three days:

```
filter eventName = "CreateSecurityGroup" or eventName = "DeleteSecurityGroup"
| stats count() as events by eventName
```

A broader query (`stats count() as events by eventName | sort events desc | limit 20`)
showed the administrative activity from building the lab — KMS `Decrypt` and
`GenerateDataKey`, `AssumeRole`, and similar — which is a useful reminder that the trail
is recording your own Terraform work too.

Open the dashboard with:

```bash
terraform output -raw cloudwatch_dashboard_url
```

The dashboard (`aws-security-alert-pipeline-security`) contains Live Logs Insights widgets
for top event names, event volume in 5-minute bins, top source IPs, denied/failed calls,
root activity, console logins, security-group changes and IAM changes, plus metric
widgets for alerts queue depth, Slack notifier invocations/errors and the number of
archived S3 objects. Six matching Logs Insights queries are saved in the console for
ad-hoc use.

One thing to know when looking at the dashboard before any data has arrived: it can show
`Could not locate field: cloud.region`. That is not a broken dashboard. The field only
exists in the index after the first `aws.cloudtrail` document is ingested, so the fix is
to verify the trail delivery and wait for events, not to edit the widget.

## Cost

At lab scale the pipeline is dominated by fixed and query costs, not traffic:

| Component | Cost driver |
|---|---|
| CloudTrail management events | Free |
| S3 storage | Cents per GB per month, lifecycle-expired after 365 days |
| SQS | Free tier covers lab volume |
| Lambda | Free tier covers lab volume |
| KMS | About 1 USD per key per month |
| CloudWatch Logs | Per GB ingested and stored, 30-day retention |
| Logs Insights queries | Per GB scanned |
| AWS Budgets | Free |

A monthly budget of 10 USD with alerts at 80% actual and 100% forecasted is created by
`budget.tf` when `budget_alert_email` is set. Confirm the subscription email after apply.

CloudTrail data events are not enabled; they are the main cost risk if turned on.

## Security notes and limitations

- No long-lived AWS credentials are created by the pipeline. The Lambda has its own IAM
  execution role limited to reading the alerts queue, decrypting with the project key,
  reading the one SSM parameter and writing its own logs.
- The Slack webhook is encrypted at rest in SSM, but remember that Terraform state can
  contain its value. Protect the state file and `terraform.tfvars` as secrets.
- S3 public access is fully blocked, the bucket is versioned, and the trail has log file
  validation enabled.
- Queue policies restrict service senders by `aws:SourceArn` and `aws:SourceAccount`.
- This is a first iteration: there is no alert de-duplication, enrichment or severity
  escalation, and SQS/Lambda delivery is at-least-once, so a retried message can produce a
  duplicate Slack post.
- The trail is single-region (`eu-north-1`). A multi-region account should review whether
  the trail should be multi-region and how that interacts with the SCP region constraint.

## Cleanup

```bash
terraform destroy
```

The S3 bucket is force-destroyed for the lab, and the KMS key enters its 7-day deletion
window. Remove the Slack webhook when the lab is torn down.

The complete configuration is in the repository:
https://github.com/guderian120/aws-security-alert-pipeline
