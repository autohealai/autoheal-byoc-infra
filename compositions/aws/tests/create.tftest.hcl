# Case 1: we create everything. Runs a real plan against mocked providers, so no
# account is touched. Covers the hand-off values, the names, each edge mode, the
# DNS records and their listing, and the optional blocks.
#
# Under a mocked provider, data sources return the defaults below and created
# resources have unknown computed attributes at plan time, so the assertions use
# values the plan knows: inputs, names and counts.

mock_provider "aws" {
  mock_data "aws_partition" {
    defaults = { partition = "aws", dns_suffix = "amazonaws.com", reverse_dns_prefix = "com.amazonaws" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012", arn = "arn:aws:iam::123456789012:role/deployer", user_id = "AROAEXAMPLE:deployer" }
  }
  mock_data "aws_region" {
    defaults = { name = "us-west-2", region = "us-west-2" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}", minified_json = "{}" }
  }
  mock_data "aws_vpc_endpoint_service" {
    defaults = {
      service_name       = "com.amazonaws.us-west-2.s3"
      availability_zones = ["us-west-2a", "us-west-2b", "us-west-2c"]
    }
  }
  mock_data "aws_eks_addon_version" {
    defaults = { version = "v1.0.0-eksbuild.1" }
  }
  mock_data "aws_route53_zone" {
    defaults = { name = "acme.example." }
  }

  # OpenTofu fills computed attributes with random strings at plan time, and the
  # modules and the provider reject them where they check an AWS ID or ARN. These
  # defaults give each created resource a well-formed one, and the EKS cluster the
  # CA and OIDC issuer the eks module indexes into (OpenTofu mocks a block as one
  # object). Terraform keeps them unknown until apply.
  mock_resource "aws_vpc" {
    defaults = { id = "vpc-0123456789abcdef0" }
  }
  mock_resource "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:us-west-2:123456789012:key/1234abcd-12ab-44cd-a6ef-1234567890ab" }
  }
  mock_resource "aws_iam_policy" {
    defaults = { arn = "arn:aws:iam::123456789012:policy/acme-prod-autoheal" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/acme-prod-autoheal" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:123456789012:log-group:acme-prod-autoheal" }
  }
  mock_resource "aws_eks_cluster" {
    defaults = {
      vpc_config            = { vpc_id = "vpc-0123456789abcdef0" }
      certificate_authority = [{ data = "Q0E=" }]
      identity              = [{ oidc = [{ issuer = "https://oidc.eks.us-west-2.amazonaws.com/id/ABCDEF" }] }]
    }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:123456789012:loadbalancer/net/acme-prod-autoheal-edge/0123456789abcdef" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:123456789012:targetgroup/acme-prod-autoheal-edge/0123456789abcdef" }
  }
  mock_resource "aws_prometheus_workspace" {
    defaults = {
      arn                 = "arn:aws:aps:us-west-2:123456789012:workspace/ws-01234567-89ab-cdef-0123-456789abcdef"
      prometheus_endpoint = "https://aps-workspaces.us-west-2.amazonaws.com/workspaces/ws-01234567-89ab-cdef-0123-456789abcdef/"
    }
  }
}

mock_provider "random" {
  mock_resource "random_password" {
    defaults = { result = "mock-password-0123456789" }
  }
}

variables {
  namespace            = "acme"
  environment          = "prod"
  account_id           = "123456789012"
  region               = "us-west-2"
  hostname             = "autoheal.acme.example"
  availability_zones   = ["us-west-2a", "us-west-2b", "us-west-2c"]
  existing_dns_zone_id = "Z0123456789ABCDEFGHIJ"
}

