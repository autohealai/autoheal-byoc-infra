# Outputs for the app folder and for people. Same names as compositions/azure
# (docs/MODULE_STANDARD.md section 8).
#
#   autoheal_values            the chart's infra values, as an object
#   autoheal_values_yaml       the same values as YAML text (values-infra.yaml)
#   cluster                    what compositions/app needs to log in to the cluster
#   required_role_assignments  Pod Identity associations an administrator must
#                              create, filled only when
#                              create_pod_identity_associations = false
#   required_dns_records       records a person must create, filled only when we
#                              do not create them
#   required_cluster_owner_actions
#                              what the owner of a brought cluster must do, filled
#                              only for a brought cluster
#   required_datastore_owner_actions
#                              what the owner of a brought database or Redis, or
#                              of the security groups given for one, must do
#   required_edge_owner_actions
#                              what the owner of a brought edge security group
#                              must do, filled only when one is brought
#   required_runner_lb_owner_actions
#                              the same for a brought runner load balancer
#                              security group
#   required_role_policies     the trust and inline policies for workload roles a
#                              central team creates (existing_*_role_arn)
#   network                   the VPC and subnets Autoheal runs in, created or
#                              brought
#   runner_load_balancer       the addresses compositions/aws-runner connects
#                              to, filled only with runner_lb_enabled
#   observability              the log group and Prometheus workspace the
#                              collector writes to, null unless
#                              observability.enabled
#   runner_callback_secret     where compositions/aws-runner reads the runner
#                              callback key: its secret ARN and KMS key (chart
#                              1.0.0-rc.22 and earlier)
#   runner_callback_token      the runner callback key itself
#   runtime_service_token_secret
#                              where compositions/aws-runner reads the runtime
#                              service token: its secret ARN and KMS key
#   runtime_service_token      the runtime service token itself, for a runner
#                              not built by compositions/aws-runner
#
# Only runner_callback_token and runtime_service_token hold a secret, and both
# are marked sensitive.

output "autoheal_values" {
  description = "Infra values for the Autoheal chart (global.infra facts, suggestions, and the Temporal and Zitadel copies). Pass to compositions/app as infra_values."
  value       = local.autoheal_values
}

output "autoheal_values_yaml" {
  description = "autoheal_values as YAML, for customers who install with Helm or Flux and commit values-infra.yaml."
  value       = yamlencode(local.autoheal_values)
}

output "cluster" {
  description = "Cluster connection details for compositions/app: cloud, name, region, endpoint, base64 ca_certificate and vpc_id. Authentication is an EKS token from the caller's AWS credentials; no credential is output."
  value = {
    cloud          = "aws"
    name           = local.cluster_name
    region         = var.region
    endpoint       = local.cluster_endpoint
    ca_certificate = local.cluster_ca_certificate
    vpc_id         = local.vpc_id
  }
}

output "required_role_assignments" {
  description = "Pod Identity associations an administrator must create, as commands. Filled only when create_pod_identity_associations = false; the workloads cannot reach AWS until they exist."
  value = var.create_pod_identity_associations ? [] : [
    for b in local.role_bindings :
    "aws eks create-pod-identity-association --region ${var.region} --cluster-name ${local.cluster_name} --namespace ${b.ns} --service-account ${b.sa} --role-arn ${b.role}"
  ]
}

output "required_role_policies" {
  description = "For accounts where a central team creates the workload IAM roles (existing_*_role_arn): the trust policy and inline policy JSON to attach to each role, and the service accounts it is for. Always filled; use it whether or not you bring the roles. The policies name the KMS key and the buckets, so they are known at plan time only when those are brought too; otherwise read this output after the first apply and attach the policies before the workloads start."
  value       = local.required_role_policies
}

output "required_dns_records" {
  description = "DNS records a person must create (name, type, value). Filled when create_dns_records = false, when existing_dns_zone_id is empty, or when the address is not known yet (edge_address empty in a mode other than loadbalancer)."
  value       = local.required_dns_records
}

output "required_cluster_owner_actions" {
  description = "What the owner of a brought EKS cluster must do, as readable lines: the deployer's access entry and IAM permissions, the Pod Identity agent and Secrets Store CSI add-ons, the AWS Load Balancer Controller and, when they apply, a path to a private API endpoint and image pull access for the nodes. Filled only when existing_eks_cluster_arn is set."
  value       = local.cluster_owner_actions
}

