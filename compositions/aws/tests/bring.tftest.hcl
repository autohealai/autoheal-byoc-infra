# Case 2: the customer brings everything, and the hybrid case: a brought network
# with everything else created. Brought resources are read through data sources,
# mocked below with values that pass every guard; each failure run overrides one
# of them to show its guard stops the plan.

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
  mock_data "aws_vpc" {
    defaults = { cidr_block = "10.20.0.0/16" }
  }
  mock_data "aws_iam_session_context" {
    defaults = { issuer_arn = "arn:aws:iam::123456789012:role/deployer" }
  }
  # (OpenTofu needs every attribute of a mocked object, here and in the
  # vpc_config overrides below.)
  mock_data "aws_eks_cluster" {
    defaults = {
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
  mock_data "aws_rds_cluster" {
    defaults = {
      endpoint        = "acme-pg.cluster-abc.us-west-2.rds.amazonaws.com"
      master_username = "pgadmin"
      engine          = "aurora-postgresql"
      engine_version  = "16.6"
      port            = 5432
    }
  }
  mock_data "aws_db_instance" {
    defaults = {
      address          = "acme-pg.abc.us-west-2.rds.amazonaws.com"
      master_username  = "pgadmin"
      engine           = "postgres"
      engine_version   = "17.2"
      db_instance_port = 5432
    }
  }
  mock_data "aws_elasticache_replication_group" {
    defaults = {
      primary_endpoint_address = "master.acme-redis.abc.usw2.cache.amazonaws.com"
      port                     = 6379
      auth_token_enabled       = true
    }
  }
  mock_data "aws_s3_bucket" {
    defaults = { bucket_region = "us-west-2" }
  }
  mock_data "aws_security_group" {
    defaults = { vpc_id = "vpc-0123456789abcdef0" }
  }
  mock_data "aws_kms_key" {
    defaults = { enabled = true, key_spec = "SYMMETRIC_DEFAULT", key_usage = "ENCRYPT_DECRYPT" }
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

  existing_network = {
    vpc_id             = "vpc-0123456789abcdef0"
    private_subnet_ids = ["subnet-0a", "subnet-0b", "subnet-0c"]
  }
  existing_eks_cluster_arn        = "arn:aws:eks:us-west-2:123456789012:cluster/acme-eks"
  existing_postgres_arn           = "arn:aws:rds:us-west-2:123456789012:cluster:acme-pg"
  existing_redis_arn              = "arn:aws:elasticache:us-west-2:123456789012:replicationgroup:acme-redis"
  existing_attachments_bucket_arn = "arn:aws:s3:::acme-attachments"
  existing_artifacts_bucket_arn   = "arn:aws:s3:::acme-artifacts"
  existing_kms_key_arn            = "arn:aws:kms:us-west-2:123456789012:key/1234abcd-12ab-44cd-a6ef-1234567890ab"
  existing_registry_url           = "123456789012.dkr.ecr.us-west-2.amazonaws.com/autoheal"
  postgres_admin_password         = "brought-admin-password"
  redis_auth_token                = "brought-redis-token"
}

run "everything_brought" {
  command = plan

  assert {
    condition = (
      length(module.vpc) == 0 && length(module.eks) == 0 && length(module.postgres) == 0 &&
      length(module.redis) == 0 && length(module.kms) == 0 && length(module.ecr) == 0 &&
      length(module.attachments_bucket) == 0 && length(module.artifacts_bucket) == 0
    )
    error_message = "Nothing should be created when everything is brought."
  }

  assert {
    condition = (
      output.autoheal_values.global.infra.database.host == "acme-pg.cluster-abc.us-west-2.rds.amazonaws.com" &&
      output.autoheal_values.global.infra.database.adminUser == "pgadmin" &&
      output.autoheal_values.global.infra.redis.host == "master.acme-redis.abc.usw2.cache.amazonaws.com" &&
      output.autoheal_values.global.infra.objectStore.bucket == "acme-attachments" &&
      output.autoheal_values.global.infra.objectStore.artifactsBucket == "acme-artifacts" &&
      output.autoheal_values.global.imageRegistry == "123456789012.dkr.ecr.us-west-2.amazonaws.com/autoheal"
    )
    error_message = "Facts should come from the brought resources."
  }

  assert {
    condition = (
      output.cluster.name == "acme-eks" &&
      output.cluster.endpoint == "https://ABCDEF.gr7.us-west-2.eks.amazonaws.com" &&
      output.network.vpc_id == "vpc-0123456789abcdef0" &&
      output.network.vpc_cidr_block == "10.20.0.0/16" &&
      tolist(output.network.data_subnet_ids) == tolist(["subnet-0a", "subnet-0b", "subnet-0c"])
    )
    error_message = "Cluster and network should be the brought ones, with data subnets falling back to private."
  }

  assert {
    condition = (
      length(terraform_data.eks_guard) == 1 && length(terraform_data.postgres_guard) == 1 &&
      length(terraform_data.redis_guard) == 1 && length(terraform_data.bucket_guard) == 2 &&
      length(terraform_data.kms_guard) == 1
    )
    error_message = "Every brought resource should be checked."
  }

  assert {
    condition = (
      length(output.required_cluster_owner_actions) == 6 &&
      strcontains(output.required_cluster_owner_actions[0], "acme-eks for the deployer (arn:aws:iam::123456789012:role/deployer)") &&
      strcontains(output.required_cluster_owner_actions[0], "targetgroupbindings.elbv2.k8s.aws") &&
      strcontains(output.required_cluster_owner_actions[1], "eks:CreatePodIdentityAssociation") &&
      strcontains(output.required_cluster_owner_actions[1], "sg-0cluster0000000000") &&
      endswith(output.required_cluster_owner_actions[1], "TCP 8443, 8090") &&
      strcontains(output.required_cluster_owner_actions[2], "eks-pod-identity-agent and aws-secrets-store-csi-driver-provider") &&
      strcontains(output.required_cluster_owner_actions[3], "global.infra.targetGroups") &&
      strcontains(output.required_cluster_owner_actions[4], "private API endpoint of acme-eks") &&
      strcontains(output.required_cluster_owner_actions[5], "123456789012.dkr.ecr.us-west-2.amazonaws.com/autoheal")
    )
    error_message = "required_cluster_owner_actions should list the access entry, IAM, add-ons, controller, private endpoint and registry."
  }

  assert {
    condition = (
      length(output.required_datastore_owner_actions) == 2 &&
      strcontains(output.required_datastore_owner_actions[0], "database acme-pg allowing TCP 5432 from sg-0cluster0000000000") &&
      strcontains(output.required_datastore_owner_actions[1], "replication group acme-redis allowing TCP 6379 from sg-0cluster0000000000")
    )
    error_message = "required_datastore_owner_actions should list the database and Redis rules for the pods' security group."
  }
}

run "brought_cluster_public_endpoint" {
  command = plan

  variables {
    edge_mode                            = "istio"
    create_load_balancer_controller_role = true
    create_pod_identity_associations     = false
    existing_registry_url                = ""
    create_registry                      = true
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
        endpoint_public_access    = true
        public_access_cidrs       = []
        control_plane_egress_mode = null
      }]
    }
  }

  assert {
    condition = (
      length(output.required_cluster_owner_actions) == 4 &&
      !strcontains(output.required_cluster_owner_actions[0], "targetgroupbindings") &&
      endswith(output.required_cluster_owner_actions[1], "eks:DescribeCluster on acme-eks") &&
      strcontains(output.required_cluster_owner_actions[2], "eks-pod-identity-agent") &&
      strcontains(output.required_cluster_owner_actions[3], "acme-prod-autoheal-ecr-pull-through")
    )
    error_message = "A public endpoint, istio mode and our registry should change the owner's list: no load balancer ports and no controller."
  }

  assert {
    condition = (
      length(module.lb_controller_identity) == 0 &&
      !contains(keys(output.autoheal_values.global.infra), "targetGroups")
    )
    error_message = "Outside loadbalancer mode the controller role is not created, even when asked for."
  }
}