run "everything_created" {
  command = plan

  assert {
    condition = (
      output.autoheal_values.global.infra.version == "3.2.0" &&
      output.autoheal_values.global.infra.cloud == "aws" &&
      output.autoheal_values.global.infra.region == "us-west-2"
    )
    error_message = "global.infra header is wrong."
  }

  assert {
    condition = output.autoheal_values.global.infra.hosts == {
      app     = "autoheal.acme.example"
      auth    = "auth.autoheal.acme.example"
      authApp = "auth-app.autoheal.acme.example"
    }
    error_message = "Hostnames are wrong."
  }

  assert {
    condition = (
      output.autoheal_values.global.infra.secretsManager.prefix == "acme-prod-autoheal/" &&
      output.autoheal_values.global.infra.runtimeSecrets == { kind = "awssecretsmanager", region = "us-west-2", prefix = "acme-prod-autoheal-runtime" }
    )
    error_message = "Secrets Manager prefixes are wrong."
  }

  assert {
    condition = (
      output.autoheal_values.global.infra.objectStore.kind == "s3" &&
      output.autoheal_values.global.infra.objectStore.bucket == "acme-prod-autoheal-attachments" &&
      output.autoheal_values.global.infra.objectStore.artifactsBucket == "acme-prod-autoheal-artifacts" &&
      output.autoheal_values.global.infra.objectStore.tenantBucketPrefix == "acme-prod-autoheal-" &&
      output.autoheal_values.global.infra.objectStore.tenantBucket == "acme-prod-autoheal-00000000-0000-0000-0000-000000000001"
    )
    error_message = "objectStore is wrong."
  }

  assert {
    condition = (
      length(module.tenant_bucket) == 1 &&
      local.tenant_bucket == "acme-prod-autoheal-00000000-0000-0000-0000-000000000001"
    )
    error_message = "The tenant bucket should be created with the default tenant ID."
  }

  assert {
    condition = (
      local.bucket_arns.tenant == "arn:aws:s3:::acme-prod-autoheal-00000000-0000-0000-0000-000000000001" &&
      !contains(one([for s in data.aws_iam_policy_document.tenant_bucket.statement : s.actions if s.sid == "KeepTenantBucket"]), "s3:CreateBucket")
    )
    error_message = "With a tenant bucket we create, the roles should reach it by its exact ARN and not create buckets."
  }

  # Statements are picked by sid, so a reorder cannot make these pass by
  # checking the wrong one: one() of an empty list is null, and contains fails.
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.tenant_bucket.statement : s.actions if s.sid == "TagToolOutputs"]) == toset(["s3:PutObjectTagging"]) &&
      one([for s in data.aws_iam_policy_document.tenant_bucket.statement : s.resources if s.sid == "TagToolOutputs"]) == toset(["arn:aws:s3:::acme-prod-autoheal-00000000-0000-0000-0000-000000000001/*"]) &&
      !contains(one([for s in data.aws_iam_policy_document.storage.statement : s.actions if s.sid == "ReadWriteObjects"]), "s3:PutObjectTagging")
    )
    error_message = "Only api-server-go tags objects (tool outputs), so s3:PutObjectTagging is on the tenant bucket's objects in the api-server policy, not in the shared storage policy."
  }

  assert {
    condition = (
      output.autoheal_values.global.infra.database.port == 5432 &&
      output.autoheal_values.global.infra.database.adminPasswordVaultEntry == "postgres-admin-password" &&
      contains(keys(output.autoheal_values.global.infra), "redis")
    )
    error_message = "database or redis facts are wrong."
  }

  assert {
    condition     = toset(keys(output.autoheal_values.global.infra.targetGroups)) == toset(["edgeHttps", "edgeHttp"])
    error_message = "loadbalancer mode needs the edge target groups."
  }

  assert {
    condition = (
      output.autoheal_values.global.addons.install == false &&
      output.autoheal_values.global.secrets.mode == "keyvault-csi" &&
      output.autoheal_values.global.edge == { mode = "loadbalancer" } &&
      !contains(keys(output.autoheal_values.global), "imageRegistry") &&
      !contains(keys(output.autoheal_values.global), "llm")
    )
    error_message = "Suggestions are wrong."
  }

  assert {
    condition = (
      length(module.vpc) == 1 && length(module.eks) == 1 && length(module.postgres) == 1 &&
      length(module.redis) == 1 && length(module.kms) == 5 && length(module.ecr) == 0 &&
      length(module.edge_nlb) == 1 && length(module.lb_controller_identity) == 1
    )
    error_message = "Case 1 should create every block except the registry."
  }

  assert {
    condition = (
      local.dns_records.app.type == "A" &&
      length(local.dns_records.app.records) == 0 &&
      length(module.dns) == 1 &&
      local.dns_records.auth.name == "auth.autoheal.acme.example" &&
      length(output.required_dns_records) == 0
    )
    error_message = "loadbalancer mode should create alias A records and list none."
  }

  assert {
    condition = (
      length(output.required_role_assignments) == 0 &&
      length(local.role_bindings) == 5
    )
    error_message = "Associations are created, so none are listed."
  }

  assert {
    condition = toset(local.secret_entry_names) == toset([
      "postgres-admin-password", "api-server-db-password", "agents-db-password", "temporal-db-password",
      "zitadel-db-password", "api-server-database-url", "api-server-jwt-secret", "zitadel-master-key",
      "auth-app-session-secret", "first-admin-password", "oauth-encryption-key", "oauth-state-signing-key",
      "tool-response-server-secret", "runner-callback-token", "runtime-service-token", "redis-access-key",
      "api-server-redis-url",
    ])
    error_message = "Secret entries are wrong."
  }

  # api-server-go and runner-go read the runtime service token from an env
  # file, as a Bearer token: letters and digits, at least 32.
  assert {
    condition     = random_password.runtime_service_token.length >= 32 && !random_password.runtime_service_token.special
    error_message = "The runtime service token must be 32+ letters and digits."
  }

  # The chart's proxy refuses a callback key that is shorter than 32 or has
  # anything but letters and digits.
  assert {
    condition     = random_password.runner_callback_token.length >= 32 && !random_password.runner_callback_token.special
    error_message = "The runner callback key must be 32+ letters and digits."
  }

  assert {
    condition     = output.cluster.cloud == "aws" && output.cluster.name == "acme-prod-autoheal" && output.cluster.region == "us-west-2"
    error_message = "cluster output is wrong."
  }

  assert {
    condition = (
      local.created_subnets.private == ["10.60.0.0/19", "10.60.32.0/19", "10.60.64.0/19"] &&
      local.created_subnets.data == ["10.60.136.0/24", "10.60.137.0/24", "10.60.138.0/24"] &&
      local.created_subnets.public == ["10.60.144.0/24", "10.60.145.0/24", "10.60.146.0/24"]
    )
    error_message = "Subnet layout is wrong."
  }

  assert {
    condition = (
      output.autoheal_values.temporal.server.config.persistence.default.sql.host == output.autoheal_values.global.infra.database.host &&
      output.autoheal_values.zitadel.zitadel.configmapConfig.ExternalDomain == "auth.autoheal.acme.example"
    )
    error_message = "Temporal and Zitadel copies are wrong."
  }

  assert {
    condition = (
      length(module.runner_nlb) == 0 &&
      output.runner_load_balancer == null &&
      !contains(keys(output.autoheal_values), "temporalFrontendLoadBalancer") &&
      !contains(keys(output.autoheal_values), "toolResponseLoadBalancer")
    )
    error_message = "Without runner_lb_enabled there should be no runner load balancer and no runner bindings."
  }
}

