# Workload identities: one IAM role per chart workload group, bound to the
# chart's service accounts through EKS Pod Identity. No pod uses the node role
# (IMDS hop limit 1) and no long-lived AWS key exists anywhere.
#
#   secrets        autoheal-hooks, the secrets-sync hook Job and CronJob. Reads
#                  the install secrets (<secrets_prefix>*) through the Secrets
#                  Store CSI driver and decrypts them with the secrets key.
#   api_server     api-server-go. Reads and writes the buckets, keeps the tenant
#                  bucket's versioning and lifecycle rules, and manages the
#                  runtime secrets under <runtime_secrets_prefix>/. Bedrock when
#                  bedrock_access_enabled.
#   agents_worker  agents-py-http and agents-py-worker. Read and write the
#                  buckets. Bedrock when bedrock_access_enabled.
#   collector      autoheal-collector-gateway, with observability.enabled.
#                  Writes to the Autoheal log group and remote writes to the
#                  Prometheus workspace (observability.tf).
#   lb_controller  kube-system/aws-load-balancer-controller, with the edge or
#                  the runner load balancer, when we create the cluster
#                  (create_load_balancer_controller_role). Registers pod IPs in
#                  those load balancers' target groups only.
#
# With create_pod_identity_associations = false the roles are still created and
# the required_role_assignments output lists the associations to make.

locals {
  sa_namespace = var.service_accounts.namespace

  bedrock_resource_arns = length(var.bedrock_resource_arns) > 0 ? var.bedrock_resource_arns : [
    "arn:${local.partition}:bedrock:*::foundation-model/*",
    "arn:${local.partition}:bedrock:*:${var.account_id}:inference-profile/*",
    "arn:${local.partition}:bedrock:*:${var.account_id}:application-inference-profile/*",
  ]

  # Inline policies per role. Keys are static so the module's for_each is known
  # at plan time; the policy text may not be. The modules and the
  # required_role_policies output both read workload_inline_policies, so a role
  # we create and one a central team creates get the same permissions.
  bedrock_policy = { for k, v in { bedrock = data.aws_iam_policy_document.bedrock.json } : k => v if var.bedrock_access_enabled }

  workload_inline_policies = merge({
    secrets = {
      secrets = data.aws_iam_policy_document.secrets_read.json
    }
    api_server = merge(
      {
        storage         = data.aws_iam_policy_document.storage.json
        tenant-bucket   = data.aws_iam_policy_document.tenant_bucket.json
        runtime-secrets = data.aws_iam_policy_document.runtime_secrets.json
      },
      local.bedrock_policy,
    )
    agents_worker = merge(
      { storage = data.aws_iam_policy_document.storage.json },
      local.bedrock_policy,
    )
  }, local.collector_inline_policies)
  collector_inline_policies = { for k, v in {
    collector = { observability = one(data.aws_iam_policy_document.collector[*].json) }
  } : k => v if local.observability_enabled }

  # Workload roles a central team created (existing_*_role_arn), keyed like
  # workload_inline_policies.
  brought_role_arns = { for k, v in {
    secrets       = var.existing_secrets_role_arn
    api_server    = var.existing_api_server_role_arn
    agents_worker = var.existing_agents_worker_role_arn
    collector     = var.existing_collector_role_arn
  } : k => v if v != "" }
}

# --- Policy documents ---------------------------------------------------------

data "aws_iam_policy_document" "secrets_read" {
  statement {
    sid       = "ReadInstallSecrets"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = ["${local.secret_arn_base}${local.secrets_prefix}*"]
  }

  statement {
    sid       = "DecryptInstallSecrets"
    actions   = ["kms:Decrypt"]
    resources = [local.kms_key_arns.secrets]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["secretsmanager.${var.region}.${local.dns_suffix}"]
    }
  }
}