run "brought_iam_roles" {
  command = plan

  variables {
    existing_secrets_role_arn        = "arn:aws:iam::123456789012:role/central-autoheal-secrets"
    existing_api_server_role_arn     = "arn:aws:iam::123456789012:role/central-autoheal-api-server"
    existing_agents_worker_role_arn  = "arn:aws:iam::123456789012:role/central-autoheal-agents"
    create_pod_identity_associations = false
  }

  # role_arn comes straight from the brought ARN. A created role would carry the
  # mock arn .../acme-prod-autoheal, so equality proves no role was created.
  assert {
    condition = (
      module.secrets_identity.role_arn == "arn:aws:iam::123456789012:role/central-autoheal-secrets" &&
      module.api_server_identity.role_arn == "arn:aws:iam::123456789012:role/central-autoheal-api-server" &&
      module.agents_worker_identity.role_arn == "arn:aws:iam::123456789012:role/central-autoheal-agents"
    )
    error_message = "The workload roles should be the brought ones, not created."
  }

  assert {
    condition = (
      length(output.required_role_assignments) == 4 &&
      strcontains(output.required_role_assignments[0], "--role-arn arn:aws:iam::123456789012:role/central-autoheal-secrets") &&
      strcontains(output.required_role_assignments[1], "--role-arn arn:aws:iam::123456789012:role/central-autoheal-api-server")
    )
    error_message = "required_role_assignments should bind the service accounts to the brought role ARNs."
  }

  assert {
    condition = (
      length(keys(output.required_role_policies)) == 3 &&
      contains(keys(output.required_role_policies), "api_server") &&
      tolist(output.required_role_policies.secrets.service_accounts) == tolist(["autoheal/autoheal-hooks"]) &&
      strcontains(output.required_role_policies.api_server.trust_policy, "pods.eks.amazonaws.com")
    )
    error_message = "required_role_policies should describe the trust and inline policies for each brought role."
  }
}