run "registry_created" {
  command = plan

  variables {
    create_registry = true
  }

  assert {
    condition     = output.autoheal_values.global.imageRegistry == "123456789012.dkr.ecr.us-west-2.amazonaws.com/acme-prod-autoheal/e4h3h0d9"
    error_message = "imageRegistry should point at the pull-through cache."
  }

  assert {
    condition = (
      output.autoheal_values.temporal.server.image.repository == "123456789012.dkr.ecr.us-west-2.amazonaws.com/acme-prod-autoheal/e4h3h0d9/external/temporal-server" &&
      output.autoheal_values.zitadel.imageRegistry == "123456789012.dkr.ecr.us-west-2.amazonaws.com/acme-prod-autoheal/e4h3h0d9"
    )
    error_message = "Temporal and Zitadel images should come from the registry."
  }

  assert {
    condition     = length(module.ecr) == 1 && length(aws_iam_policy.ecr_pull_through) == 1
    error_message = "The pull-through cache and the nodes' pull policy should be created."
  }
}

run "gateway_with_dns_name" {
  command = plan

  variables {
    edge_mode    = "gateway-api"
    edge_address = "gw.acme.example"
  }

  assert {
    condition = (
      length(module.edge_nlb) == 0 &&
      local.dns_records.app.type == "CNAME" && tolist(local.dns_records.app.records) == tolist(["gw.acme.example"]) &&
      local.dns_records.app.alias == null &&
      length(module.dns) == 1 && length(output.required_dns_records) == 0
    )
    error_message = "gateway-api with a DNS name should create CNAME records and no edge load balancer."
  }

  assert {
    condition = (
      !contains(keys(output.autoheal_values.global.infra), "targetGroups") &&
      length(module.lb_controller_identity) == 0 &&
      length(local.role_bindings) == 4
    )
    error_message = "Without the edge load balancer there are no target groups and no load balancer controller role."
  }
}

