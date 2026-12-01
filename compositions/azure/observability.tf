# Observability: where the chart's collector sends Autoheal's own logs and
# metrics, and the identity it sends them with. Off by default, because the
# chart's collector then adds a root DaemonSet and a ClusterRole to the cluster.
# With observability.enabled we create
#
#   log analytics   log-<id>, a Log Analytics workspace that keeps the logs for
#                   observability.log_retention_days. Key access is off; people
#                   read it with their Entra sign-in.
#   app insights    appi-<id>, a workspace-based Application Insights resource
#                   on that workspace. The collector gateway sends logs to it.
#                   Key access is off, so only an Entra token can write.
#   monitor         amw-<id>, an Azure Monitor workspace (managed Prometheus).
#                   Azure creates its default data collection rule and endpoint
#                   in a managed resource group; the gateway sends metrics to
#                   that endpoint with Prometheus remote write.
#   identity        collector: a user-assigned identity federated to the
#                   gateway's service account (autoheal-collector-gateway),
#                   with Monitoring Metrics Publisher on the Application
#                   Insights resource and on the data collection rule. Nothing
#                   else.
#
# existing_log_analytics_workspace_id and existing_monitor_workspace_id use a
# workspace the customer already has, in subscription_id. We then create none
# and grant the identity on the brought monitor workspace's default data
# collection rule, which sits in the workspace's managed resource group, so the
# deployer needs to be able to assign roles there. The Application Insights
# resource is always ours.
#
# The gateway reaches *.in.applicationinsights.azure.com and the data
# collection endpoint (*.metrics.ingest.monitor.azure.com) over the public
# Azure Monitor endpoints. A cluster whose egress goes through a firewall must
# allow them. Private ingestion through an Azure Monitor Private Link Scope is
# not set up here.
#
# With observability.enabled false (the default) we create none of this and
# write no global.infra.observability or identities.collector.

locals {
  observability_enabled = var.observability.enabled

  create_log_analytics_workspace = local.observability_enabled && var.existing_log_analytics_workspace_id == ""
  create_monitor_workspace       = local.observability_enabled && var.existing_monitor_workspace_id == ""

  log_analytics_workspace_id = (
    var.existing_log_analytics_workspace_id != "" ? var.existing_log_analytics_workspace_id :
    one(azurerm_log_analytics_workspace.this[*].id)
  )

  monitor_workspace = (
    var.existing_monitor_workspace_id != "" ? one(data.azurerm_monitor_workspace.existing) :
    one(azurerm_monitor_workspace.this)
  )
  monitor_workspace_name = (
    var.existing_monitor_workspace_id != "" ? split("/", var.existing_monitor_workspace_id)[8] : "amw-${local.id}"
  )

  # The default rule and endpoint of the monitor workspace. Their IDs are known
  # only after the workspace exists, so the data sources below read them at
  # apply for a workspace we create.
  monitor_dcr_id = try(local.monitor_workspace.default_data_collection_rule_id, "")
  monitor_dce_id = try(local.monitor_workspace.default_data_collection_endpoint_id, "")

  # global.infra.observability for the chart. The connection string names the
  # ingestion endpoint and the resource; with key access off it lets no one
  # write without an Entra token, so it is not a secret.
  observability_values = local.observability_enabled ? {
    applicationInsightsConnectionString = nonsensitive(one(azurerm_application_insights.this[*].connection_string))
    prometheusRemoteWriteUrl = format(
      "%s/dataCollectionRules/%s/streams/Microsoft-PrometheusMetrics/api/v1/write?api-version=2023-04-24",
      trimsuffix(one(data.azurerm_monitor_data_collection_endpoint.default[*].metrics_ingestion_endpoint), "/"),
      one(data.azurerm_monitor_data_collection_rule.default[*].immutable_id),
    )
  } : null
}

resource "azurerm_log_analytics_workspace" "this" {
  count = local.create_log_analytics_workspace ? 1 : 0

  name                         = "log-${local.id}"
  resource_group_name          = local.rg
  location                     = var.location
  sku                          = "PerGB2018"
  retention_in_days            = var.observability.log_retention_days
  local_authentication_enabled = false

  tags = var.tags
}

resource "azurerm_application_insights" "this" {
  count = local.observability_enabled ? 1 : 0

  name                         = "appi-${local.id}"
  resource_group_name          = local.rg
  location                     = var.location
  workspace_id                 = local.log_analytics_workspace_id
  application_type             = "other"
  local_authentication_enabled = false

  tags = var.tags
}

resource "azurerm_monitor_workspace" "this" {
  count = local.create_monitor_workspace ? 1 : 0

  name                = "amw-${local.id}"
  resource_group_name = local.rg
  location            = var.location

  tags = var.tags
}

# A brought workspace is read, so a wrong ID stops the plan.
data "azurerm_log_analytics_workspace" "existing" {
  count = local.observability_enabled && var.existing_log_analytics_workspace_id != "" ? 1 : 0

  name                = split("/", var.existing_log_analytics_workspace_id)[8]
  resource_group_name = split("/", var.existing_log_analytics_workspace_id)[4]
}

data "azurerm_monitor_workspace" "existing" {
  count = local.observability_enabled && var.existing_monitor_workspace_id != "" ? 1 : 0

  name                = split("/", var.existing_monitor_workspace_id)[8]
  resource_group_name = split("/", var.existing_monitor_workspace_id)[4]
}

data "azurerm_monitor_data_collection_rule" "default" {
  count = local.observability_enabled ? 1 : 0

  name                = split("/", local.monitor_dcr_id)[8]
  resource_group_name = split("/", local.monitor_dcr_id)[4]
}

data "azurerm_monitor_data_collection_endpoint" "default" {
  count = local.observability_enabled ? 1 : 0

  name                = split("/", local.monitor_dce_id)[8]
  resource_group_name = split("/", local.monitor_dce_id)[4]
}

module "collector_identity" {
  source = "../../modules/azure/workload-identity"
  count  = local.observability_enabled ? 1 : 0

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["collector"]
  tags        = var.tags

  resource_group_name = local.rg
  location            = var.location
  oidc_issuer_url     = local.oidc_issuer

  federated_service_accounts = local.create_cluster ? local.federated_service_accounts.collector : []

  kv_role_enabled   = false
  blob_role_enabled = false
  acr_pull_enabled  = false
}

# Application Insights takes Entra-signed logs from a principal with Monitoring
# Metrics Publisher on it; the data collection rule takes remote-written
# metrics the same way.
resource "azurerm_role_assignment" "collector_app_insights" {
  count = local.observability_enabled && var.create_role_assignments ? 1 : 0

  scope                = azurerm_application_insights.this[0].id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = module.collector_identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "collector_dcr" {
  count = local.observability_enabled && var.create_role_assignments ? 1 : 0

  scope                = local.monitor_dcr_id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = module.collector_identity[0].principal_id
  principal_type       = "ServicePrincipal"
}
