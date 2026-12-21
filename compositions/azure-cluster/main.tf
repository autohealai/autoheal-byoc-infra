# The cluster step for a brought AKS cluster. compositions/azure never reads the
# cluster, so it needs no access to it. This composition, run after that one,
# does the cluster side:
#
#   - reads the cluster (Azure Kubernetes Service Cluster User Role), for its
#     OIDC issuer, API endpoint and CA certificate, or takes them from
#     cluster_details when whoever runs it may not read the cluster;
#   - checks that the OIDC issuer is on, and warns when the Key Vault secrets
#     provider add-on is off (only when it reads the cluster), or warns when a
#     given issuer is not in the expected tenant;
#   - federates each Autoheal identity to the chart's service accounts through
#     that issuer, so pods get Entra tokens with no stored credential;
#   - outputs the cluster connection details for compositions/app.
#
# The federated credentials are created in the identities' subscription, the
# subscription of compositions/azure. Nothing is created in the cluster's.

data "azurerm_kubernetes_cluster" "this" {
  count = local.read_cluster ? 1 : 0

  provider            = azurerm.cluster
  name                = var.cluster.name
  resource_group_name = var.cluster.resource_group
}

# The deployer's tenant, to compare with the tenant in a given issuer.
data "azurerm_client_config" "current" {
  count = local.read_cluster ? 0 : 1
}

locals {
  # False when cluster_details is given: the cluster is then not read.
  read_cluster = var.cluster_details == null

  # Attributes of the cluster are read one by one, not as one object, which
  # would carry the sensitive marking of kube_config to all of them.
  oidc_issuer_url = local.read_cluster ? data.azurerm_kubernetes_cluster.this[0].oidc_issuer_url : var.cluster_details.oidc_issuer_url

  # The tenant in an issuer of the form https://<region>.oic.prod-aks.azure.com/<tenant>/<id>/.
  # Empty for the older form https://oidc.prod-aks.azure.com/<id>/, which has none.
  issuer_tenant = lower(try(regex("(?i)^https://[^/]+\\.oic\\.prod-aks\\.azure\\.[^/]+/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})/[^/]+/$", local.oidc_issuer_url)[0], ""))

  # The tenant a given issuer should be in: cluster_details.tenant_id when the
  # cluster is in another tenant, else the deployer's. Empty when the cluster is
  # read.
  deployer_tenant = lower(try(data.azurerm_client_config.current[0].tenant_id, ""))
  expected_tenant = local.read_cluster ? "" : (var.cluster_details.tenant_id != "" ? lower(var.cluster_details.tenant_id) : local.deployer_tenant)

  # One credential per identity and service account. The name matches the one
  # compositions/azure gives a cluster it creates, and the one infra 3.x gave a
  # brought cluster, so import_federated_credentials finds them.
  federated_credentials = merge([
    for key, identity in var.federation.identities : {
      for sa in identity.service_accounts : "${key}/${sa.namespace}-${sa.service_account}" => {
        identity_id = identity.identity_id
        name        = "${sa.namespace}-${sa.service_account}"
        subject     = "system:serviceaccount:${sa.namespace}:${sa.service_account}"
      }
    }
  ]...)
}

resource "azurerm_federated_identity_credential" "this" {
  for_each = local.federated_credentials

  name                      = each.value.name
  user_assigned_identity_id = each.value.identity_id
  audience                  = ["api://AzureADTokenExchange"]
  issuer                    = local.oidc_issuer_url
  subject                   = each.value.subject

  depends_on = [terraform_data.cluster_guard]
}

import {
  for_each = var.import_federated_credentials ? local.federated_credentials : {}
  to       = azurerm_federated_identity_credential.this[each.key]
  id       = "${each.value.identity_id}/federatedIdentityCredentials/${each.value.name}"
}

# The chart authenticates with workload identity, which needs the OIDC issuer.
# With cluster_details the cluster is not read, so its owner confirms the issuer
# is on.
resource "terraform_data" "cluster_guard" {
  lifecycle {
    precondition {
      condition     = local.read_cluster ? data.azurerm_kubernetes_cluster.this[0].oidc_issuer_enabled && local.oidc_issuer_url != "" : true
      error_message = "AKS cluster ${var.cluster.name} has no OIDC issuer. Turn it on, with workload identity: az aks update --enable-oidc-issuer --enable-workload-identity."
    }
  }
}

# A given issuer is not checked against the cluster, which is not read. Its
# tenant is compared with the expected one, which catches an issuer copied from
# a cluster of another tenant. That is a warning, not a stop. A cluster in
# another tenant works, since the chart signs its pods in to the identities'
# tenant: cluster_details.tenant_id names that tenant, and the warning goes.
check "issuer_tenant" {
  assert {
    condition     = local.read_cluster || local.issuer_tenant == "" || local.issuer_tenant == local.expected_tenant
    error_message = "cluster_details.oidc_issuer_url is in tenant ${local.issuer_tenant}, not in ${local.expected_tenant}, the ${try(var.cluster_details.tenant_id, "") != "" ? "tenant in cluster_details.tenant_id" : "deployer's tenant"}. If the cluster is in tenant ${local.issuer_tenant}, set cluster_details.tenant_id to it. Otherwise copy the issuer of ${var.cluster.name} again: az aks show --resource-group ${var.cluster.resource_group} --name ${var.cluster.name} --query oidcIssuerProfile.issuerUrl --output tsv."
  }
}

# The chart mounts the vault with the Secrets Store CSI driver and its Azure Key
# Vault provider. The AKS add-on is one way to run them; a cluster owner may
# install them another way, which the cluster resource does not show. So a
# cluster without the add-on gets a warning, not a stop. Without the driver the
# app apply stops on the missing SecretProviderClass kind. With cluster_details
# the cluster is not read, and its owner confirms the driver.
check "keyvault_csi_driver" {
  assert {
    condition     = local.read_cluster ? length(data.azurerm_kubernetes_cluster.this[0].key_vault_secrets_provider) > 0 : true
    error_message = "AKS cluster ${var.cluster.name} does not have the Key Vault secrets provider add-on. The chart needs the Secrets Store CSI driver with the Azure Key Vault provider. If the cluster runs them from another install, ignore this. Otherwise turn the add-on on: az aks enable-addons --addons azure-keyvault-secrets-provider."
  }
}