# Object access to the attachments, artifacts and tenant buckets, shared by
# api-server-go and the agents services.
data "aws_iam_policy_document" "storage" {
  statement {
    sid = "ListBuckets"
    actions = [
      "s3:ListBucket",
      "s3:ListBucketVersions",
      "s3:ListBucketMultipartUploads",
      "s3:GetBucketLocation",
    ]
    resources = values(local.bucket_arns)
  }

  statement {
    sid = "ReadWriteObjects"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:DeleteObjectVersion",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ]
    resources = [for arn in values(local.bucket_arns) : "${arn}/*"]
  }

  statement {
    sid       = "UseStorageKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [local.kms_key_arns.storage]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.region}.${local.dns_suffix}"]
    }
  }
}

# api-server-go only. It tags the tool outputs it writes in the tenant bucket
# (lifecycle=auto-expire), and a PutObject with tags needs s3:PutObjectTagging.
#
# The chart's migration Job (api-server provision-tenant-buckets) turns
# versioning on in the tenant bucket and merges the Git Registry and tool
# output lifecycle rules into the ones it has. With create_tenant_bucket = false
# it also creates the bucket, with SSE-S3 and the public access block.
data "aws_iam_policy_document" "tenant_bucket" {
  statement {
    sid = "KeepTenantBucket"
    actions = concat(
      [
        "s3:GetBucketVersioning",
        "s3:PutBucketVersioning",
        "s3:GetLifecycleConfiguration",
        "s3:PutLifecycleConfiguration",
      ],
      var.create_tenant_bucket ? [] : [
        "s3:CreateBucket",
        "s3:PutEncryptionConfiguration",
        "s3:PutBucketPublicAccessBlock",
      ],
    )
    resources = [local.bucket_arns.tenant]
  }

  statement {
    sid       = "TagToolOutputs"
    actions   = ["s3:PutObjectTagging"]
    resources = ["${local.bucket_arns.tenant}/*"]
  }
}

# Runtime secrets: the integration credentials users enter. Names are
# <runtime_secrets_prefix>/tenants/<tenant>/..., default key aws/secretsmanager.
# ListSecrets has no resource-level scope.
data "aws_iam_policy_document" "runtime_secrets" {
  statement {
    sid = "ManageRuntimeSecrets"
    actions = [
      "secretsmanager:CreateSecret",
      "secretsmanager:GetSecretValue",
      "secretsmanager:PutSecretValue",
      "secretsmanager:UpdateSecret",
      "secretsmanager:DescribeSecret",
      "secretsmanager:DeleteSecret",
      "secretsmanager:RestoreSecret",
      "secretsmanager:TagResource",
    ]
    resources = ["${local.secret_arn_base}${local.runtime_secrets_prefix}/*"]
  }

  statement {
    sid       = "ListSecrets"
    actions   = ["secretsmanager:ListSecrets"]
    resources = ["*"]
  }
}

data "aws_iam_policy_document" "bedrock" {
  statement {
    sid       = "InvokeModels"
    actions   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
    resources = local.bedrock_resource_arns
  }
}

