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
#                   Key access is off, so only an Entra token can write. Its
#                   retention matches the workspace's, so its tables do not
#                   fall back to the Application Insights default of 90 days.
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
# resource is always ours. A brought monitor workspace must still have the
# default rule and endpoint Azure made with it; the plan stops if not.
#
# The gateway reaches *.in.applicationinsights.azure.com and the data
# collection endpoint (*.metrics.ingest.monitor.azure.com) over the public
# Azure Monitor endpoints. A cluster whose egress goes through a firewall must
# allow them. Private ingestion through an Azure Monitor Private Link Scope is
# not set up here.
#
# Turning observability.enabled off deletes what we created. The Log Analytics
# workspace is soft deleted: Azure keeps it 14 days, and an apply that creates
# log-<id> again in the same resource group and region within that time
# recovers it with its logs. The Azure Monitor workspace and its metrics are
# deleted for good. A resource lock would not help: Terraform removes the lock
# first. Export what you need before turning it off.
#
# With observability.enabled false (the default) we create none of this and
# write no global.infra.observability or identities.collector.

locals {
  observability_enabled = var.observability.enabled

  bring_log_analytics_workspace  = local.observability_enabled && var.existing_log_analytics_workspace_id != ""
  bring_monitor_workspace        = local.observability_enabled && var.existing_monitor_workspace_id != ""
  create_log_analytics_workspace = local.observability_enabled && !local.bring_log_analytics_workspace
  create_monitor_workspace       = local.observability_enabled && !local.bring_monitor_workspace

  log_analytics_workspace_id = (
    local.bring_log_analytics_workspace ? var.existing_log_analytics_workspace_id :
    one(azurerm_log_analytics_workspace.this[*].id)
  )

  # Application Insights takes only these retention values. It keeps its
  # tables as long as the workspace: the value we set on a workspace we create,
  # or the smallest value that covers a brought workspace's retention.
  app_insights_retention_values = [30, 60, 90, 120, 180, 270, 365, 550, 730]
  app_insights_retention_days = (
    local.bring_log_analytics_workspace ? try(min([
      for d in local.app_insights_retention_values : d
      if d >= data.azurerm_log_analytics_workspace.existing[0].retention_in_days
    ]...), 730) :
    var.observability.log_retention_days
  )

  monitor_workspace = (
    local.bring_monitor_workspace ? one(data.azurerm_monitor_workspace.existing) :
    one(azurerm_monitor_workspace.this)
  )
  monitor_workspace_name = (
    local.bring_monitor_workspace ? split("/", var.existing_monitor_workspace_id)[8] : "amw-${local.id}"
  )

  # The default rule and endpoint of the monitor workspace, in its managed
  # resource group (MA_<workspace>_<region>_managed). Their IDs are known only
  # after the workspace exists, so the data sources below read them at apply
  # for a workspace we create.
  monitor_dcr_id             = try(local.monitor_workspace.default_data_collection_rule_id, "")
  monitor_dce_id             = try(local.monitor_workspace.default_data_collection_endpoint_id, "")
  monitor_dcr_resource_group = try(split("/", local.monitor_dcr_id)[4], "")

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
  retention_in_days            = local.app_insights_retention_days
  local_authentication_enabled = false

  tags = var.tags
}

resource "azurerm_monitor_workspace" "this" {
  count = local.create_monitor_workspace ? 1 : 0

  name                = "amw-${local.id}"
  resource_group_name = local.rg
  location            = var.location

  tags = var.tags

  lifecycle {
    postcondition {
      condition     = self.default_data_collection_rule_id != "" && self.default_data_collection_endpoint_id != ""
      error_message = "Azure Monitor workspace ${local.monitor_workspace_name} has no default data collection rule or endpoint. Azure makes both in the workspace's managed resource group when it creates the workspace, and the collector sends metrics through them. Check with: az monitor account show --ids <workspace ID> --query defaultIngestionSettings. Use a workspace that has both."
    }
  }
}

# A brought workspace is read, so a wrong ID stops the plan. The subscription
# checks run before the read, so a workspace in another subscription gets
# their message instead of a bare "not found".
data "azurerm_log_analytics_workspace" "existing" {
  count = local.bring_log_analytics_workspace ? 1 : 0

  name                = split("/", var.existing_log_analytics_workspace_id)[8]
  resource_group_name = split("/", var.existing_log_analytics_workspace_id)[4]

  lifecycle {
    precondition {
      condition     = lower(split("/", var.existing_log_analytics_workspace_id)[2]) == lower(var.subscription_id)
      error_message = "existing_log_analytics_workspace_id must be in subscription_id (${var.subscription_id}). This composition reads it with that subscription."
    }
  }
}

data "azurerm_monitor_workspace" "existing" {
  count = local.bring_monitor_workspace ? 1 : 0

  name                = split("/", var.existing_monitor_workspace_id)[8]
  resource_group_name = split("/", var.existing_monitor_workspace_id)[4]

  lifecycle {
    precondition {
      condition     = lower(split("/", var.existing_monitor_workspace_id)[2]) == lower(var.subscription_id)
      error_message = "existing_monitor_workspace_id must be in subscription_id (${var.subscription_id}). This composition reads it, and grants on its default data collection rule, with that subscription."
    }
    # Stops the plan here, with this message, before the rule and endpoint
    # lookups and the role grants fail on an empty ID.
    postcondition {
      condition     = self.default_data_collection_rule_id != "" && self.default_data_collection_endpoint_id != ""
      error_message = "Azure Monitor workspace ${local.monitor_workspace_name} has no default data collection rule or endpoint. Azure makes both in the workspace's managed resource group when it creates the workspace, and the collector sends metrics through them. Check with: az monitor account show --ids <workspace ID> --query defaultIngestionSettings. Use a workspace that has both."
    }
  }
}

data "azurerm_monitor_data_collection_rule" "default" {
  count = local.observability_enabled ? 1 : 0

  name                = split("/", local.monitor_dcr_id)[8]
  resource_group_name = local.monitor_dcr_resource_group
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
