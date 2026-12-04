# Input checks: each run breaks one rule and expects the plan to stop on the
# variable validation or the precondition that owns it.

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

run "bad_account_id" {
  command = plan

  variables {
    account_id = "12345"
  }

  expect_failures = [var.account_id]
}

run "internet_facing_without_cidrs" {
  command = plan

  variables {
    edge_exposure = "internet-facing"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "no_nat_without_endpoints" {
  command = plan

  variables {
    nat_gateway_mode = "none"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "no_nat_without_registry" {
  command = plan

  variables {
    nat_gateway_mode          = "none"
    private_endpoints_enabled = true
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "overlapping_secret_prefixes" {
  command = plan

  variables {
    secrets_name_prefix         = "acme/"
    runtime_secrets_name_prefix = "acme"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "secrets_prefix_without_separator" {
  command = plan

  variables {
    secrets_name_prefix = "acme"
  }

  expect_failures = [var.secrets_name_prefix]
}

run "runtime_prefix_tenants" {
  command = plan

  variables {
    runtime_secrets_name_prefix = "tenants/acme"
  }

  expect_failures = [var.runtime_secrets_name_prefix]
}

run "tenant_prefix_too_long" {
  command = plan

  variables {
    tenant_bucket_prefix = "acme-production-autoheal-ten-"
  }

  expect_failures = [var.tenant_bucket_prefix]
}

run "tenant_prefix_too_short" {
  command = plan

  variables {
    tenant_bucket_prefix = "acme-ah"
  }

  expect_failures = [var.tenant_bucket_prefix]
}

run "derived_tenant_prefix_too_short" {
  command = plan

  variables {
    namespace   = "a"
    environment = "b"
    name        = "c"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "tls_certificate_empty" {
  command = plan

  variables {
    tls_certificate = { certificate = "", private_key = "" }
  }

  expect_failures = [var.tls_certificate]
}

run "tls_private_key_missing" {
  command = plan

  variables {
    tls_certificate = { certificate = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----", private_key = "" }
  }

  expect_failures = [var.tls_certificate]
}

run "tls_certificate_pem" {
  command = plan

  variables {
    tls_certificate = {
      certificate = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----"
      private_key = "-----BEGIN EC PRIVATE KEY-----\nMHcC\n-----END EC PRIVATE KEY-----"
    }
  }
}

run "zone_missing" {
  command = plan

  variables {
    existing_dns_zone_id = ""
  }

  expect_failures = [terraform_data.validate_dns]
}

run "hostname_outside_zone" {
  command = plan

  variables {
    hostname = "autoheal.other.example"
  }

  expect_failures = [terraform_data.validate_dns]
}

run "cname_at_apex" {
  command = plan

  variables {
    hostname     = "acme.example"
    edge_mode    = "gateway-api"
    edge_address = "gw.acme.example"
  }

  expect_failures = [terraform_data.validate_dns]
}

run "arn_in_other_region" {
  command = plan

  variables {
    existing_kms_key_arn = "arn:aws:kms:eu-west-1:123456789012:key/1234abcd-12ab-44cd-a6ef-1234567890ab"
  }

  override_data {
    target = data.aws_kms_key.existing
    values = { enabled = true, key_spec = "SYMMETRIC_DEFAULT", key_usage = "ENCRYPT_DECRYPT" }
  }

  expect_failures = [terraform_data.validate_arns]
}

run "redis_arn_with_redis_off" {
  command = plan

  variables {
    redis_enabled      = false
    existing_redis_arn = "arn:aws:elasticache:us-west-2:123456789012:replicationgroup:acme-redis"
    redis_auth_token   = "brought-redis-token"
  }

  override_data {
    target = data.aws_elasticache_replication_group.existing
    values = { primary_endpoint_address = "master.acme-redis.abc.usw2.cache.amazonaws.com", port = 6379, auth_token_enabled = true }
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "bad_postgres_security_group_id" {
  command = plan

  variables {
    postgres_security_group_ids = ["acme-db"]
  }

  expect_failures = [var.postgres_security_group_ids]
}

run "bad_postgres_monitoring_interval" {
  command = plan

  variables {
    postgres_monitoring_interval = 20
  }

  expect_failures = [var.postgres_monitoring_interval]
}

run "bad_redis_security_group_id" {
  command = plan

  variables {
    redis_security_group_ids = ["sg-ACME"]
  }

  expect_failures = [var.redis_security_group_ids]
}

run "data_security_groups_with_created_network" {
  command = plan

  variables {
    postgres_security_group_ids = ["sg-0abcdef0123456789"]
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "brought_cluster_without_network" {
  command = plan

  variables {
    existing_eks_cluster_arn = "arn:aws:eks:us-west-2:123456789012:cluster/acme-eks"
  }

  override_data {
    target = data.aws_eks_cluster.existing
    values = {
      endpoint              = "https://ABCDEF.gr7.us-west-2.eks.amazonaws.com"
      status                = "ACTIVE"
      certificate_authority = [{ data = "Q0E=" }]
      vpc_config = [{
        vpc_id                    = "vpc-0123456789abcdef0"
        cluster_security_group_id = "sg-0cluster0000000000"
        subnet_ids                = ["subnet-0a", "subnet-0b"]
        security_group_ids        = []
        endpoint_private_access   = true
        endpoint_public_access    = false
        public_access_cidrs       = []
        control_plane_egress_mode = null
      }]
    }
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "bad_permission_set_name" {
  command = plan

  variables {
    cluster_admin_sso_permission_sets = ["Autoheal Admin"]
  }

  expect_failures = [var.cluster_admin_sso_permission_sets]
}

run "permission_set_not_assigned" {
  command = plan

  variables {
    cluster_admin_sso_permission_sets = ["AutohealAdmin"]
  }

  override_data {
    target = data.aws_iam_roles.sso
    values = { arns = [] }
  }

  expect_failures = [data.aws_iam_roles.sso["sso-admin-AutohealAdmin"]]
}

run "admin_and_viewer" {
  command = plan

  variables {
    cluster_admin_principal_arns  = ["arn:aws:iam::123456789012:role/platform"]
    cluster_viewer_principal_arns = ["arn:aws:iam::123456789012:role/platform"]
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "permission_set_also_by_arn" {
  command = plan

  variables {
    cluster_admin_principal_arns      = ["arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AutohealAdmin_0123456789abcdef"]
    cluster_admin_sso_permission_sets = ["AutohealAdmin"]
  }

  override_data {
    target = data.aws_iam_roles.sso
    values = { arns = ["arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/AWSReservedSSO_AutohealAdmin_0123456789abcdef"] }
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "edge_lb_tags_reserved_prefix" {
  command = plan

  variables {
    edge_lb_tags = { "AWS:dns" = "create-records" }
  }

  expect_failures = [var.edge_lb_tags]
}

run "edge_lb_tags_value_too_long" {
  command = plan

  variables {
    edge_lb_tags = { "acme:dns" = join("", [for i in range(257) : "x"]) }
  }

  expect_failures = [var.edge_lb_tags]
}

run "runner_lb_allowed_ipv6" {
  command = plan

  variables {
    runner_lb_enabled             = true
    runner_lb_allowed_cidr_blocks = ["fd00::/8"]
  }

  expect_failures = [var.runner_lb_allowed_cidr_blocks]
}

run "runner_lb_allowed_not_a_security_group" {
  command = plan

  variables {
    runner_lb_enabled                    = true
    runner_lb_allowed_security_group_ids = ["runner"]
  }

  expect_failures = [var.runner_lb_allowed_security_group_ids]
}

run "existing_runner_lb_security_group_not_an_id" {
  command = plan

  variables {
    runner_lb_enabled                    = true
    existing_runner_lb_security_group_id = "runner"
  }

  expect_failures = [var.existing_runner_lb_security_group_id]
}

run "bad_log_retention" {
  command = plan

  variables {
    observability = { enabled = true, log_retention_days = 31 }
  }

  expect_failures = [var.observability]
}

run "bad_prometheus_workspace_arn" {
  command = plan

  variables {
    observability                     = { enabled = true }
    existing_prometheus_workspace_arn = "arn:aws:aps:us-west-2:123456789012:ws-0123"
  }

  expect_failures = [var.existing_prometheus_workspace_arn]
}

run "prometheus_workspace_in_other_region" {
  command = plan

  variables {
    observability                     = { enabled = true }
    existing_prometheus_workspace_arn = "arn:aws:aps:eu-west-1:123456789012:workspace/ws-fedcba98-7654-3210-fedc-ba9876543210"
  }

  # No override_data: the check runs before the workspace is read.
  expect_failures = [data.aws_prometheus_workspace.existing]
}

run "prometheus_workspace_in_other_account" {
  command = plan

  variables {
    observability                     = { enabled = true }
    existing_prometheus_workspace_arn = "arn:aws:aps:us-west-2:210987654321:workspace/ws-fedcba98-7654-3210-fedc-ba9876543210"
  }

  expect_failures = [data.aws_prometheus_workspace.existing]
}

run "observability_brought_while_off" {
  command = plan

  variables {
    existing_log_group_name = "/acme/autoheal"
  }

  expect_failures = [terraform_data.validate_inputs]
}