# The controller only reconciles the chart's TargetGroupBindings: it reads load
# balancer and network state and registers pod IPs in our target groups. It
# cannot create or change load balancers or security groups. Read only with the
# role, so the target group list is never empty.
data "aws_iam_policy_document" "lb_controller" {
  count = local.create_lb_controller_role ? 1 : 0

  #trivy:ignore:AVD-AWS-0057 Describe calls have no resource-level scope.
  statement {
    sid = "Describe"
    actions = [
      "elasticloadbalancing:Describe*",
      "ec2:Describe*",
      "ec2:GetSecurityGroupsForVpc",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "RegisterTargets"
    actions   = ["elasticloadbalancing:RegisterTargets", "elasticloadbalancing:DeregisterTargets"]
    resources = values(local.target_group_arns)
  }
}

# --- Roles --------------------------------------------------------------------

module "secrets_identity" {
  source = "../../modules/aws/pod-identity"

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["secrets"]
  tags        = var.tags

  cluster_name             = local.cluster_name
  associations             = [for sa in var.service_accounts.secrets : { namespace = local.sa_namespace, service_account = sa }]
  association_enabled      = var.create_pod_identity_associations
  permissions_boundary_arn = var.iam_permissions_boundary_arn
  existing_role_arn        = var.existing_secrets_role_arn

  inline_policies = local.workload_inline_policies.secrets
}

module "api_server_identity" {
  source = "../../modules/aws/pod-identity"

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["api-server"]
  tags        = var.tags

  cluster_name             = local.cluster_name
  associations             = [for sa in var.service_accounts.api_server : { namespace = local.sa_namespace, service_account = sa }]
  association_enabled      = var.create_pod_identity_associations
  permissions_boundary_arn = var.iam_permissions_boundary_arn
  existing_role_arn        = var.existing_api_server_role_arn

  inline_policies = local.workload_inline_policies.api_server
}

module "agents_worker_identity" {
  source = "../../modules/aws/pod-identity"

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["agents-worker"]
  tags        = var.tags

  cluster_name             = local.cluster_name
  associations             = [for sa in var.service_accounts.agents_worker : { namespace = local.sa_namespace, service_account = sa }]
  association_enabled      = var.create_pod_identity_associations
  permissions_boundary_arn = var.iam_permissions_boundary_arn
  existing_role_arn        = var.existing_agents_worker_role_arn

  inline_policies = local.workload_inline_policies.agents_worker
}

module "collector_identity" {
  source = "../../modules/aws/pod-identity"
  count  = local.observability_enabled ? 1 : 0

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["collector"]
  tags        = var.tags

  cluster_name             = local.cluster_name
  associations             = [for sa in var.service_accounts.collector : { namespace = local.sa_namespace, service_account = sa }]
  association_enabled      = var.create_pod_identity_associations
  permissions_boundary_arn = var.iam_permissions_boundary_arn
  existing_role_arn        = var.existing_collector_role_arn

  inline_policies = lookup(local.workload_inline_policies, "collector", {})
}

module "lb_controller_identity" {
  source = "../../modules/aws/pod-identity"
  count  = local.create_lb_controller_role ? 1 : 0

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["lb-controller"]
  tags        = var.tags

  cluster_name             = local.cluster_name
  associations             = [{ namespace = "kube-system", service_account = "aws-load-balancer-controller" }]
  association_enabled      = var.create_pod_identity_associations
  permissions_boundary_arn = var.iam_permissions_boundary_arn

  inline_policies = {
    lb-controller = data.aws_iam_policy_document.lb_controller[0].json
  }
}

locals {
  # Pod Identity trust policy for a role an external team creates for us: only
  # the EKS Pod Identity service, for this cluster in this account, may assume it.
  pod_identity_trust_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EksPodIdentityAssume"
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        ArnEquals    = { "aws:SourceArn" = "arn:${local.partition}:eks:${var.region}:${var.account_id}:cluster/${local.cluster_name}" }
      }
    }]
  })

  # What an external team must put on each role when they create it instead of
  # us (existing_*_role_arn set). The trust policy and the inline policies, as
  # ready-to-attach JSON, plus the service accounts the role is for.
  required_role_policies = {
    for k, policies in local.workload_inline_policies : k => {
      service_accounts = [for sa in var.service_accounts[k] : "${local.sa_namespace}/${sa}"]
      trust_policy     = local.pod_identity_trust_policy
      inline_policies  = policies
    }
  }

  # Associations an administrator must create when we may not.
  role_bindings = concat(
    [for sa in var.service_accounts.secrets : { ns = local.sa_namespace, sa = sa, role = module.secrets_identity.role_arn }],
    [for sa in var.service_accounts.api_server : { ns = local.sa_namespace, sa = sa, role = module.api_server_identity.role_arn }],
    [for sa in var.service_accounts.agents_worker : { ns = local.sa_namespace, sa = sa, role = module.agents_worker_identity.role_arn }],
    flatten([for m in module.collector_identity : [for sa in var.service_accounts.collector : { ns = local.sa_namespace, sa = sa, role = m.role_arn }]]),
    [for m in module.lb_controller_identity : { ns = "kube-system", sa = "aws-load-balancer-controller", role = m.role_arn }],
  )
}
