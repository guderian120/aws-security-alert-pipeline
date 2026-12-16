resource "aws_cloudwatch_event_rule" "management_changes" {
  name        = local.mgmt_rule_name
  description = "High-risk CloudTrail management events"

  event_pattern = jsonencode({
    source        = var.alert_event_sources
    "detail-type" = ["AWS API Call via CloudTrail"]
    detail = {
      eventName = var.alert_event_names
    }
  })
}

resource "aws_cloudwatch_event_target" "management_changes" {
  rule = aws_cloudwatch_event_rule.management_changes.name
  arn  = aws_sqs_queue.alerts.arn

  depends_on = [aws_sqs_queue_policy.alerts]
}

resource "aws_cloudwatch_event_rule" "root_login" {
  count       = var.alert_on_root_login ? 1 : 0
  name        = local.root_rule_name
  description = "Root user console sign-in"

  event_pattern = jsonencode({
    "detail-type" = ["AWS Console Sign In via CloudTrail"]
    detail = {
      userIdentity = {
        type = ["Root"]
      }
    }
  })
}

resource "aws_cloudwatch_event_target" "root_login" {
  count = var.alert_on_root_login ? 1 : 0
  rule  = aws_cloudwatch_event_rule.root_login[0].name
  arn   = aws_sqs_queue.alerts.arn

  depends_on = [aws_sqs_queue_policy.alerts]
}
