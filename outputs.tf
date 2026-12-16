output "cloudtrail_bucket" {
  description = "S3 bucket receiving CloudTrail logs."
  value       = aws_s3_bucket.cloudtrail.id
}

output "cloudtrail_trail_arn" {
  description = "ARN of the CloudTrail trail."
  value       = aws_cloudtrail.this.arn
}

output "alerts_queue_url" {
  description = "SQS queue URL for real-time Slack alerts."
  value       = aws_sqs_queue.alerts.id
}

output "slack_notifier_function_name" {
  description = "Name of the Slack notifier Lambda function."
  value       = aws_lambda_function.slack_notifier.function_name
}

output "slack_webhook_parameter_name" {
  description = "SSM Parameter Store name holding the Slack webhook."
  value       = local.slack_param_name
}

output "kms_key_arn" {
  description = "ARN of the project KMS key."
  value       = aws_kms_key.this.arn
}

output "cloudwatch_dashboard_name" {
  description = "Name of the CloudTrail security CloudWatch dashboard."
  value       = aws_cloudwatch_dashboard.this.dashboard_name
}

output "cloudwatch_dashboard_url" {
  description = "Console URL for the CloudTrail security CloudWatch dashboard."
  value       = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards:name=${aws_cloudwatch_dashboard.this.dashboard_name}"
}

output "cloudtrail_log_group_name" {
  description = "CloudWatch Logs group receiving CloudTrail events (for Logs Insights)."
  value       = local.log_group_name
}

output "monthly_budget_name" {
  description = "Name of the monthly AWS Budget (null if budget_alert_email is empty)."
  value       = try(aws_budgets_budget.monthly[0].name, null)
}