run "istio_without_address" {
  command = plan

  variables {
    edge_mode = "istio"
  }

  assert {
    condition = (
      length(module.dns) == 0 &&
      length(output.required_dns_records) == 3 &&
      output.required_dns_records[0].type == "A or CNAME"
    )
    error_message = "With no edge_address the records are listed, not created."
  }
}

run "ingress_with_ip" {
  command = plan

  variables {
    edge_mode    = "ingress"
    edge_address = "10.60.0.50"
  }

  assert {
    condition     = local.dns_records.auth.type == "A" && tolist(local.dns_records.auth.records) == tolist(["10.60.0.50"])
    error_message = "An IPv4 edge_address should give A records."
  }
}

run "edge_none" {
  command = plan

  variables {
    edge_mode                            = "none"
    create_load_balancer_controller_role = true
  }

  assert {
    condition     = length(module.dns) == 0 && length(output.required_dns_records) == 0 && length(module.edge_nlb) == 0
    error_message = "edge_mode none should have no records and no edge load balancer."
  }

  assert {
    condition = (
      !contains(keys(output.autoheal_values.global.infra), "targetGroups") &&
      length(module.lb_controller_identity) == 0 &&
      length(data.aws_iam_policy_document.lb_controller) == 0
    )
    error_message = "Outside loadbalancer mode the load balancer controller role is not created, even when asked for."
  }
}

run "runner_load_balancer" {
  command = plan

  variables {
    runner_lb_enabled = true
  }

  assert {
    condition     = length(module.runner_nlb) == 1 && length(module.edge_nlb) == 1
    error_message = "runner_lb_enabled should add the runner load balancer next to the edge one."
  }

  assert {
    condition     = toset(keys(output.autoheal_values.global.infra.targetGroups)) == toset(["edgeHttp", "edgeHttps", "temporal", "toolResponse"])
    error_message = "targetGroups should hold the edge and the runner target groups."
  }

  assert {
    condition = (
      output.autoheal_values.temporalFrontendLoadBalancer.enabled &&
      output.autoheal_values.toolResponseLoadBalancer.enabled
    )
    error_message = "The chart should bind the Temporal frontend and api-server-go to the runner load balancer."
  }

  assert {
    condition     = output.runner_load_balancer != null && one(local.runner_lb_allowed_cidr_blocks) == "10.60.0.0/16"
    error_message = "The runner load balancer should be in the output and open to the VPC by default."
  }
}