output "required_datastore_owner_actions" {
  description = "What the owner of a brought database or ElastiCache replication group, or of the security groups given for one we create, must do, as readable lines: a security group rule letting the cluster's pods in on its port. Filled only when existing_postgres_arn, existing_redis_arn, postgres_security_group_ids or redis_security_group_ids is set."
  value       = local.datastore_owner_actions
}

output "required_edge_owner_actions" {
  description = "What the owner of a brought edge security group must do, as readable lines: listener ingress from the clients, egress to the proxy pods, and ingress on the nodes' security group from it. Filled only when existing_edge_security_group_id is set in loadbalancer mode."
  value       = local.edge_owner_actions
}

output "required_runner_lb_owner_actions" {
  description = "What the owner of a brought runner load balancer security group must do, as readable lines: ingress on 7233 and 8083 from the runners, egress to the Temporal frontend and api-server-go pods, and ingress on the nodes' security group from it. Filled only when existing_runner_lb_security_group_id is set with runner_lb_enabled."
  value       = local.runner_lb_owner_actions
}

output "network" {
  description = "The VPC and subnets Autoheal runs in: vpc_id, vpc_cidr_block, private_subnet_ids, data_subnet_ids and public_subnet_ids. For a brought network these are the IDs passed in existing_network, with the data subnets falling back to the private ones."
  value = {
    vpc_id             = local.vpc_id
    vpc_cidr_block     = local.vpc_cidr_block
    private_subnet_ids = local.private_subnet_ids
    data_subnet_ids    = local.data_subnet_ids
    public_subnet_ids  = local.public_subnet_ids
  }
}

output "runner_load_balancer" {
  description = "The internal runner load balancer, for compositions/aws-runner: dns_name, temporal_address (its temporal_address input), tool_response_url (its tool_response_url input) and security_group_id. null unless runner_lb_enabled."
  value       = local.runner_lb
}

output "observability" {
  description = "Where the chart's collector writes Autoheal's own logs and metrics: log_group_name, log_group_arn, prometheus_workspace_arn, prometheus_query_url (for Grafana or awscurl) and collector_role_arn. null unless observability.enabled."
  value = local.observability_enabled ? {
    log_group_name           = local.log_group_name
    log_group_arn            = local.log_group_arn
    prometheus_workspace_arn = local.prometheus_workspace_arn
    prometheus_query_url     = "${local.prometheus_endpoint}/api/v1/query"
    collector_role_arn       = one(module.collector_identity[*].role_arn)
  } : null
}

output "runner_callback_secret" {
  description = "Where a runner reads the callback key, for compositions/aws-runner as tool_response_token_secret: arn, the secret entry runner-callback-token, and kms_key_arn, the key that encrypts it. Not a secret."
  value = {
    arn         = module.secrets.secret_arns["runner-callback-token"]
    kms_key_arn = local.kms_key_arns.secrets
  }
}

output "runtime_service_token_secret" {
  description = "Where a runner reads the runtime service token, for compositions/aws-runner as runtime_service_token_secret: arn, the secret entry runtime-service-token, and kms_key_arn, the key that encrypts it. The runner sends the token as RUNTIME_SERVICE_TOKEN with each sandbox tool result; chart 1.0.0-rc.23 and later refuse tool results without it. Not a secret."
  value = {
    arn         = module.secrets.secret_arns["runtime-service-token"]
    kms_key_arn = local.kms_key_arns.secrets
  }
}

output "runtime_service_token" {
  description = "The runtime service token, also in the secret entry runtime-service-token, for a runner not built by compositions/aws-runner: it sends the token as RUNTIME_SERVICE_TOKEN with each sandbox tool result, to the runner load balancer's 8083 or through the edge. compositions/aws-runner takes runtime_service_token_secret instead and never sees the value. Sensitive: shown only with terraform output -raw runtime_service_token."
  value       = random_password.runtime_service_token.result
  sensitive   = true
}

output "runner_callback_token" {
  description = "The runner callback key, also in the secret entry runner-callback-token, for a runner not built by compositions/aws-runner: it sends the key as SANDBOX_TOOL_RESPONSE_CALLBACK_TOKEN when it posts sandbox tool results through the edge (the chart's global.edge.runner.callback.enabled, chart 1.0.0-rc.16 to 1.0.0-rc.22). compositions/aws-runner takes runner_callback_secret as tool_response_token_secret instead. Sensitive: shown only with terraform output -raw runner_callback_token."
  value       = random_password.runner_callback_token.result
  sensitive   = true
}