run "brought_edge_security_group" {
  command = plan

  variables {
    existing_edge_security_group_id = "sg-0abcdef0123456789"
  }

  assert {
    condition     = module.edge_nlb[0].security_group_id == "sg-0abcdef0123456789"
    error_message = "The edge load balancer should use the brought security group."
  }

  assert {
    condition = (
      length(output.required_edge_owner_actions) == 3 &&
      strcontains(output.required_edge_owner_actions[0], "TCP 443 and 80 from 10.20.0.0/16") &&
      strcontains(output.required_edge_owner_actions[2], "TCP 8443 and 8090 from sg-0abcdef0123456789")
    )
    error_message = "required_edge_owner_actions should list the listener, target and node rules for the brought group."
  }

  assert {
    condition     = !anytrue([for l in output.required_cluster_owner_actions : strcontains(l, "AuthorizeSecurityGroupIngress")])
    error_message = "With a brought edge security group the deployer needs no security group rule permission."
  }
}

run "brought_runner_lb_security_group" {
  command = plan

  variables {
    runner_lb_enabled                    = true
    existing_runner_lb_security_group_id = "sg-0fedcba9876543210"
  }

  assert {
    condition = (
      module.runner_nlb[0].security_group_id == "sg-0fedcba9876543210" &&
      output.runner_load_balancer.security_group_id == "sg-0fedcba9876543210"
    )
    error_message = "The runner load balancer should use the brought security group."
  }

  assert {
    condition = (
      length(output.required_runner_lb_owner_actions) == 3 &&
      strcontains(output.required_runner_lb_owner_actions[0], "TCP 7233 and 8083 from 10.20.0.0/16") &&
      strcontains(output.required_runner_lb_owner_actions[2], "TCP 7233 and 8083 from sg-0fedcba9876543210") &&
      length(output.required_edge_owner_actions) == 0
    )
    error_message = "required_runner_lb_owner_actions should list the listener, target and node rules for the brought group."
  }

  assert {
    condition     = local.node_ingress_ports == tolist([8443, 8090])
    error_message = "With a brought runner security group the apply should open only the edge ports on the nodes."
  }
}

