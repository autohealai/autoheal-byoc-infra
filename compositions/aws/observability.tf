# Observability: where the chart's collector sends Autoheal's own logs and
# metrics, and the identity it sends them with. Off by default, because the
# chart's collector then adds a root DaemonSet and a ClusterRole to the cluster.
# With observability.enabled we create
#
#   log group  /autoheal/<id>, encrypted with the logs key and kept for
#              observability.log_retention_days. The collector gateway writes
#              one stream per gateway pod.
#   workspace  an Amazon Managed Service for Prometheus workspace. The gateway
#              sends metrics to it with Prometheus remote write, signed with
#              SigV4.
#   role       collector, in identity.tf: the gateway's service account
#              (autoheal-collector-gateway) through EKS Pod Identity. It may
#              write to that log group and remote write to that workspace,
#              nothing else.
#
# existing_log_group_name and existing_prometheus_workspace_arn use a log group
# or workspace the customer already has. We then create none and grant the role
# on theirs. The addresses go to the chart in global.infra.observability, and
# the chart turns its collector on when it finds them.
#
# With runner_lb_enabled the runner load balancer also gets a 4318 listener for
# the gateway's OTLP/HTTP receiver (load-balancers.tf), where runners send their
# logs and metrics. With private_endpoints_enabled the VPC also gets the
# aps-workspaces endpoint (network.tf).
#
# With observability.enabled false (the default) we create none of this and
# write no global.infra.observability. The chart's collector then stays off unless the
# customer turns it on with destinations of their own.

locals {
  observability_enabled = var.observability.enabled

  create_log_group            = local.observability_enabled && var.existing_log_group_name == ""
  create_prometheus_workspace = local.observability_enabled && var.existing_prometheus_workspace_arn == ""

  log_group_name = var.existing_log_group_name != "" ? var.existing_log_group_name : "/autoheal/${local.id}"
  log_group_arn  = "arn:${local.partition}:logs:${var.region}:${var.account_id}:log-group:${local.log_group_name}"

  prometheus_workspace_arn = (
    var.existing_prometheus_workspace_arn != "" ? var.existing_prometheus_workspace_arn :
    one(aws_prometheus_workspace.this[*].arn)
  )
  # The workspace endpoint ends with a slash.
  prometheus_endpoint = (
    var.existing_prometheus_workspace_arn != "" ? one(data.aws_prometheus_workspace.existing[*].prometheus_endpoint) :
    one(aws_prometheus_workspace.this[*].prometheus_endpoint)
  )

  # global.infra.observability for the chart.
  observability_values = local.observability_enabled ? {
    logGroup                 = local.log_group_name
    prometheusRemoteWriteUrl = "${trimsuffix(local.prometheus_endpoint, "/")}/api/v1/remote_write"
  } : null
}

resource "aws_cloudwatch_log_group" "autoheal" {
  count = local.create_log_group ? 1 : 0

  name              = local.log_group_name
  retention_in_days = var.observability.log_retention_days
  kms_key_id        = local.kms_key_arns.logs

  tags = merge(var.tags, { Name = local.log_group_name })
}

resource "aws_prometheus_workspace" "this" {
  count = local.create_prometheus_workspace ? 1 : 0

  alias = local.id

  tags = merge(var.tags, { Name = local.id })
}

# A brought log group and workspace are read, so a wrong name or ARN stops the
# plan.
data "aws_cloudwatch_log_group" "existing" {
  count = local.observability_enabled && var.existing_log_group_name != "" ? 1 : 0

  name = var.existing_log_group_name
}

data "aws_prometheus_workspace" "existing" {
  count = local.observability_enabled && var.existing_prometheus_workspace_arn != "" ? 1 : 0

  workspace_id = split("/", var.existing_prometheus_workspace_arn)[1]
}

# The collector gateway's permissions. CloudWatch Logs encrypts with the logs
# key itself, so the role needs no KMS grant. The exporter creates its stream
# on first write.
data "aws_iam_policy_document" "collector" {
  count = local.observability_enabled ? 1 : 0

  statement {
    sid       = "WriteLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [local.log_group_arn, "${local.log_group_arn}:*"]
  }

  statement {
    sid       = "RemoteWriteMetrics"
    actions   = ["aps:RemoteWrite"]
    resources = [local.prometheus_workspace_arn]
  }
}
