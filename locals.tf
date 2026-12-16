data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  trail_name       = "${var.project_name}-trail"
  trail_arn        = "arn:${local.partition}:cloudtrail:${var.aws_region}:${local.account_id}:trail/${local.trail_name}"
  bucket_name      = "${var.project_name}-cloudtrail-${local.account_id}"
  log_group_name   = "/aws/cloudtrail/${var.project_name}"
  lambda_log_group = "/aws/lambda/${var.project_name}-slack-notifier"

  mgmt_rule_name = "${var.project_name}-management-changes"
  mgmt_rule_arn  = "arn:${local.partition}:events:${var.aws_region}:${local.account_id}:rule/${local.mgmt_rule_name}"

  root_rule_name = "${var.project_name}-root-login"
  root_rule_arn  = "arn:${local.partition}:events:${var.aws_region}:${local.account_id}:rule/${local.root_rule_name}"

  slack_param_name = startswith(var.slack_webhook_param_name, "/") ? var.slack_webhook_param_name : "/${var.slack_webhook_param_name}"

}