run "runner_load_balancer_without_edge" {
  command = plan

  variables {
    edge_mode                            = "istio"
    runner_lb_enabled                    = true
    runner_lb_allowed_security_group_ids = ["sg-0123456789abcdef0"]
  }

  assert {
    condition = (
      length(module.edge_nlb) == 0 &&
      length(module.runner_nlb) == 1 &&
      toset(keys(output.autoheal_values.global.infra.targetGroups)) == toset(["temporal", "toolResponse"])
    )
    error_message = "Outside loadbalancer mode targetGroups should hold the runner target groups only."
  }

  assert {
    condition     = length(module.lb_controller_identity) == 1
    error_message = "The runner load balancer needs the load balancer controller role."
  }

  assert {
    condition     = length(local.runner_lb_allowed_cidr_blocks) == 0
    error_message = "A security group given alone should be the only way in."
  }
}

run "no_dns_zone" {
  command = plan

  variables {
    existing_dns_zone_id = ""
    create_dns_records   = false
  }

  assert {
    condition     = length(module.dns) == 0 && length(output.required_dns_records) == 3 && output.required_dns_records[0].type == "CNAME"
    error_message = "Without a zone the records are listed as CNAMEs to the edge load balancer."
  }
}

run "internet_facing_edge" {
  command = plan

  variables {
    edge_exposure            = "internet-facing"
    edge_allowed_cidr_blocks = ["0.0.0.0/0"]
  }

  assert {
    condition     = length(module.edge_nlb) == 1
    error_message = "internet-facing edge should plan."
  }
}

run "associations_by_administrator" {
  command = plan

  variables {
    create_pod_identity_associations = false
  }

  assert {
    # The role ARNs are unknown at plan time, so only the count is checked.
    condition = (
      length(output.required_role_assignments) == 5 &&
      toset([for b in local.role_bindings : "${b.ns}/${b.sa}"]) == toset([
        "autoheal/autoheal-hooks", "autoheal/api-server-go", "autoheal/agents-py-http",
        "autoheal/agents-py-worker", "kube-system/aws-load-balancer-controller",
      ])
    )
    error_message = "Each association should be listed as a command."
  }
}

run "no_redis" {
  command = plan

  variables {
    redis_enabled = false
  }

  assert {
    condition = (
      length(module.redis) == 0 &&
      !contains(keys(output.autoheal_values.global.infra), "redis") &&
      !contains(local.secret_entry_names, "redis-access-key")
    )
    error_message = "redis_enabled = false should leave out Redis."
  }
}

run "tenant_bucket_by_api_server" {
  command = plan

  variables {
    create_tenant_bucket = false
  }

  assert {
    condition = (
      length(module.tenant_bucket) == 0 &&
      output.autoheal_values.global.infra.objectStore.tenantBucketPrefix == "acme-prod-autoheal-" &&
      !contains(keys(output.autoheal_values.global.infra.objectStore), "tenantBucket")
    )
    error_message = "create_tenant_bucket = false should pass only the prefix, so api-server-go creates <prefix><tenant id>."
  }

  assert {
    condition = (
      local.bucket_arns.tenant == "arn:aws:s3:::acme-prod-autoheal-*" &&
      contains(one([for s in data.aws_iam_policy_document.tenant_bucket.statement : s.actions if s.sid == "KeepTenantBucket"]), "s3:CreateBucket") &&
      one([for s in data.aws_iam_policy_document.tenant_bucket.statement : s.resources if s.sid == "TagToolOutputs"]) == toset(["arn:aws:s3:::acme-prod-autoheal-*/*"])
    )
    error_message = "create_tenant_bucket = false should let the api-server role create and use buckets named <prefix>*."
  }
}

run "tenant_bucket_custom_name" {
  command = plan

  variables {
    tenant_bucket_prefix = "acme-tenant-"
    tenant_id            = "11111111-2222-3333-4444-555555555555"
  }

  assert {
    condition = (
      output.autoheal_values.global.infra.objectStore.tenantBucketPrefix == "acme-tenant-" &&
      output.autoheal_values.global.infra.objectStore.tenantBucket == "acme-tenant-11111111-2222-3333-4444-555555555555" &&
      local.bucket_arns.tenant == "arn:aws:s3:::acme-tenant-11111111-2222-3333-4444-555555555555"
    )
    error_message = "tenantBucket should be <tenant_bucket_prefix><tenant_id>, reached by its exact ARN."
  }
}