# The main path for brought roles: we still create the Pod Identity
# associations, bound to the brought roles. A role ARN with a path gives the
# plain role name.
run "brought_iam_roles_with_associations" {
  command = plan

  variables {
    existing_secrets_role_arn       = "arn:aws:iam::123456789012:role/central/autoheal-secrets"
    existing_api_server_role_arn    = "arn:aws:iam::123456789012:role/central-autoheal-api-server"
    existing_agents_worker_role_arn = "arn:aws:iam::123456789012:role/central-autoheal-agents"
  }

  assert {
    condition = (
      tolist(keys(module.secrets_identity.association_arns)) == tolist(["autoheal/autoheal-hooks"]) &&
      tolist(keys(module.api_server_identity.association_arns)) == tolist(["autoheal/api-server-go"]) &&
      length(module.agents_worker_identity.association_arns) == 2
    )
    error_message = "The associations should be created for the brought roles."
  }

  assert {
    condition     = module.secrets_identity.role_name == "autoheal-secrets"
    error_message = "role_name should drop the IAM path of a brought role."
  }

  assert {
    condition = anytrue([
      for l in output.required_cluster_owner_actions :
      strcontains(l, "iam:PassRole on ") &&
      strcontains(l, "role/central/autoheal-secrets") &&
      strcontains(l, "role/central-autoheal-api-server") &&
      strcontains(l, "role/central-autoheal-agents")
    ])
    error_message = "The deployer needs iam:PassRole on the brought roles to create the associations."
  }
}

run "brought_role_in_other_account" {
  command = plan

  variables {
    existing_api_server_role_arn = "arn:aws:iam::999999999999:role/central-autoheal-api-server"
  }

  expect_failures = [terraform_data.validate_arns]
}

run "edge_security_group_in_other_vpc" {
  command = plan

  variables {
    existing_edge_security_group_id = "sg-0abcdef0123456789"
  }

  override_data {
    target = data.aws_security_group.edge
    values = { vpc_id = "vpc-0ffffffffffffffff" }
  }

  expect_failures = [terraform_data.edge_sg_guard]
}

