# Observability: where the chart's collector sends Autoheal's own logs and
# metrics, and the identity it sends them with. Off by default, because the
# chart's collector then adds a root DaemonSet and a ClusterRole to the cluster.
# With observability.enabled we create
#
#   log group  /autoheal/<id>, encrypted with the logs key and kept for
#              observability.log_retention_days, or log_retention_days when
#              that is not set. The collector gateway writes one stream per
#              gateway pod.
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
# the chart turns its collector on when it finds them. With
# private_endpoints_enabled the VPC also gets the logs and aps-workspaces
# endpoints (network.tf).
#
# Turning observability.enabled off deletes the log group and the workspace we
# created, with everything in them. observability.deletion_protection_enabled
# (default true) makes AWS refuse to delete the log group, which stops the
# apply before the workspace goes too. To turn observability off, first apply
# with deletion_protection_enabled = false, then with enabled = false.
#
# With observability.enabled false (the default) we create none of this and
# write no global.infra.observability. The chart's collector then stays off
# unless the customer turns it on with destinations of their own.

locals {
  observability_enabled = var.observability.enabled

  bring_log_group             = local.observability_enabled && var.existing_log_group_name != ""
  bring_prometheus_workspace  = local.observability_enabled && var.existing_prometheus_workspace_arn != ""
  create_log_group            = local.observability_enabled && !local.bring_log_group
  create_prometheus_workspace = local.observability_enabled && !local.bring_prometheus_workspace

  log_group_name = local.bring_log_group ? var.existing_log_group_name : "/autoheal/${local.id}"
  # Without the trailing :* some provider versions add. The policy adds it back
  # for the streams.
  log_group_arn = local.observability_enabled ? trimsuffix(
    local.bring_log_group ? data.aws_cloudwatch_log_group.existing[0].arn : aws_cloudwatch_log_group.autoheal[0].arn,
    ":*",
  ) : null

  prometheus_workspace_arn = local.observability_enabled ? (
    local.bring_prometheus_workspace ? data.aws_prometheus_workspace.existing[0].arn : aws_prometheus_workspace.this[0].arn
  ) : null
  # The workspace endpoint ends with a slash.
  prometheus_endpoint = local.observability_enabled ? trimsuffix(
    local.bring_prometheus_workspace ? data.aws_prometheus_workspace.existing[0].prometheus_endpoint : aws_prometheus_workspace.this[0].prometheus_endpoint,
    "/",
  ) : null

  # global.infra.observability for the chart.
  observability_values = local.observability_enabled ? {
    logGroup                 = local.log_group_name
    prometheusRemoteWriteUrl = "${local.prometheus_endpoint}/api/v1/remote_write"
  } : null
}

resource "aws_cloudwatch_log_group" "autoheal" {
  count = local.create_log_group ? 1 : 0

  name                        = local.log_group_name
  retention_in_days           = coalesce(var.observability.log_retention_days, var.log_retention_days)
  kms_key_id                  = local.kms_key_arns.logs
  deletion_protection_enabled = var.observability.deletion_protection_enabled

  tags = merge(var.tags, { Name = local.log_group_name })

  # Destroyed before the workspace, so a protected log group stops the apply
  # before the workspace and its metrics are deleted. Prometheus workspaces have
  # no deletion protection of their own.
  depends_on = [aws_prometheus_workspace.this]
}

resource "aws_prometheus_workspace" "this" {
  count = local.create_prometheus_workspace ? 1 : 0

  alias = local.id

  tags = merge(var.tags, { Name = local.id })
}

# A brought log group and workspace are read, so a wrong name or ARN stops the
# plan.
data "aws_cloudwatch_log_group" "existing" {
  count = local.bring_log_group ? 1 : 0

  name = var.existing_log_group_name
}

data "aws_prometheus_workspace" "existing" {
  count = local.bring_prometheus_workspace ? 1 : 0

  workspace_id = split("/", var.existing_prometheus_workspace_arn)[1]

  lifecycle {
    # Checked before the read, so a workspace in another region or account
    # gets this message instead of a bare "not found".
    precondition {
      condition = (
        split(":", var.existing_prometheus_workspace_arn)[3] == var.region &&
        split(":", var.existing_prometheus_workspace_arn)[4] == var.account_id
      )
      error_message = "existing_prometheus_workspace_arn must be in region ${var.region} and account ${var.account_id}. The collector role is granted remote write on that workspace and the composition reads it with this account's credentials."
    }
  }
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