run "optional_entries" {
  command = plan

  variables {
    llm_gateway_extra_headers = "{\"x-portkey-config\":\"pc-acme\"}"
    edge_ca_certificate       = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----"
    sso_client_secret         = "s"
    github_app_private_key    = "-----BEGIN RSA PRIVATE KEY-----\nMIIB\n-----END RSA PRIVATE KEY-----"
  }

  assert {
    condition = (
      output.autoheal_values.global.llm.gateway == { extraHeadersVaultEntry = "gateway-extra-headers", apiKeyVaultEntry = "" } &&
      output.autoheal_values.global.edge.tls.caVaultEntry == "edge-ca-certificate" &&
      contains(local.secret_entry_names, "gateway-extra-headers") &&
      contains(local.secret_entry_names, "sso-client-secret") &&
      contains(local.secret_entry_names, "github-app-private-key") &&
      !contains(local.secret_entry_names, "gateway-api-key")
    )
    error_message = "Optional entries and their suggestions are wrong."
  }
}

run "private_vpc" {
  command = plan

  variables {
    nat_gateway_mode          = "none"
    private_endpoints_enabled = true
    create_registry           = true
    private_cluster_enabled   = true
  }

  assert {
    condition     = length(module.vpc) == 1
    error_message = "A VPC with no NAT gateway, endpoints and a registry should plan."
  }
}

# OpenTofu overrides every instance of a data source, so each run looks up one
# permission set: an override target with an instance key fails there.
run "cluster_access" {
  command = plan

  variables {
    cluster_admin_principal_arns      = ["arn:aws:iam::123456789012:role/break-glass"]
    cluster_viewer_principal_arns     = ["arn:aws:iam::123456789012:role/audit"]
    cluster_admin_sso_permission_sets = ["AutohealAdmin"]
  }

  override_data {
    target = data.aws_iam_roles.sso
    values = { arns = ["arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/us-west-2/AWSReservedSSO_AutohealAdmin_0123456789abcdef"] }
  }

  assert {
    condition = (
      data.aws_iam_roles.sso["sso-admin-AutohealAdmin"].name_regex == "^AWSReservedSSO_AutohealAdmin_[0-9a-f]+$" &&
      data.aws_iam_roles.sso["sso-admin-AutohealAdmin"].path_prefix == "/aws-reserved/sso.amazonaws.com/"
    )
    error_message = "Permission sets should be looked up by role name under the Identity Center path."
  }

  assert {
    condition = local.cluster_access_entries == {
      "arn:aws:iam::123456789012:role/break-glass" = {
        principal_arn = "arn:aws:iam::123456789012:role/break-glass"
        policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
      }
      "arn:aws:iam::123456789012:role/audit" = {
        principal_arn = "arn:aws:iam::123456789012:role/audit"
        policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
      }
      "sso-admin-AutohealAdmin" = {
        principal_arn = "arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/us-west-2/AWSReservedSSO_AutohealAdmin_0123456789abcdef"
        policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
      }
    }
    error_message = "Access entries should give admins the cluster admin policy and viewers the view policy."
  }

  assert {
    condition     = length(output.required_cluster_owner_actions) == 0
    error_message = "A cluster we create needs nothing from an owner."
  }

  assert {
    condition     = length(output.required_datastore_owner_actions) == 0
    error_message = "Data stores we create need nothing from an owner."
  }
}

run "cluster_viewer_permission_set" {
  command = plan

  variables {
    cluster_viewer_sso_permission_sets = ["Ops.View+1"]
  }

  override_data {
    target = data.aws_iam_roles.sso
    values = { arns = ["arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_Ops.View+1_fedcba9876543210"] }
  }

  assert {
    condition     = data.aws_iam_roles.sso["sso-viewer-Ops.View+1"].name_regex == "^AWSReservedSSO_Ops\\.View\\+1_[0-9a-f]+$"
    error_message = "Regex operators in a permission set name should be escaped."
  }

  assert {
    condition = local.cluster_access_entries["sso-viewer-Ops.View+1"] == {
      principal_arn = "arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_Ops.View+1_fedcba9876543210"
      policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"
    }
    error_message = "A viewer permission set should get the view policy."
  }
}

