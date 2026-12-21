# The identities' subscription, from the federation input of compositions/azure.
# The federated credentials are created there.
provider "azurerm" {
  features {}
  subscription_id                 = var.federation.subscription_id
  resource_provider_registrations = "none"
}

# The cluster's subscription. Only the cluster is read through it, so nothing is
# created there and no resource provider is registered. With cluster_details
# nothing is read through it either, so it points at the identities'
# subscription, which the deployer can reach.
provider "azurerm" {
  alias = "cluster"
  features {}
  subscription_id                 = var.cluster_details == null ? var.cluster.subscription_id : var.federation.subscription_id
  resource_provider_registrations = "none"
}
