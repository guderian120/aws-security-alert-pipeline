locals {
  insights_queries = {
    top_event_names = "stats count() as events by eventName | sort events desc | limit 20"
    top_source_ips  = "stats count() as events by sourceIPAddress | sort events desc | limit 20"
    top_users       = "stats count() as events by userIdentity.arn | sort events desc | limit 20"
    event_timeline  = "stats count() as events by bin(5m)"
    denied_events   = "filter ispresent(errorCode) | stats count() as events by eventSource, eventName, errorCode | sort events desc | limit 25"
    root_activity   = "filter userIdentity.type = \"Root\" | fields @timestamp, eventName, eventSource, sourceIPAddress, awsRegion | sort @timestamp desc | limit 50"
    console_logins  = "filter eventName = \"ConsoleLogin\" | fields @timestamp, userIdentity.arn, sourceIPAddress, responseElements.ConsoleLogin, additionalEventData.MFAUsed | sort @timestamp desc | limit 50"
    sg_changes      = "filter eventName like /SecurityGroup/ | fields @timestamp, eventName, userIdentity.arn, sourceIPAddress, requestParameters | sort @timestamp desc | limit 50"
    iam_changes     = "filter eventSource = \"iam.amazonaws.com\" and eventName in [\"CreateUser\", \"DeleteUser\", \"CreateAccessKey\", \"UpdateAccessKey\", \"AttachUserPolicy\", \"PutUserPolicy\", \"CreateLoginProfile\", \"UpdateLoginProfile\"] | fields @timestamp, eventName, userIdentity.arn, sourceIPAddress, requestParameters | sort @timestamp desc | limit 50"
  }

  insights_query_definitions = {
    "Top event names"   = local.insights_queries.top_event_names
    "Denied and failed" = local.insights_queries.denied_events
    "Root activity"     = local.insights_queries.root_activity
    "Console logins"    = local.insights_queries.console_logins
    "Security groups"   = local.insights_queries.sg_changes
    "IAM changes"       = local.insights_queries.iam_changes
  }
}

resource "aws_cloudwatch_query_definition" "this" {
  for_each = local.insights_query_definitions

  name            = "${var.project_name} - ${each.key}"
  log_group_names = [local.log_group_name]
  query_string    = each.value
}

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = "${var.project_name}-security"

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "text"
        x      = 0
        y      = 0
        width  = 24
        height = 2
        properties = {
          markdown = "# CloudTrail security overview\nReal-time alerts flow through EventBridge → SQS → Lambda → Slack. This dashboard answers *what happened* using CloudWatch Logs Insights over the same trail."
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 2
        width  = 12
        height = 6
        properties = {
          title  = "Top event names"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.top_event_names}"
        }
      },
      {
        type   = "log"
        x      = 12
        y      = 2
        width  = 12
        height = 6
        properties = {
          title  = "Event volume (5 min)"
          region = var.aws_region
          view   = "bar"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.event_timeline}"
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 8
        width  = 12
        height = 6
        properties = {
          title  = "Top source IPs"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.top_source_ips}"
        }
      },
      {
        type   = "log"
        x      = 12
        y      = 8
        width  = 12
        height = 6
        properties = {
          title  = "Denied and failed calls"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.denied_events}"
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 14
        width  = 12
        height = 6
        properties = {
          title  = "Root activity"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.root_activity}"
        }
      },
      {
        type   = "log"
        x      = 12
        y      = 14
        width  = 12
        height = 6
        properties = {
          title  = "Console logins"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.console_logins}"
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 20
        width  = 8
        height = 6
        properties = {
          title  = "Archived CloudTrail objects (S3)"
          region = var.aws_region
          view   = "timeSeries"
          stat   = "Average"
          period = 86400
          metrics = [
            ["AWS/S3", "NumberOfObjects", "BucketName", local.bucket_name, "StorageType", "StandardStorage"]
          ]
        }
      },
      {
        type   = "metric"
        x      = 8
        y      = 20
        width  = 8
        height = 6
        properties = {
          title  = "Alerts queue backlog"
          region = var.aws_region
          view   = "timeSeries"
          stat   = "Maximum"
          period = 300
          metrics = [
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", "${var.project_name}-alerts"]
          ]
        }
      },
      {
        type   = "metric"
        x      = 16
        y      = 20
        width  = 8
        height = 6
        properties = {
          title  = "Slack notifier"
          region = var.aws_region
          view   = "timeSeries"
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/Lambda", "Invocations", "FunctionName", "${var.project_name}-slack-notifier", { label = "Invocations" }],
            ["AWS/Lambda", "Errors", "FunctionName", "${var.project_name}-slack-notifier", { label = "Errors" }]
          ]
        }
      },
      {
        type   = "log"
        x      = 0
        y      = 26
        width  = 12
        height = 6
        properties = {
          title  = "Security group changes"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.sg_changes}"
        }
      },
      {
        type   = "log"
        x      = 12
        y      = 26
        width  = 12
        height = 6
        properties = {
          title  = "IAM changes"
          region = var.aws_region
          view   = "table"
          query  = "SOURCE '${local.log_group_name}' | ${local.insights_queries.iam_changes}"
        }
      },
    ]
  })
}