run "edge_lb_tags" {
  command = plan

  variables {
    tags         = { team = "platform" }
    edge_lb_tags = { "acme:elb:cname" = "Require-CNAME" }
  }

  assert {
    condition     = module.edge_nlb[0].tags["acme:elb:cname"] == "Require-CNAME" && module.edge_nlb[0].tags["team"] == "platform"
    error_message = "edge_lb_tags should reach the edge load balancer, on top of tags."
  }
}

run "edge_lb_tags_null" {
  command = plan

  variables {
    edge_lb_tags = null
  }

  assert {
    condition     = !contains(keys(module.edge_nlb[0].tags), "acme:elb:cname")
    error_message = "edge_lb_tags = null should plan like no edge_lb_tags."
  }
}

# A test cannot read the resources inside a module the composition calls, so
# this run plans the edge load balancer's module directly with the same tags,
# to check what does not get them.
run "edge_lb_tags_on_the_load_balancer_only" {
  command = plan

  module {
    source = "../../modules/aws/nlb"
  }

  variables {
    name                = "autoheal"
    attributes          = ["edge"]
    tags                = { team = "platform" }
    lb_tags             = { "acme:elb:cname" = "Require-CNAME" }
    vpc_id              = "vpc-0123456789abcdef0"
    vpc_cidr_block      = "10.20.0.0/16"
    subnet_ids          = ["subnet-0123456789abcdef0", "subnet-0123456789abcdef1"]
    allowed_cidr_blocks = ["10.20.0.0/16"]
    listeners = {
      https = { port = 443, target_port = 8443 }
      http  = { port = 80, target_port = 8090 }
    }
  }

  assert {
    condition     = aws_lb.this.tags["acme:elb:cname"] == "Require-CNAME" && aws_lb.this.tags["team"] == "platform"
    error_message = "The load balancer should carry lb_tags on top of tags."
  }

  assert {
    condition = (
      !contains(keys(aws_security_group.this[0].tags), "acme:elb:cname") &&
      alltrue([for tg in aws_lb_target_group.this : !contains(keys(tg.tags), "acme:elb:cname") && tg.tags["team"] == "platform"])
    )
    error_message = "lb_tags should go on the load balancer only, not on its security group or target groups."
  }
}

run "observability_off_by_default" {
  command = plan

  variables {
    runner_lb_enabled = true
  }

  assert {
    condition = (
      length(aws_cloudwatch_log_group.autoheal) == 0 &&
      length(aws_prometheus_workspace.this) == 0 &&
      length(module.collector_identity) == 0 &&
      !contains(keys(output.autoheal_values.global.infra), "observability") &&
      !contains(keys(output.autoheal_values), "collectorLoadBalancer") &&
      !contains(keys(output.autoheal_values.global.infra.targetGroups), "collector") &&
      output.observability == null
    )
    error_message = "Without observability.enabled nothing for the collector should be created or passed to the chart."
  }

  assert {
    condition     = output.autoheal_values.global.infra.version == "3.2.0"
    error_message = "The contract version does not depend on observability."
  }
}

