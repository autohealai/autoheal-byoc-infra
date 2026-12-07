# Module-specific inputs. Naming/tagging inputs (namespace, environment, name,
# attributes, tags, ...) are declared in label.tf and feed modules/_shared/label.
# The VMSS is named from the label id; its user-assigned identity is <id>-uai.

variable "resource_group_name" {
  type        = string
  description = "Resource group the VMSS lands in (created by the composition)."
}

variable "location" {
  type        = string
  description = "Azure region."
}

variable "subnet_id" {
  type        = string
  description = "Runner subnet id (snet-runner from compositions/azure-runner, or the customer's). Egress is via that subnet's NAT gateway; the VMSS gets no public IP."
}

variable "acr_id" {
  type        = string
  default     = ""
  description = "ACR resource ID to grant the runner identity AcrPull on. Used only when acr_pull_enabled is true."
}

variable "acr_pull_enabled" {
  type        = bool
  default     = false
  description = "Grant the runner identity AcrPull on acr_id. Plan-time bool: acr_id is computed when the ACR is created in the same apply, so it cannot gate count. Leave false when images come from a public registry."
}

variable "acr_name" {
  type        = string
  default     = ""
  description = "ACR name for `az acr login -n` in the credential-refresh timer. Empty means the images are public: no Azure CLI is installed and no login runs."
}

variable "temporal_host" {
  type        = string
  description = "Temporal frontend host:port the runner polls, set as TEMPORAL_HOST: the chart's runner host on 443, e.g. runner.autoheal.acme.example:443, or the private address of a Temporal load balancer on 7233."
}

variable "temporal_tls" {
  type        = bool
  default     = true
  description = "Dial Temporal over TLS (TEMPORAL_TLS). True for the chart's runner host; false only for a Temporal load balancer on a private route."
}

variable "temporal_server_name" {
  type        = string
  default     = ""
  description = "Name the runner checks in the Temporal certificate (TEMPORAL_SERVER_NAME). Empty means the host of temporal_host."
}

variable "temporal_token" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Key the runner sends with each Temporal call (TEMPORAL_TOKEN): the vault entry runner-token that the chart's proxy checks on the runner host. Written to a root-only file on the VMs. Empty sends none."
}

variable "temporal_ca_certificate" {
  type        = string
  default     = ""
  description = "PEM of the CA that signed the Temporal certificate, when the system trust store does not have it, such as a private CA on the edge or on a Temporal VM. Through the edge, runner-go trusts it in addition to the system CAs (SSL_CERT_DIR). With temporal_ip, only runner-go's Temporal client trusts it (TEMPORAL_TLS_CA_FILE), which needs a runner-go that reads that variable. Empty adds none."

  validation {
    condition     = var.temporal_ca_certificate == "" || can(regex("-----BEGIN CERTIFICATE-----", var.temporal_ca_certificate))
    error_message = "temporal_ca_certificate must be empty or a PEM certificate."
  }
}

variable "custom_ca_certificate" {
  type        = string
  default     = ""
  description = "PEM of private root CAs, one after another, that runner-go and every sandbox it creates trust on top of the public CAs: the same PEM as the vault entry of the chart's global.trust.caVaultEntry. Written to /opt/runner-go/ca/custom-ca.pem, the path runner-go reads by default. Changing it reimages the VMs. Empty adds none."

  # runner-go stops at startup on anything but certificates it can read, and
  # Go's PEM reader needs each BEGIN and END line on a line of its own.
  validation {
    condition = var.custom_ca_certificate == "" || (
      length(regexall("(?m)^-----BEGIN CERTIFICATE-----[ \\t\\r]*$", var.custom_ca_certificate)) > 0 &&
      length(regexall("-----BEGIN ", var.custom_ca_certificate)) == length(regexall("(?m)^-----BEGIN CERTIFICATE-----[ \\t\\r]*$", var.custom_ca_certificate)) &&
      length(regexall("-----END ", var.custom_ca_certificate)) == length(regexall("(?m)^-----END CERTIFICATE-----[ \\t\\r]*$", var.custom_ca_certificate)) &&
      length(regexall("-----BEGIN ", var.custom_ca_certificate)) == length(regexall("-----END ", var.custom_ca_certificate))
    )
    error_message = "custom_ca_certificate must be empty or PEM certificates only: every -----BEGIN CERTIFICATE----- and -----END CERTIFICATE----- on a line of its own, and no other PEM block, such as a private key or a CRL."
  }

  validation {
    condition     = length(var.custom_ca_certificate) <= 40000
    error_message = "custom_ca_certificate must be at most 40,000 characters: Azure caps the custom data at 64 KB."
  }
}

variable "tool_response_callback_url" {
  type        = string
  default     = ""
  description = "URL the runner posts sandbox tool results to, set as SANDBOX_TOOL_RESPONSE_CALLBACK_URL: the api-server-go internal listener, e.g. http://10.60.15.253:8083/api/v1/internal/sandbox-tool-responses. Empty leaves it unset and tool results go through Temporal only."

  validation {
    condition     = var.tool_response_callback_url == "" || can(regex("^https?://[^\\s]+$", var.tool_response_callback_url))
    error_message = "tool_response_callback_url must be empty or an http(s) URL."
  }
}

