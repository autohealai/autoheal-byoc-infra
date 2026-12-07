# compositions/aws

The AWS infrastructure for Autoheal, in one composition for every case: we
create everything, you bring everything, or a mix. Each building block takes an
optional `existing_*` input. Leave it empty and we create the resource; set it
and we read the resource with a data source and never change it.

The composition does not install the chart. It outputs `autoheal_values` (the
chart's infra values) and `cluster` (how to reach the cluster), which
`compositions/app` takes as inputs. See `examples/aws` for a complete
deployment repository. The structure, inputs and outputs follow
`compositions/azure`.

## Files

One file per building block.

| File | Creates, or reads when brought |
|------|--------------------------------|
| `network.tf` | VPC with private, data and public subnets per zone, NAT gateways, flow logs, the S3 gateway endpoint and optional interface endpoints. Brought: `existing_network`. |
| `kms.tf` | One customer managed key per purpose (eks, data, storage, secrets, logs), rotation on. Brought: `existing_kms_key_arn`, one key for all. |
| `cluster.tf` | EKS with access entries, Secrets envelope encryption, control plane logs, a managed node group and the add-ons (VPC CNI, CoreDNS, kube-proxy, Pod Identity agent, EBS CSI driver, Secrets Store CSI driver with the AWS provider). Brought: `existing_eks_cluster_arn`. |
| `postgres.tf` | Aurora PostgreSQL and its admin password. Brought: `existing_postgres_arn` (Aurora cluster or RDS instance). |
| `redis.tf` | ElastiCache for Valkey with TLS and an AUTH token. Brought: `existing_redis_arn`. |
| `storage.tf` | The attachments, artifacts and tenant buckets. Brought: `existing_attachments_bucket_arn`, `existing_artifacts_bucket_arn`. |
| `registry.tf` | ECR pull-through cache of the public Autoheal registry, only with `create_registry = true`. Brought: `existing_registry_url`. |
| `identity.tf` | IAM roles, one per chart workload group, bound to the chart's service accounts through EKS Pod Identity. Brought: `existing_secrets_role_arn`, `existing_api_server_role_arn`, `existing_agents_worker_role_arn`. |
| `secrets.tf` | Every secret the chart reads, generated or passed in, written to Secrets Manager. |
| `load-balancers.tf` | The edge Network Load Balancer, in `loadbalancer` mode, and the runner Network Load Balancer, with `runner_lb_enabled`. Brought: `existing_edge_security_group_id` and `existing_runner_lb_security_group_id`, their security groups. |
| `dns.tf` | Records for the three hostnames in your Route 53 zone. |
| `observability.tf` | With `observability.enabled`: the CloudWatch log group and Amazon Managed Service for Prometheus workspace the chart's collector writes to. Brought: `existing_log_group_name`, `existing_prometheus_workspace_arn`. |
| `validation.tf` | Plan-time checks with plain messages. |
| `autoheal-values.tf` | The `autoheal_values` hand-off to the chart. |

## Cases

| Case | Inputs |
|------|--------|
| 1. We create everything | `account_id`, `region`, `network_cidr`, `existing_dns_zone_id` (or `create_dns_records = false`) |
| 2a. You bring everything, our Terraform runs | `existing_network` and every `existing_*` input, often `create_pod_identity_associations = false` |
| 3. Mixed | `existing_network` and `existing_dns_zone_id`; we create the rest |

Impossible mixes stop the plan with a message saying what to change, for example
a brought cluster without `existing_network` or in another VPC, an ARN in
another region or account, a PostgreSQL engine older than 15, a Redis in cluster
mode or with AUTH off, a bucket in another region, a KMS key that is not
symmetric, a hostname outside the zone, or a VPC with no NAT gateway and no
interface endpoints.

We change no security group of a brought database or Redis.
`required_datastore_owner_actions` lists the rule its owner adds so the pods can
connect. With `existing_edge_security_group_id` we add no security group rule
for the edge load balancer, on its group or the nodes';
`required_edge_owner_actions` lists the rules. `existing_runner_lb_security_group_id`
does the same for the runner load balancer, with
`required_runner_lb_owner_actions`.

For a deployer that may not create security groups or IAM roles,
`postgres_security_group_ids` and `redis_security_group_ids` give the Aurora
cluster and the ElastiCache group we create existing security groups. We then
create no security group or rule for them, and
`required_datastore_owner_actions` lists the rule the groups' owner adds.
`postgres_monitoring_interval = 0` turns Enhanced Monitoring off, so we create
no monitoring role. The groups need `existing_network`, and the plan stops when
one is in another VPC. With a cluster we create and no
`existing_network.node_security_group_id`, the pods' security group is known
only after the first apply, so the owner adds the rule then, before the chart
installs. Setting these inputs on a running install moves the data stores to
the given groups and deletes ours in the same apply, so have the owner add the
rule first.

With the `existing_*_role_arn` inputs we create no workload IAM role and bind
the service accounts to the brought roles. `required_role_policies` gives the
trust policy and the inline policies to attach to each. Those policies name the
KMS key and the buckets, so they are known at plan time only when the key and
buckets are brought as well; otherwise attach them from the output after the
first apply, before the workloads start. When we create the Pod Identity
associations, the deployer needs `iam:PassRole` on the brought roles
(`required_cluster_owner_actions` lists it for a brought cluster).

The provider refuses to run with credentials for any account other than
`account_id`.

## Network

The VPC we create has one subnet of each kind per zone (2 to 4 zones, default
the first three of the region). For a /16:

| Subnets | CIDRs | Holds |
|---------|-------|-------|
| private | the first eighths, 10.60.0.0/19, 10.60.32.0/19, ... | nodes, pods (VPC CNI), an internal edge load balancer |
| data | 10.60.136.0/24, ... | Aurora, ElastiCache |
| public | 10.60.144.0/24, ... | NAT gateways, an internet-facing edge load balancer |

`nat_gateway_mode` is `per_az` by default, so a zone outage does not cut egress
for the other zones; `single` is cheaper. `none` removes internet egress: it
needs `private_endpoints_enabled = true` and a registry. VPC flow logs go to
CloudWatch, encrypted with the logs key.

In a brought network, `existing_network` names the VPC, at least two private
subnets and optionally data and public subnets and the node security group.
The subnets need no load balancer tags: Terraform creates the edge load
balancer, not the controller.

## Load balancers

In `loadbalancer` mode the edge Network Load Balancer is created in this apply,
so its DNS name is known before the chart is installed:

| Listener | Target | Health check |
|----------|--------|--------------|
| 443 | proxy pods on 8443 (TLS ends at the proxy) | TCP |
| 80 | proxy pods on 8090 (its redirect listener) | TCP |

The chart binds the proxy Service to the target groups with `TargetGroupBinding`
resources (`global.infra.targetGroups`), and the AWS Load Balancer Controller
registers the pod IPs. The controller does not create load balancers or
security groups. The load balancer has its own security group, and the node
security group gets ingress from it on the target ports only. In a brought
cluster these rules are added to `existing_network.node_security_group_id`, or
to the cluster security group when that is empty.

`edge_lb_tags` puts tags on the load balancer alone, on top of `tags`. They are
set when it is created, so an automation that acts on new load balancers (one
that creates DNS records from a tag, for example) sees them. Set them before
the apply that creates the load balancer: added later, they only tag the
existing one, and such an automation does not act on it. The plan stops when
they are set in another edge mode.

In the other edge modes we create no edge load balancer.

### Runner load balancer

`runner_lb_enabled = true` creates a second Network Load Balancer, for the
sandbox runner of `compositions/aws-runner`. It is internal, in the private
subnets, and works in every edge mode:

| Listener | Target | Health check |
|----------|--------|--------------|
| 7233 | Temporal frontend pods on 7233 | TCP |
| 8083 | api-server-go's internal listener on 8083, where the runner posts sandbox tool results | HTTP `/health` |

This is how Autoheal's hosted runners reach Temporal: plain gRPC and HTTP
inside the network, with no TLS and no runner key, so the load balancer's
security group decides who may connect. It lets in the VPC CIDR by default;
`runner_lb_allowed_cidr_blocks` and `runner_lb_allowed_security_group_ids`
narrow it, for example to the runner's security group. The node security group
gets ingress from it on 7233 and 8083. Where a central team owns security
groups, `existing_runner_lb_security_group_id` gives the load balancer theirs:
we then add no rule for it, on it or on the nodes' group, and
`required_runner_lb_owner_actions` lists the rules, with the two allowed lists
as the clients. `autoheal_values` adds the `temporal` and
`toolResponse` target groups and turns on the chart's
`temporalFrontendLoadBalancer` and `toolResponseLoadBalancer`, the Services that
bind to them. The `runner_load_balancer` output gives `compositions/aws-runner`
its `temporal_address` and `tool_response_url`.

With neither load balancer the cluster needs no AWS Load Balancer Controller.

## Edge modes

| `edge_mode` | DNS records point at | `global.infra.targetGroups` |
|-------------|----------------------|-----------------------------|
| `loadbalancer` (default) | the edge Network Load Balancer (alias records) | `edgeHttps` (443 to the proxy's 8443) and `edgeHttp` (80 to 8090) |
| `gateway-api`, `istio`, `ingress` | `edge_address`; listed in `required_dns_records` while it is empty | not set |
| `none` | nothing; no records | not set |

With `runner_lb_enabled`, `global.infra.targetGroups` also holds `temporal`
and `toolResponse` in every mode.

The default needs nothing in the cluster besides the AWS Load Balancer
Controller: no Ingress controller, Gateway or Istio. The other modes are for a
cluster that already runs one and should front Autoheal too; the chart then
creates the Ingress, HTTPRoute or Istio resources, and `edge_address` is the
address of that entry point.

In `loadbalancer` mode TLS ends at the proxy, with `tls_certificate`.
`edge_exposure` picks an `internal` load balancer (default, reachable from the
VPC CIDR or `edge_allowed_cidr_blocks`) or an `internet-facing` one in the
public subnets, which needs `edge_allowed_cidr_blocks`.

## Workload roles

Each chart workload group gets its own IAM role, bound to its service accounts
with an EKS Pod Identity association. No pod uses the node role (IMDSv2 hop
limit 1) and no long-lived AWS key exists anywhere.

| Role | Service accounts | Can |
|------|------------------|-----|
| secrets | `autoheal-hooks` | read `<secrets_prefix>*` and decrypt with the secrets key |
| api-server | `api-server-go` | read, write and tag objects in the three buckets; keep the tenant bucket's versioning and lifecycle rules (and create it when `create_tenant_bucket = false`); manage secrets under `<runtime_secrets_prefix>/`; Bedrock |
| agents-worker | `agents-py-http`, `agents-py-worker` | read, write and tag objects in the three buckets; Bedrock |
| collector | `autoheal-collector-gateway` | write to the Autoheal log group and remote write to the Prometheus workspace. Only with `observability.enabled` |
| lb-controller | `kube-system/aws-load-balancer-controller` | describe load balancers and network state; register targets in our load balancers' target groups only |

Bedrock (`InvokeModel`, `InvokeModelWithResponseStream`) is on by default, on
every foundation model and inference profile in the account
(`bedrock_resource_arns` narrows it). The lb-controller role is created in
`loadbalancer` mode or with `runner_lb_enabled`, with a cluster we create; a
brought cluster's own controller needs `elasticloadbalancing:RegisterTargets` on
our target groups.

With `create_pod_identity_associations = false` the roles are created and
`required_role_assignments` lists the associations as `aws eks
create-pod-identity-association` commands for an administrator. The workloads
cannot reach AWS until they exist. `iam_permissions_boundary_arn` is attached to
every role we create.

## Observability

Off by default. `observability = { enabled = true }` gives the chart a place to
send Autoheal's own logs and metrics. Turning it on adds, with the chart, a
collector DaemonSet that runs as root and reads the node's container logs from
a hostPath, and a ClusterRole that reads pods and nodes. Check that the
cluster's admission policies allow both before you turn it on.

| Resource | Name | Notes |
|----------|------|-------|
| CloudWatch log group | `/autoheal/<id>` | Encrypted with the logs key, kept for `observability.log_retention_days`, or `log_retention_days` (365 by default) when that is not set. Protected against deletion (`observability.deletion_protection_enabled`, true by default). One stream per gateway pod. |
| Amazon Managed Service for Prometheus workspace | alias `<id>` | Encrypted with an AWS owned key. |
| IAM role | `collector` | See "Workload roles". |

`existing_log_group_name` and `existing_prometheus_workspace_arn` use a log
group or workspace you already have, in this account and region; we then create
none and grant the role on yours. `existing_collector_role_arn` uses a role a
central team made (its policy is in `required_role_policies`). Setting any of
them while `observability.enabled` is false stops the plan.

`autoheal_values` passes `global.infra.observability.logGroup` and
`prometheusRemoteWriteUrl` to the chart, which turns its collector on when it
finds them. The `observability` output gives the log group, the workspace ARN,
its query URL for Grafana or `awscurl`, and the collector role. With
`private_endpoints_enabled` the VPC also gets the `logs` and `aps-workspaces`
interface endpoints, even when `private_endpoint_services` leaves them out. A
brought network without a NAT gateway needs both endpoints, or the collector
cannot send. Runners do not send to the collector yet.

## Cluster access

The EKS cluster we create uses access entries only (no `aws-auth` ConfigMap).
The identity that runs the apply is cluster admin. Everyone else is listed:

| Input | Access policy | For |
|-------|---------------|-----|
| `cluster_admin_sso_permission_sets` | AmazonEKSClusterAdminPolicy | IAM Identity Center permission sets, by name, e.g. `AutohealAdmin` |
| `cluster_viewer_sso_permission_sets` | AmazonEKSViewPolicy | permission sets for on-call and audit; workloads and pod logs, no Secrets |
| `cluster_admin_principal_arns` | AmazonEKSClusterAdminPolicy | IAM roles or users by ARN, e.g. a break-glass role |
| `cluster_viewer_principal_arns` | AmazonEKSViewPolicy | IAM roles or users by ARN |

A permission set shows up in each account it is assigned to as a role named
`AWSReservedSSO_<name>_<random suffix>` under `/aws-reserved/sso.amazonaws.com/`.
The plan looks the role up by the permission set name and stops when it finds
none (the permission set is not assigned to `account_id`) or more than one. The
suffix never goes into a file, and when the role is recreated the next apply
replaces its access entry.

A brought cluster's access is its owner's: these inputs are ignored, and
`required_cluster_owner_actions` lists what the deployer needs.

## Secrets Manager entries

Written in the same apply as `<secrets_prefix><entry>` (default
`<namespace>-<environment>-<name>/`), encrypted with the secrets key. The names
are the chart's defaults, the list in the chart's `docs/secrets.md`. The chart's
secrets-sync hook Job and CronJob, running as `autoheal-hooks` with the secrets
role, copy them into Kubernetes Secrets through the Secrets Store CSI driver
with the AWS provider.

| Entry | Source |
|-------|--------|
| `postgres-admin-password` | Generated for a cluster we create; `postgres_admin_password` for a brought one |
| `api-server-db-password`, `agents-db-password`, `temporal-db-password`, `zitadel-db-password` | Generated |
| `api-server-database-url` | Built from the host and the generated `app_user` password, `sslmode=require` |
| `api-server-jwt-secret`, `zitadel-master-key`, `auth-app-session-secret`, `first-admin-password` | Generated |
| `oauth-encryption-key`, `oauth-state-signing-key` | Generated: base64 of 32 random bytes |
| `tool-response-server-secret` | Generated: 64 letters and digits |
| `runner-callback-token` | Generated: 64 letters and digits. The key a runner sends with each sandbox tool result it posts through the edge; chart 1.0.0-rc.22 and earlier read it only when `global.edge.runner.callback.enabled` is true, and later charts not at all. Also the `runner_callback_token` output. |
| `runtime-service-token` | Generated: 64 letters and digits. The token a runner sends as a Bearer token with each sandbox tool result, on the runner load balancer's 8083 or through the edge; api-server-go checks it. Chart 1.0.0-rc.23 and later need it: api-server-go does not start without it. For `compositions/aws-runner`, the `runtime_service_token_secret` output; for any other runner, the `runtime_service_token` output. |
| `redis-access-key`, `api-server-redis-url` | The AUTH token, generated for a Redis we create or `redis_auth_token`, when there is Redis. The URL is `rediss://:<token>@<host>:<port>/0`. |
| `llm-api-key` | `llm_api_key`, when set. Not needed for Bedrock. |
| `gateway-api-key`, `gateway-extra-headers` | `llm_gateway_api_key`, `llm_gateway_extra_headers`, when set; as in `compositions/azure` |
| `sso-client-secret` | `sso_client_secret`, when set |
| `tls-certificate`, `tls-private-key` | `tls_certificate`, when set |
| `edge-ca-certificate` | `edge_ca_certificate`, when set. `autoheal_values` then suggests `global.edge.tls.caVaultEntry`. |
| `github-app-private-key` | `github_app_private_key` (PEM), stored base64-encoded, when set |
| `github-app-webhook-secret` | `github_app_webhook_secret`, when set |

Generated values are kept across upgrades. A deleted secret stays recoverable
for `secrets_recovery_window_in_days` (default 30), which also blocks a new
secret with the same name: use 0 for throwaway installs.

## Runtime secrets

api-server-go stores the integration credentials users enter in the product in
Secrets Manager (`SECRET_MANAGER_PROVIDER=awssecretsmanager`), named
`<runtime_secrets_prefix>/tenants/<tenant>/...` with the default
`aws/secretsmanager` key. The prefix defaults to
`<namespace>-<environment>-<name>-runtime`, apart from the install prefix so the
api-server role cannot read the install secrets and the secrets role cannot read
runtime ones; the plan stops when they overlap. The prefix cannot change after
install, since existing secrets would no longer be found. The chart reads it
from `global.infra.runtimeSecrets`.

## Object storage

| Bucket | Name | Used for |
|--------|------|----------|
| attachments | `<id>-attachments` or `attachments_bucket_name` | chat attachments, with CORS for `https://<hostname>` |
| artifacts | `<id>-artifacts` or `artifacts_bucket_name` | investigation artifacts |
| tenant | `<tenant_bucket_prefix><tenant_id>` | the Git Registry and tool outputs |

Every bucket we create has the public access block, BucketOwnerEnforced, SSE-KMS
with the storage key and a bucket key, versioning and a TLS-only policy. The
attachments and artifacts buckets also clean up aborted multipart uploads and
expire old versions after `s3_noncurrent_version_expiration_days`. Terraform
sets no lifecycle rules on the tenant bucket: the chart's migration Job adds the
Git Registry and tool output rules. api-server-go tags the tool outputs it
writes there, so the api-server role has `s3:PutObjectTagging` on the tenant
bucket's objects.
`tenant_bucket_prefix` defaults to `<namespace>-<environment>-<name>-`; it is 8
to 27 characters (a bucket name is at most 63 and the tenant ID 36) and cannot
change after install. S3 names are global, so a name taken in another account
fails the apply.

Chart 1.0.0-rc.17 and later give a new install a random tenant ID, so the
bucket we create (named with `tenant_id`, by default
`00000000-0000-0000-0000-000000000001`) is passed to the chart by name as
`global.infra.objectStore.tenantBucket`, and the roles reach it by its exact
ARN. With the bucket named, the install holds one tenant. Those charts are
needed on AWS from 5.0.0: older ones reject the key. With
`create_tenant_bucket = false` only the prefix is passed: the migration Job
creates `<prefix><tenant id>` with the install's own tenant ID, and the roles
may use every bucket named `<prefix>*`. With the default prefix that includes
the attachments and artifacts buckets.

## Encryption

With no `existing_kms_key_arn` we create five keys, one per purpose, with
rotation on and a 30 day deletion window. The key policy keeps the account root
statement, so IAM policies in this account grant use; `kms_key_administrator_arns`
can manage the keys without using them. The logs key also lets CloudWatch Logs
in this region use it. A brought key is used for all five purposes and must
allow the same.

## Registry and images

With `create_registry = true` we create an ECR pull-through cache of
`public.ecr.aws/e4h3h0d9` under `registry_repository_prefix`. Images are copied
into the account on first pull, so the install keeps running when the public
registry is unreachable. `autoheal_values` then suggests
`global.imageRegistry = <account>.dkr.ecr.<region>.amazonaws.com/<prefix>/e4h3h0d9`
and the matching Temporal and Zitadel repositories. With `existing_registry_url`
the chart pulls from your mirror, which must hold the images under `app/` and
`external/`. With neither the chart pulls from `public.ecr.aws/e4h3h0d9`.

## Outputs

| Output | Contents |
|--------|----------|
| `autoheal_values` | The chart's infra values (below). Pass to `compositions/app` as `infra_values`. |
| `autoheal_values_yaml` | The same as YAML, for a Helm or Flux install. |
| `cluster` | `cloud`, `name`, `region`, `endpoint`, base64 `ca_certificate`, `vpc_id`. No credential. |
| `required_role_assignments` | Pod Identity association commands for an administrator, filled when `create_pod_identity_associations = false`. |
| `required_dns_records` | Records for a person to create (`name`, `type`, `value`), filled when we do not create them. |
| `required_cluster_owner_actions` | What the owner of a brought cluster must do, as readable lines: an access entry and IAM permissions for the deployer, the Pod Identity agent and Secrets Store CSI add-ons, and, when they apply, the AWS Load Balancer Controller (`loadbalancer` mode), a path to a private API endpoint and image pull access for the nodes. Filled only with `existing_eks_cluster_arn`. |
| `required_datastore_owner_actions` | What the owner of a brought database or Redis, or of the security groups given for one we create, must do: a security group rule letting the pods in on its port. Filled only with `existing_postgres_arn`, `existing_redis_arn`, `postgres_security_group_ids` or `redis_security_group_ids`. |
| `required_edge_owner_actions` | What the owner of a brought edge security group must do: listener ingress from the clients, egress to the proxy pods, and ingress on the nodes' security group from it. Filled only with `existing_edge_security_group_id` in `loadbalancer` mode. |
| `required_runner_lb_owner_actions` | The same for a brought runner load balancer security group: ingress on 7233 and 8083 from the runners, egress to the Temporal frontend and api-server-go pods, and ingress on the nodes' security group from it. Filled only with `existing_runner_lb_security_group_id` and `runner_lb_enabled`. |
| `required_role_policies` | Per workload role (`secrets`, `api_server`, `agents_worker`, and `collector` with `observability.enabled`): the service accounts, the Pod Identity trust policy and the inline policy JSON. For a central team that creates the roles (`existing_*_role_arn`). Always filled. |
| `network` | `vpc_id`, `vpc_cidr_block`, `private_subnet_ids`, `data_subnet_ids`, `public_subnet_ids`. |
| `runner_load_balancer` | `dns_name`, `temporal_address` (`<dns_name>:7233`), `tool_response_url` (`http://<dns_name>:8083/api/v1/internal/sandbox-tool-responses`) and `security_group_id` of the runner load balancer, for `compositions/aws-runner`. null without `runner_lb_enabled`. |
| `observability` | `log_group_name`, `log_group_arn`, `prometheus_workspace_arn`, `prometheus_query_url` and `collector_role_arn`. null without `observability.enabled`. |
| `runner_callback_secret` | `arn` of the secret entry `runner-callback-token` and `kms_key_arn` of the key that encrypts it. Pass it to `compositions/aws-runner` as `tool_response_token_secret`, for chart 1.0.0-rc.22 and earlier: the runner reads the key itself at each start. Not a secret. |
| `runner_callback_token` | Sensitive. The callback key in the secret entry `runner-callback-token`, for a runner that posts sandbox tool results through the edge (the chart's `global.edge.runner.callback.enabled`, chart 1.0.0-rc.22 and earlier) and is not built by `compositions/aws-runner`. |
| `runtime_service_token_secret` | `arn` of the secret entry `runtime-service-token` and `kms_key_arn` of the key that encrypts it. Pass it to `compositions/aws-runner` as `runtime_service_token_secret`, for chart 1.0.0-rc.23 and later: the runner reads the token itself at each start. Not a secret. |
| `runtime_service_token` | Sensitive. The token in the secret entry `runtime-service-token`, for a runner that is not built by `compositions/aws-runner`. |

`autoheal_values` keys:

```text
global.infra.version                          infra contract version, 3.2.0
global.infra.cloud                            aws
global.infra.region
global.infra.hosts.{app,auth,authApp}
global.infra.secretsManager.prefix            install secret <e> is <prefix><e>
global.infra.runtimeSecrets.{kind,region,prefix}   awssecretsmanager, no trailing slash
global.infra.database.{host,port,adminUser,adminPasswordVaultEntry}
global.infra.redis.{host,port}                when there is Redis
global.infra.objectStore.{kind,bucket,artifactsBucket,tenantBucketPrefix}
global.infra.objectStore.tenantBucket         the tenant bucket we create; not with create_tenant_bucket = false
global.infra.targetGroups.{edgeHttps,edgeHttp}   loadbalancer mode only
global.infra.targetGroups.{temporal,toolResponse}   runner_lb_enabled only
global.infra.observability.{logGroup,prometheusRemoteWriteUrl}   observability.enabled only
global.imageRegistry                          suggestion, with a registry
global.addons.install                         suggestion: false, the EKS add-ons provide the CSI driver
global.secrets.mode                           suggestion: keyvault-csi
global.edge.mode                              suggestion: edge_mode
global.edge.tls.caVaultEntry                  suggestion: edge-ca-certificate, when edge_ca_certificate is set
global.llm.gateway.*                          as in compositions/azure
temporal.server.config.persistence.{default,visibility}.sql.host   copy of the database host
zitadel.zitadel.configmapConfig.ExternalDomain                     copy of hosts.auth
zitadel.zitadel.configmapConfig.Database.Postgres.Host             copy of the database host
temporal.*.image.repository, zitadel.image.repository, zitadel.login.image.repository, zitadel.imageRegistry   with a registry
temporalFrontendLoadBalancer.enabled, toolResponseLoadBalancer.enabled         true, runner_lb_enabled only
```

Only `runner_callback_token` and `runtime_service_token` hold a secret, and both are marked sensitive.

## Turning on observability

`global.infra.observability` (contract 3.2.0) needs chart 1.0.0-rc.23 or later;
an older chart's schema refuses it. `compositions/app` checks this and stops
before `helm upgrade` when the chart is older. Apply in this order:

1. `compositions/app` with that chart, still on the old infra values. The
   collector stays off.
2. This composition with `observability = { enabled = true }`. The plan adds
   the log group, the workspace, the collector role and its Pod Identity
   association.
3. `compositions/app` again. The chart starts the collector.

With `observability.enabled` false (the default) the plan changes only
`global.infra.version` in `autoheal_values`.

## Turning off observability

Turning `observability.enabled` off deletes the log group and the workspace we
created, with all their logs and metrics. AWS refuses to delete the protected
log group, which stops the apply before the workspace goes too. To turn it off
on purpose:

1. Export what you want to keep.
2. Apply this composition with `observability = { enabled = true,
   deletion_protection_enabled = false }`. The plan changes only the log
   group's protection.
3. Apply this composition with `observability.enabled` false, then
   `compositions/app`. The log group, the workspace and the collector role are
   deleted, then the chart stops the collector.

A brought log group or workspace is never deleted.

## Upgrading from 5.0.x or 5.1.x

5.2.0 adds the secret entry `runtime-service-token` and the
`runtime_service_token_secret` and `runtime_service_token` outputs: the apply
adds the token, the secret and its version. From 5.0.x the plan also changes
`global.infra.version` in `autoheal_values`, as 5.1.0 does. Chart
1.0.0-rc.23 and later need the entry, since api-server-go does not start
without it. The order of the other units depends on where the runner posts
tool results.

With `tool_response_url` on the runner load balancer's 8083, as in the
example:

1. This composition.
2. `compositions/aws-runner` 5.2.0 or later with the new `chart_version` and
   `runtime_service_token_secret` from the new output, in one apply. The
   api-server-go of chart 1.0.0-rc.22 ignores the token, so the new runner
   works with it.
3. `compositions/app` with chart 1.0.0-rc.23 or later.

No tool result is refused on the way. With the app first instead,
api-server-go refuses the old runner's tool results until the runner apply.

With an `https://` `tool_response_url` (through the edge), apply this
composition, then the app and the runner right after each other, in either
order. Chart 1.0.0-rc.22's proxy wants the callback key, which the new runner
no longer sends, and chart 1.0.0-rc.23 wants the token, which the old runner
does not send, so tool results are refused between the two applies. With no
`tool_response_url` (tool results through Temporal) the runner needs no
token: apply it with the new `chart_version` in any order.

With the token, the runner reads Secrets Manager before each start. Its
subnets need a route to the secretsmanager endpoint of the secret's region (a
VPC endpoint or a NAT gateway; `required_network_owner_actions` of
`compositions/aws-runner` lists it), and a brought KMS key must let the
instance role decrypt through Secrets Manager. A failed read keeps runner-go
from starting. systemd retries, but the instance stays healthy to the EC2
health check, so the Auto Scaling group does not replace it: after the runner
apply, check that runner-go is running on a new instance
(`systemctl status runner-go`).

If the apply fails because `<secrets_prefix>runtime-service-token` already
exists (added by hand, as the chart's upgrade note allows), import it and
apply again:

```sh
ARN=$(aws secretsmanager describe-secret --secret-id <secrets_prefix>runtime-service-token --query ARN --output text)
terragrunt import 'module.secrets.aws_secretsmanager_secret.this["runtime-service-token"]' "$ARN"
terragrunt apply
```

A secret scheduled for deletion needs `aws secretsmanager restore-secret
--secret-id <secrets_prefix>runtime-service-token` before the import. The
apply writes the generated token as a new version of the secret. If the app
already runs chart 1.0.0-rc.23 or later, restart api-server-go once the
chart's secrets sync has copied it, then apply the runner.

`runner-callback-token`, its two outputs and the runner's
`tool_response_token_secret` stay for chart 1.0.0-rc.22 and earlier; later
charts do not read them.

## Upgrading from 4.x

With `create_tenant_bucket` true (the default), 5.0.0 passes the tenant bucket
to the chart by name, as `global.infra.objectStore.tenantBucket`, which charts
before 1.0.0-rc.17 reject. The roles then reach only that bucket. First check
that no other bucket holds the install's data:

```bash
aws s3api list-buckets --prefix <tenant_bucket_prefix> --query 'Buckets[].Name'
```

It should list `<tenant_bucket_prefix><tenant_id>` and, with the default prefix
(`<id>-`), the attachments and artifacts buckets. Any other bucket there was
made by hand; do not upgrade until its objects are moved. Then apply in this
order:

1. `compositions/app` with chart 1.0.0-rc.17 or later, still on the 4.x infra
   values. Those charts work with them: an existing install keeps its tenant
   ID, so `<tenant_bucket_prefix><tenant id>` is still the bucket we created.
2. This composition. From 4.8.x the plan changes `autoheal_values` and the
   api-server and agents-worker role policies, nothing else: the api-server
   role gets `s3:PutObjectTagging` on the tenant bucket's objects, and both
   roles reach the tenant bucket by its exact ARN. From 4.7.x it also adds the
   4.8.0 runner callback key; see "Upgrading from 4.7.x".
3. `compositions/app` again, to pass the new values.

With roles a central team created (`existing_api_server_role_arn`,
`existing_agents_worker_role_arn`) step 2 changes no policy, only the
`required_role_policies` output. Ask that team to replace the inline policies
on those roles with the ones in the output. Until then api-server-go cannot
save large tool outputs.

With `create_tenant_bucket = false` nothing new reaches the chart: apply this
composition, then `compositions/app`, with any chart that takes the 4.x values.

With `create_tenant_bucket` true (the default) the install then holds one
tenant: api-server-go refuses to create more. Set `create_tenant_bucket = false`
on a new install to keep one bucket per tenant, made by api-server-go.

A new install made with 4.x and chart 1.0.0-rc.17 or later got a random tenant
ID, and its migration Job logged a warning that it could not create the tenant
bucket. Steps 2 and 3 fix it: the next migration Job finds the bucket by name.

## Upgrading from 4.7.x

4.8.0 adds the secret entry `runner-callback-token` and the
`runner_callback_secret` and `runner_callback_token` outputs: the apply adds
the key and its entry and changes nothing else.

## Upgrading from 3.x

4.0.0 removes the runner. The first 4.x apply destroys the runner Auto Scaling
group, its launch template, role and security group, the runner subnets of a
VPC we created, and the internal load balancer the runner used (Temporal on
7233, tool results on 8083). With an `edge_mode` other than `loadbalancer` it
also destroys the AWS Load Balancer Controller role, which only that mode uses
now. No runner remains, so sandboxes do not run until you run one elsewhere;
until then keep the chart's `global.sandbox.enabled` off, its default. Delete
the runner inputs (`autoheal_version`, `runner_*`); the old
`existing_network.runner_subnet_ids` is ignored. Apply in this order:

1. `compositions/app` with chart 1.0.0-rc.11 or later, still on the 3.x
   infra values. Its defaults turn the runner load balancers and sandboxes off,
   which removes the chart's TargetGroupBindings for the Temporal and tool
   results target groups before step 2 deletes those target groups.
2. This composition.
3. `compositions/app` again.

From 4.6.0, `runner_lb_enabled = true` brings that load balancer back for
`compositions/aws-runner`. Coming straight from 3.x with it set, the apply
keeps the 3.x load balancer and its target groups (a `moved` block), so its DNS
name does not change. The 3.x runner Auto Scaling group is still destroyed:
create the new runner with `compositions/aws-runner` after the app is applied.

## Tests

```bash
terraform init -backend=false
terraform test
```

`tests/` plans each case against mocked providers: `create.tftest.hcl` (case 1,
each edge mode, the optional blocks, cluster access, the edge load balancer's
tags and observability), `bring.tftest.hcl`
(case 2, the hybrid case, each guard on a brought resource and the owner's
actions for a brought cluster) and `validation.tftest.hcl` (the plan-time checks
on inputs).