run "observability_created" {
  command = plan

  variables {
    observability     = { enabled = true, log_retention_days = 90 }
    runner_lb_enabled = true
  }

  # Attributes of resources created in this plan (the workspace endpoint, the
  # load balancer's DNS name) are known only after apply on Terraform, so these
  # asserts leave them out. bring.tftest.hcl checks the remote write URL.
  assert {
    condition = (
      aws_cloudwatch_log_group.autoheal[0].name == "/autoheal/acme-prod-autoheal" &&
      aws_cloudwatch_log_group.autoheal[0].retention_in_days == 90 &&
      aws_cloudwatch_log_group.autoheal[0].deletion_protection_enabled &&
      aws_prometheus_workspace.this[0].alias == "acme-prod-autoheal"
    )
    error_message = "observability.enabled should create the log group, protected against deletion, and the Prometheus workspace."
  }

  assert {
    condition = (
      keys(output.autoheal_values.global.infra.observability) == ["logGroup", "prometheusRemoteWriteUrl"] &&
      output.autoheal_values.global.infra.observability.logGroup == "/autoheal/acme-prod-autoheal"
    )
    error_message = "global.infra.observability should name the log group and the remote write URL."
  }

  assert {
    condition = (
      length(module.collector_identity) == 1 &&
      contains([for b in local.role_bindings : "${b.ns}/${b.sa}"], "autoheal/autoheal-collector-gateway") &&
      contains(keys(local.workload_inline_policies), "collector")
    )
    error_message = "The collector gateway should get its own Pod Identity role."
  }

  assert {
    condition = (
      !contains(keys(output.autoheal_values.global.infra.targetGroups), "collector") &&
      !contains(keys(output.autoheal_values), "collectorLoadBalancer") &&
      keys(local.runner_lb_ports) == ["temporal", "tool_response"]
    )
    error_message = "The runner load balancer should get no collector listener: nothing sends to it yet, and it would take unauthenticated OTLP from the whole VPC."
  }

  assert {
    condition = (
      output.observability.log_group_name == "/autoheal/acme-prod-autoheal" &&
      keys(output.observability) == ["collector_role_arn", "log_group_arn", "log_group_name", "prometheus_query_url", "prometheus_workspace_arn"]
    )
    error_message = "The observability output should name the log group and the workspace."
  }
}

run "observability_retention_and_protection_defaults" {
  command = plan

  variables {
    observability      = { enabled = true }
    log_retention_days = 731
  }

  assert {
    condition     = aws_cloudwatch_log_group.autoheal[0].retention_in_days == 731
    error_message = "Without observability.log_retention_days the Autoheal log group should keep logs for log_retention_days, like the other log groups."
  }

  assert {
    condition     = aws_cloudwatch_log_group.autoheal[0].deletion_protection_enabled
    error_message = "The Autoheal log group should be protected against deletion by default."
  }
}

run "observability_deletion_protection_off" {
  command = plan

  variables {
    observability = { enabled = true, deletion_protection_enabled = false }
  }

  assert {
    condition     = !aws_cloudwatch_log_group.autoheal[0].deletion_protection_enabled
    error_message = "observability.deletion_protection_enabled = false should let the log group be deleted, the first step of turning observability off."
  }
}

run "observability_without_runner_load_balancer" {
  command = plan

  variables {
    observability = { enabled = true }
  }

  assert {
    condition = (
      length(aws_prometheus_workspace.this) == 1 &&
      !contains(keys(output.autoheal_values), "collectorLoadBalancer") &&
      output.runner_load_balancer == null
    )
    error_message = "Without the runner load balancer the chart should not be asked for a collector load balancer."
  }
}

run "observability_private_endpoints" {
  command = plan

  variables {
    observability             = { enabled = true }
    private_endpoints_enabled = true
  }

  assert {
    condition     = contains(local.vpc_interface_endpoints, "aps-workspaces") && contains(local.vpc_interface_endpoints, "logs")
    error_message = "Private endpoints should include aps-workspaces for the collector's remote write."
  }
}

run "observability_private_endpoints_custom_list" {
  command = plan

  variables {
    observability             = { enabled = true }
    private_endpoints_enabled = true
    private_endpoint_services = ["ecr.api", "ecr.dkr", "sts"]
  }

  assert {
    condition     = local.vpc_interface_endpoints == tolist(["ecr.api", "ecr.dkr", "sts", "logs", "aps-workspaces"])
    error_message = "A custom endpoint list without logs should still get logs and aps-workspaces with observability, or the collector's logs are dropped without NAT."
  }
}
