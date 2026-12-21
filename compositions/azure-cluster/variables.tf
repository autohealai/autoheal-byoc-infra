variable "cluster" {
  type = object({
    name            = string
    resource_group  = string
    subscription_id = string
  })
  description = "The cluster output of compositions/azure: name, resource_group and subscription_id of the brought cluster. Its other attributes are ignored."
}

variable "federation" {
  type = object({
    subscription_id = string
    identities = map(object({
      identity_id = string
      service_accounts = list(object({
        namespace       = string
        service_account = string
      }))
    }))
  })
  description = "The federation output of compositions/azure: subscription_id, where the identities are, and per identity its resource ID and the chart service accounts it trusts. Null when compositions/azure created the cluster, which this composition is not for."

  validation {
    condition     = var.federation != null
    error_message = "federation is null: compositions/azure created the cluster and federated the identities to it already. This composition is only for a brought cluster (existing_aks_cluster_id)."
  }

  validation {
    condition = var.federation == null ? true : alltrue([
      for identity in values(var.federation.identities) :
      can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.ManagedIdentity/userAssignedIdentities/[^/]+$", identity.identity_id))
    ])
    error_message = "Every federation.identities[*].identity_id must be the resource ID of a Microsoft.ManagedIdentity/userAssignedIdentities resource."
  }
}

variable "cluster_details" {
  type = object({
    oidc_issuer_url = string
    endpoint        = optional(string, "")
    ca_certificate  = optional(string, "")
    tenant_id       = optional(string, "")
  })
  default     = null
  description = "Set it when whoever runs this step may not read the cluster. The cluster is then not read: the federated credentials trust oidc_issuer_url, which is not checked against the cluster, and the cluster output carries endpoint and ca_certificate (base64). Give both when compositions/app installs the chart; leave both out when your own pipeline does. tenant_id: the cluster's Microsoft Entra tenant, only when it is not the deployer's; the plan warns when the issuer names another tenant than this one, or than the deployer's when it is empty. The cluster owner confirms the OIDC issuer, workload identity and the Secrets Store CSI driver, which are not checked. Null (the default): the cluster is read."

  validation {
    condition     = var.cluster_details == null ? true : can(regex("^https://[^/?#\\s]+(/[^/?#\\s]+)+/$", var.cluster_details.oidc_issuer_url))
    error_message = "cluster_details.oidc_issuer_url must be the issuer as az aks show --query oidcIssuerProfile.issuerUrl prints it: https://, and a / at the end."
  }

  validation {
    condition     = var.cluster_details == null ? true : var.cluster_details.endpoint == "" || can(regex("^https://[^/?#:\\s]+(:[0-9]+)?/?$", var.cluster_details.endpoint))
    error_message = "cluster_details.endpoint must be the cluster's API server address, such as https://<cluster>.hcp.<region>.azmk8s.io:443, or empty."
  }

  validation {
    condition     = var.cluster_details == null ? true : var.cluster_details.ca_certificate == "" || can(regex("^-----BEGIN CERTIFICATE-----", base64decode(var.cluster_details.ca_certificate)))
    error_message = "cluster_details.ca_certificate must be the cluster's CA certificate in base64, as certificate-authority-data in a kubeconfig, or empty."
  }

  validation {
    condition     = var.cluster_details == null ? true : var.cluster_details.tenant_id == "" || can(regex("(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.cluster_details.tenant_id))
    error_message = "cluster_details.tenant_id must be a tenant ID (a GUID), or empty."
  }

  # The API server's certificate is signed by the cluster's own CA, so an
  # endpoint without it fails TLS in compositions/app, and the CA alone is of
  # no use.
  validation {
    condition     = var.cluster_details == null ? true : (var.cluster_details.endpoint == "") == (var.cluster_details.ca_certificate == "")
    error_message = "cluster_details needs endpoint and ca_certificate together, or neither: the API server's certificate is signed by the cluster's own CA."
  }
}

variable "import_federated_credentials" {
  type        = bool
  default     = false
  description = "Import the federated credentials instead of creating them. Set it for one apply when upgrading from infra 3.x with a brought cluster, after removing the credentials from the state of compositions/azure (see the README), so pods keep their federation through the upgrade. Leave false for a new install."
}