variable "tool_response_token" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Key the runner sends with each tool result it posts (SANDBOX_TOOL_RESPONSE_CALLBACK_TOKEN): the vault entry runner-callback-token that the chart's proxy checks on the edge's tool-result route (chart 1.0.0-rc.16 to 1.0.0-rc.22). Written to a root-only file on the VMs. Empty sends none."

  validation {
    condition     = var.tool_response_token == "" || can(regex("^[A-Za-z0-9]{32,}$", var.tool_response_token))
    error_message = "tool_response_token must be letters and digits, at least 32 of them: it is written as one line of an environment file."
  }
}

variable "runtime_service_token" {
  type        = string
  default     = ""
  sensitive   = true
  description = "Token the runner sends as a Bearer token with each tool result it posts (RUNTIME_SERVICE_TOKEN): the vault entry runtime-service-token that api-server-go checks on its internal listener, to the runner load balancer on 8083 or through the edge. Chart 1.0.0-rc.23 and later need it whenever tool_response_callback_url is set. Written to a root-only file on the VMs. Empty sends none."

  validation {
    condition     = var.runtime_service_token == "" || can(regex("^[A-Za-z0-9]{32,}$", var.runtime_service_token))
    error_message = "runtime_service_token must be letters and digits, at least 32 of them: it is written as one line of an environment file."
  }
}

variable "temporal_ip" {
  type        = string
  default     = ""
  description = "Public IP of a Temporal VM (the temporal_ip output of compositions/azure-temporal). When set, runner-go runs on a Docker network of its own (runner_network_cidr) and the VM rejects TCP 7233 to this IP from every other container, sandboxes included. Empty changes nothing."

  validation {
    condition     = var.temporal_ip == "" || (can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}$", var.temporal_ip)) && can(cidrhost("${var.temporal_ip}/32", 0)))
    error_message = "temporal_ip must be empty or an IPv4 address."
  }
}

variable "runner_network_cidr" {
  type        = string
  default     = "172.31.255.240/28"
  description = "Address range of runner-go's own Docker network, used only with temporal_ip. Containers from this range may reach temporal_ip on TCP 7233; no others. It must not overlap the VNet, the routes the runner uses, or Docker's default bridge (172.17.0.0/16)."

  validation {
    condition     = can(cidrhost(var.runner_network_cidr, 0)) && can(regex("^[0-9.]+/[0-9]{1,2}$", var.runner_network_cidr)) && try(cidrsubnet(var.runner_network_cidr, 0, 0) == var.runner_network_cidr, false)
    error_message = "runner_network_cidr must be an IPv4 network with no host bits set, such as 172.31.255.240/28."
  }
}

variable "runner_image" {
  type        = string
  description = "Fully qualified runner-go image, e.g. public.ecr.aws/e4h3h0d9/app/runner-go:chart-1.0.0."
}

variable "sandbox_image" {
  type        = string
  default     = ""
  description = "Fully qualified sandbox image to pre-pull on boot. Empty skips the pre-pull."
}

variable "upgrade_mode" {
  type        = string
  default     = "Manual"
  description = "VMSS upgrade mode. With Manual, an apply that changes the model (such as a new runner image tag) updates and reimages each instance, through the azurerm features roll_instances_when_required and reimage_on_manual_upgrade (both on by default). Automatic makes the provider start a rolling OS upgrade, which needs a health probe this module does not set, so such an apply fails."

  validation {
    condition     = contains(["Manual", "Automatic"], var.upgrade_mode)
    error_message = "upgrade_mode must be Manual or Automatic."
  }
}

variable "admin_ssh_public_key" {
  type        = string
  description = "SSH public key for the admin user (break-glass; the SSM-equivalent is az run-command). No password auth."
}

variable "runner_name" {
  type        = string
  default     = "runner-byoc-aks"
  description = "NAME env the worker registers under."
}

variable "vm_sku" {
  type        = string
  default     = "Standard_D4s_v6"
  description = "VM size. Some policies forbid Intel Dsv5; D4s_v6 is validated."
}

variable "instance_count" {
  type        = number
  default     = 1
  description = "VMSS instance count. Each runner is an independent Temporal worker; scale out by raising this."
}

variable "max_concurrent_activities" {
  type        = number
  default     = 20
  description = "API_WORKER_MAX_CONCURRENT_ACTIVITIES per runner. 20 matches Autoheal's hosted runners on the same 4 vCPU, 16 GiB size."
}

variable "admin_username" {
  type        = string
  default     = "azureuser"
  description = "Admin username on the VMSS instances."
}

variable "os_disk_size_gb" {
  type        = number
  default     = 1024
  description = "OS disk size in GiB. Holds Docker layers, sandbox dirs and git datasource caches. Premium SSD speed grows with size: 1024 GiB is P30 (5000 IOPS, 200 MB/s), the smallest size at least as fast as the 3000 IOPS gp3 disk of Autoheal's hosted runners. 200 GiB (P15, 1100 IOPS) left the first chat after a boot waiting minutes on disk writes."
}