run "edge_security_group_without_load_balancer" {
  command = plan

  variables {
    edge_mode                       = "istio"
    existing_edge_security_group_id = "sg-0abcdef0123456789"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "edge_lb_tags_without_load_balancer" {
  command = plan

  variables {
    edge_mode    = "istio"
    edge_lb_tags = { "acme:elb:cname" = "Require-CNAME" }
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "runner_lb_allowed_without_load_balancer" {
  command = plan

  variables {
    runner_lb_allowed_cidr_blocks = ["10.60.8.0/22"]
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "runner_lb_security_group_in_other_vpc" {
  command = plan

  variables {
    runner_lb_enabled                    = true
    existing_runner_lb_security_group_id = "sg-0fedcba9876543210"
  }

  override_data {
    target = data.aws_security_group.runner_lb
    values = { vpc_id = "vpc-0ffffffffffffffff" }
  }

  expect_failures = [terraform_data.runner_lb_sg_guard]
}

run "runner_lb_security_group_without_load_balancer" {
  command = plan

  variables {
    existing_runner_lb_security_group_id = "sg-0fedcba9876543210"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "postgres_security_groups_with_brought_database" {
  command = plan

  variables {
    postgres_security_group_ids = ["sg-0abcdef0123456789"]
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "redis_security_groups_with_redis_off" {
  command = plan

  variables {
    existing_redis_arn       = ""
    redis_auth_token         = ""
    redis_enabled            = false
    redis_security_group_ids = ["sg-0abcdef0123456789"]
  }

  expect_failures = [terraform_data.validate_inputs]
}

# A deployer that may not create security groups or IAM roles, in a brought
# network and cluster: the database and the cache we create use the given
# security groups, and Enhanced Monitoring is off.
run "data_security_groups_brought" {
  command = plan

  variables {
    existing_postgres_arn        = ""
    existing_redis_arn           = ""
    postgres_admin_password      = ""
    redis_auth_token             = ""
    postgres_security_group_ids  = ["sg-0abcdef0123456789"]
    redis_security_group_ids     = ["sg-0abcdef0123456789"]
    postgres_monitoring_interval = 0
  }

  assert {
    condition = (
      module.postgres[0].security_group_id == null &&
      module.postgres[0].security_group_ids == tolist(["sg-0abcdef0123456789"]) &&
      module.redis[0].security_group_id == null &&
      module.redis[0].security_group_ids == tolist(["sg-0abcdef0123456789"])
    )
    error_message = "The database and the cache should use the given security groups and create none."
  }

  assert {
    condition     = module.postgres[0].monitoring_role_arn == null
    error_message = "postgres_monitoring_interval = 0 should create no monitoring role."
  }

  assert {
    condition = (
      length(output.required_datastore_owner_actions) == 2 &&
      alltrue([for l in output.required_datastore_owner_actions : strcontains(l, "from sg-0cluster0000000000,")])
    )
    error_message = "required_datastore_owner_actions should list the rule for each given group, from the cluster security group."
  }
}

run "datastore_security_group_in_other_vpc" {
  command = plan

  variables {
    existing_postgres_arn       = ""
    postgres_admin_password     = ""
    postgres_security_group_ids = ["sg-0abcdef0123456789"]
  }

  override_data {
    target = data.aws_security_group.datastore
    values = { vpc_id = "vpc-0ffffffffffffffff" }
  }

  expect_failures = [terraform_data.datastore_sg_guard]
}

run "rds_instance" {
  command = plan

  variables {
    existing_postgres_arn = "arn:aws:rds:us-west-2:123456789012:db:acme-pg"
  }

  assert {
    condition     = output.autoheal_values.global.infra.database.host == "acme-pg.abc.us-west-2.rds.amazonaws.com"
    error_message = "A brought RDS instance should give its address."
  }
}

run "hybrid_network_only" {
  command = plan

  variables {
    existing_eks_cluster_arn        = ""
    existing_postgres_arn           = ""
    existing_redis_arn              = ""
    existing_attachments_bucket_arn = ""
    existing_artifacts_bucket_arn   = ""
    existing_kms_key_arn            = ""
    existing_registry_url           = ""
    postgres_admin_password         = ""
    redis_auth_token                = ""
    existing_network = {
      vpc_id             = "vpc-0123456789abcdef0"
      private_subnet_ids = ["subnet-0a", "subnet-0b", "subnet-0c"]
      data_subnet_ids    = ["subnet-0d", "subnet-0e", "subnet-0f"]
      public_subnet_ids  = ["subnet-01", "subnet-02", "subnet-03"]
    }
  }

  assert {
    condition = (
      length(module.vpc) == 0 && length(module.eks) == 1 && length(module.postgres) == 1 &&
      length(module.redis) == 1 && length(module.kms) == 5 &&
      tolist(output.network.data_subnet_ids) == tolist(["subnet-0d", "subnet-0e", "subnet-0f"])
    )
    error_message = "A brought network should create everything else in it."
  }
}

run "postgres_too_old" {
  command = plan

  override_data {
    target = data.aws_rds_cluster.existing
    values = { engine = "aurora-postgresql", engine_version = "14.9", port = 5432 }
  }

  expect_failures = [terraform_data.postgres_guard]
}

run "postgres_wrong_engine" {
  command = plan

  override_data {
    target = data.aws_rds_cluster.existing
    values = { engine = "aurora-mysql", engine_version = "8.0.mysql_aurora.3.05.2", port = 3306 }
  }

  expect_failures = [terraform_data.postgres_guard]
}

run "cluster_in_other_vpc" {
  command = plan

  override_data {
    target = data.aws_eks_cluster.existing
    values = {
      status                = "ACTIVE"
      certificate_authority = [{ data = "Q0E=" }]
      vpc_config = [{
        vpc_id                    = "vpc-0ffffffffffffffff"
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

  expect_failures = [terraform_data.eks_guard]
}

run "redis_cluster_mode" {
  command = plan

  override_data {
    target = data.aws_elasticache_replication_group.existing
    values = { primary_endpoint_address = "", port = 6379, auth_token_enabled = true }
  }

  expect_failures = [terraform_data.redis_guard]
}

run "redis_token_missing" {
  command = plan

  variables {
    redis_auth_token = ""
  }

  expect_failures = [terraform_data.redis_guard]
}

run "redis_auth_off" {
  command = plan

  override_data {
    target = data.aws_elasticache_replication_group.existing
    values = { primary_endpoint_address = "master.acme-redis.abc.usw2.cache.amazonaws.com", port = 6379, auth_token_enabled = false }
  }

  expect_failures = [terraform_data.redis_guard]
}

run "bucket_in_other_region" {
  command = plan

  override_data {
    target = data.aws_s3_bucket.existing
    values = { bucket_region = "eu-west-1" }
  }

  expect_failures = [terraform_data.bucket_guard]
}

run "kms_key_asymmetric" {
  command = plan

  override_data {
    target = data.aws_kms_key.existing
    values = { enabled = true, key_spec = "RSA_2048", key_usage = "SIGN_VERIFY" }
  }

  expect_failures = [terraform_data.kms_guard]
}

run "postgres_password_missing" {
  command = plan

  variables {
    postgres_admin_password = ""
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "brought_observability" {
  command = plan

  variables {
    observability                     = { enabled = true }
    existing_log_group_name           = "/acme/autoheal"
    existing_prometheus_workspace_arn = "arn:aws:aps:us-west-2:123456789012:workspace/ws-fedcba98-7654-3210-fedc-ba9876543210"
    existing_collector_role_arn       = "arn:aws:iam::123456789012:role/central-autoheal-collector"
  }

  override_data {
    target = data.aws_cloudwatch_log_group.existing
    values = { arn = "arn:aws:logs:us-west-2:123456789012:log-group:/acme/autoheal:*" }
  }

  override_data {
    target = data.aws_prometheus_workspace.existing
    values = { arn = "arn:aws:aps:us-west-2:123456789012:workspace/ws-fedcba98-7654-3210-fedc-ba9876543210", prometheus_endpoint = "https://aps-workspaces.us-west-2.amazonaws.com/workspaces/ws-fedcba98-7654-3210-fedc-ba9876543210/" }
  }

  assert {
    condition = (
      length(aws_cloudwatch_log_group.autoheal) == 0 &&
      length(aws_prometheus_workspace.this) == 0 &&
      module.collector_identity[0].role_arn == "arn:aws:iam::123456789012:role/central-autoheal-collector"
    )
    error_message = "A brought log group, workspace and collector role should be used, not created."
  }

  assert {
    condition = output.autoheal_values.global.infra.observability == {
      logGroup                 = "/acme/autoheal"
      prometheusRemoteWriteUrl = "https://aps-workspaces.us-west-2.amazonaws.com/workspaces/ws-fedcba98-7654-3210-fedc-ba9876543210/api/v1/remote_write"
    }
    error_message = "global.infra.observability should name the brought log group and workspace, with one slash before api."
  }

  assert {
    condition     = output.observability.prometheus_query_url == "https://aps-workspaces.us-west-2.amazonaws.com/workspaces/ws-fedcba98-7654-3210-fedc-ba9876543210/api/v1/query"
    error_message = "The observability output should give the workspace's query URL."
  }

  assert {
    condition     = output.observability.log_group_arn == "arn:aws:logs:us-west-2:123456789012:log-group:/acme/autoheal"
    error_message = "The log group ARN should come from the brought log group, without a trailing :*."
  }

  assert {
    condition = (
      contains(keys(output.required_role_policies), "collector") &&
      tolist(output.required_role_policies.collector.service_accounts) == tolist(["autoheal/autoheal-collector-gateway"])
    )
    error_message = "required_role_policies should describe the collector role's policy for the brought role."
  }
}
