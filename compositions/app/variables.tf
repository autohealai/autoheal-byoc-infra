variable "cluster" {
  type = object({
    cloud          = string
    name           = string
    endpoint       = string
    ca_certificate = string
    resource_group = optional(string, "")
    region         = optional(string, "")
    vpc_id         = optional(string, "")
  })
  description = "The cluster output of the infra composition, or of compositions/azure-cluster for an AKS cluster you bring: cloud (azure or aws), name, API endpoint, base64 CA certificate, and resource_group (Azure) or region and vpc_id (AWS)."

  validation {
    condition     = contains(["azure", "aws"], var.cluster.cloud)
    error_message = "cluster.cloud must be azure or aws."
  }

  validation {
    condition     = var.cluster.cloud != "aws" || var.cluster.region != ""
    error_message = "cluster.region is required on AWS: aws eks get-token needs it."
  }

  # Without an endpoint the providers have no cluster to talk to, or take one
  # from the host's environment, which may be another cluster.
  validation {
    condition     = var.cluster.endpoint != ""
    error_message = "cluster.endpoint is empty. For an AKS cluster you bring, pass the cluster output of compositions/azure-cluster, not of compositions/azure. When that step has cluster_details, give its endpoint and ca_certificate."
  }
}

variable "infra_values" {
  type        = any
  description = "The autoheal_values output of the infra composition. Passed to the chart first, so values-customer.yaml cannot override what it does not set."
}

variable "customer_values" {
  type        = string
  default     = ""
  description = "Contents of values-customer.yaml, e.g. file(\"values-customer.yaml\"). Merged after infra_values, like a second -f flag, so a key set in both takes the value from here. Must not set global.infra, which would replace what the infra folder computed."
}

variable "chart_version" {
  type        = string
  description = "Autoheal chart version, e.g. 1.0.0. Every service, Temporal, Zitadel and the proxy share it (chart_version in versions.hcl in the examples)."

  validation {
    condition     = can(regex("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$", var.chart_version))
    error_message = "chart_version must be a semantic version such as 1.0.0 or 1.1.0-rc.1."
  }
}

variable "chart_repository" {
  type        = string
  default     = "oci://public.ecr.aws/e4h3h0d9/charts"
  description = "Where the chart comes from: an OCI or HTTPS chart repository (the chart named autoheal in it), or a local path to the chart directory or packaged .tgz for testing a chart that is not published."
}

variable "namespace" {
  type        = string
  default     = "autoheal"
  description = "Kubernetes namespace for the release. Created when missing, unless create_namespace = false. Must match service_accounts.namespace in the infra folder, where the workload identities are federated."
}

variable "create_namespace" {
  type        = bool
  default     = true
  description = "Create the namespace when it is missing. Set false when the cluster owner created it and the deployer has rights in that namespace only (for example Azure Kubernetes Service RBAC Admin scoped to it): creating a namespace needs a cluster-wide right."
}

variable "release_name" {
  type        = string
  default     = "autoheal"
  description = "Helm release name."
}

variable "kubelogin_login_mode" {
  type        = string
  default     = "azurecli"
  description = "kubelogin --login mode on AKS: azurecli, workloadidentity, spn, msi or devicecode. Ignored on AWS."

  validation {
    condition     = contains(["azurecli", "workloadidentity", "spn", "msi", "devicecode", "interactive"], var.kubelogin_login_mode)
    error_message = "kubelogin_login_mode must be azurecli, workloadidentity, spn, msi, devicecode or interactive."
  }
}

variable "timeout" {
  type        = number
  default     = 1200
  description = "Seconds Helm waits for the release to become ready before it rolls back."
}

variable "aws_load_balancer_controller" {
  type = object({
    enabled       = optional(bool, false)
    chart_version = optional(string, "3.6.0")
    repository    = optional(string, "https://aws.github.io/eks-charts")
    values        = optional(string, "")
  })
  default     = {}
  description = "Install the AWS Load Balancer Controller in kube-system before the chart (EKS only; ignored on Azure). Set enabled = true in loadbalancer mode or with runner_lb_enabled when compositions/aws created the cluster or its controller role (create_load_balancer_controller_role); leave it false on a cluster that already runs one, or when compositions/aws creates no load balancer. values is a YAML document merged over the composition's settings, for example image.repository for a private VPC without a NAT gateway."
}
