# The runner step, optional and applied after the app. Runner VMs run runner-go
# on a VM scale set (modules/azure/runner-vmss) and poll Temporal at
# temporal_address.
#
# By default the runner reaches Temporal through the edge, on the chart's
# runner host (global.edge.runner.host) on 443, over TLS. It sends the runner
# key (temporal_token, the runner_token output of compositions/azure) with each
# call, and the chart's proxy refuses calls without it. Tool results go through
# Temporal too. With temporal_tls = false it reaches the chart's runner load
# balancers on a private IPv4 address instead, with no TLS and no key.
#
# When the cluster cannot host Temporal, compositions/azure-temporal runs it on
# a VM with a public IP, behind a gate that takes TLS and the same runner key.
# The runner dials that IP (or its DNS name) on 7233, and temporal_ip tells the
# runner VMs to keep every container but runner-go away from it.
#
# The runner only dials out. This composition never reads the cluster or its
# subscription: the address is an input, and the network owner opens the path
# listed in required_network_owner_actions. Until then the runner keeps
# retrying. Turn sandboxes on in the chart (global.sandbox.enabled) only after
# the runner shows up as a poller.
#
# The image is <runner_image>:chart-<chart_version>, the tag published with each
# chart release. The VMs retry the pull until it succeeds, so the image may be
# pushed to a new registry after the apply.

locals {
  # null-label id, e.g. acme-prod-autoheal. Resources add a -runner suffix.
  id = lower(join("-", compact([var.namespace, var.environment, var.name])))

  # --- Create or bring ------------------------------------------------------

  create_resource_group = var.existing_resource_group_id == ""
  create_network        = var.existing_subnet_id == ""

  resource_group_name = local.create_resource_group ? (
    var.resource_group_name != "" ? var.resource_group_name : "rg-${var.namespace}-${var.environment}-${var.name}-runner"
  ) : split("/", var.existing_resource_group_id)[4]

  # --- Temporal and tool results --------------------------------------------

  temporal_host = split(":", var.temporal_address)[0]
  temporal_port = split(":", var.temporal_address)[1]

  # Scheme, host and port of tool_response_url, for the network rule. An empty
  # tool_response_url sends tool results through Temporal.
  tool_response      = var.tool_response_url == "" ? null : regex("^(https?)://([^/:]+)(?::([0-9]+))?", var.tool_response_url)
  tool_response_host = local.tool_response == null ? "" : local.tool_response[1]
  tool_response_port = local.tool_response == null ? "" : coalesce(local.tool_response[2], local.tool_response[0] == "https" ? "443" : "80")

  # Whether a host is an IPv4 address in the private ranges. A host name counts
  # as not private: it could resolve to a public address.
  private_ranges = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10"]
  temporal_private = !can(cidrhost("${local.temporal_host}/32", 0)) ? false : anytrue([
    for r in local.private_ranges : cidrhost("${local.temporal_host}/${split("/", r)[1]}", 0) == split("/", r)[0]
  ])
  tool_response_private = !can(cidrhost("${local.tool_response_host}/32", 0)) ? false : anytrue([
    for r in local.private_ranges : cidrhost("${local.tool_response_host}/${split("/", r)[1]}", 0) == split("/", r)[0]
  ])

  # --- Image ----------------------------------------------------------------

  runner_image = "${var.runner_image}:${var.runner_image_tag != "" ? var.runner_image_tag : "chart-${var.chart_version}"}"

  # The runner of chart 1.0.0-rc.23 and later does not start without the
  # runtime service token when it posts tool results. 1.0.0-rc.1 to
  # 1.0.0-rc.22 do without it; any other version, such as 1.0.0, needs it.
  chart_needs_runtime_token = try(tonumber(regex("^1\\.0\\.0-rc\\.([0-9]+)$", var.chart_version)[0]) >= 23, true)

  # The ACR name, from its resource ID. With acr_id the VMs always log in to
  # it, even when runner_image is public: runner-go pulls the sandbox image the
  # chart names, which comes from the same registry as the app images.
  acr_name = var.acr_id == "" ? "" : lower(split("/", var.acr_id)[8])

  # --- Role grants ----------------------------------------------------------

  required_role_assignments = var.acr_id != "" && !var.create_role_assignments ? [
    "AcrPull on ${local.acr_name} for ${module.runner.identity_name} (principal ID ${module.runner.identity_principal_id})",
  ] : []
}

resource "azurerm_resource_group" "this" {
  count    = local.create_resource_group ? 1 : 0
  name     = local.resource_group_name
  location = var.location
  tags     = var.tags
}

locals {
  # Referencing the resource, not just the name, orders creation after the group.
  rg = local.create_resource_group ? azurerm_resource_group.this[0].name : local.resource_group_name
}

# Plan-time checks with plain messages. (Input validation blocks cannot refer to
# other variables on Terraform 1.7, so checks that combine inputs live here.)
resource "terraform_data" "validate_inputs" {
  lifecycle {
    precondition {
      condition     = local.create_network || lower(try(split("/", var.existing_subnet_id)[2], "")) == lower(var.subscription_id)
      error_message = "existing_subnet_id is in subscription ${try(split("/", var.existing_subnet_id)[2], "")}, but the runner VMs go in subscription_id (${var.subscription_id}). Azure puts a VM's network interface only in a subnet of its own subscription."
    }
    precondition {
      condition     = local.create_resource_group || lower(try(split("/", var.existing_resource_group_id)[2], "")) == lower(var.subscription_id)
      error_message = "existing_resource_group_id is in subscription ${try(split("/", var.existing_resource_group_id)[2], "")}, but the runner goes in subscription_id (${var.subscription_id}). The azurerm provider of this composition works in subscription_id only."
    }
    precondition {
      condition     = var.temporal_tls || local.temporal_private
      error_message = "temporal_tls is false, so temporal_address must be a private IPv4 address (in 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 or 100.64.0.0/10), such as the chart's runner load balancer. ${local.temporal_host} is a public address or a host name, which could resolve to one. Without TLS Temporal has no key check, and the traffic carries git tokens and command output. To cross the internet, use the chart's runner host with temporal_tls = true."
    }
    precondition {
      condition     = local.tool_response == null ? true : (local.tool_response[0] == "https" || local.tool_response_private)
      error_message = "An http:// tool_response_url must be a private IPv4 address (in 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16 or 100.64.0.0/10), such as the chart's runner load balancer on 8083. ${local.tool_response_host} is a public address or a host name, which could resolve to one. Tool results carry command output: use https://, or leave tool_response_url empty to send them through Temporal."
    }
    precondition {
      condition     = !var.temporal_tls || nonsensitive(var.temporal_token != "")
      error_message = "temporal_token is required with temporal_tls: the chart's proxy refuses runner calls without the key. Pass the runner_token output of compositions/azure."
    }
    precondition {
      condition     = var.temporal_ip == "" || var.temporal_tls
      error_message = "temporal_ip is set, so the runner dials the Temporal VM of compositions/azure-temporal, whose gate takes TLS only. Set temporal_tls = true."
    }
    precondition {
      condition     = var.temporal_ip == "" || !can(cidrhost("${local.temporal_host}/32", 0)) || local.temporal_host == var.temporal_ip
      error_message = "temporal_address is on ${local.temporal_host}, but temporal_ip is ${var.temporal_ip}. With temporal_ip, use the temporal_address output of compositions/azure-temporal: <temporal_ip>:7233, or its dns_name on 7233."
    }
    precondition {
      condition     = var.temporal_ip == "" || !can(cidrhost("${local.temporal_host}/32", 0)) || var.temporal_server_name != ""
      error_message = "temporal_address is the IP ${local.temporal_host}, and the Temporal VM's certificate holds names only (temporal.autoheal.internal, or its dns_name), so the runner would fail the name check. Set temporal_server_name to the temporal_server_name output of compositions/azure-temporal."
    }
    precondition {
      condition     = var.temporal_tls || nonsensitive(var.temporal_token == "")
      error_message = "temporal_token is set but temporal_tls is false: the key would cross the network in plain text. Turn temporal_tls on, or leave the key empty for the runner load balancers."
    }
    precondition {
      condition     = nonsensitive(var.tool_response_token == "") || startswith(var.tool_response_url, "https://")
      error_message = "tool_response_token is set but tool_response_url is not an https:// URL, so the key would cross the network in plain text, or go nowhere. Set tool_response_url to https://<app host>/api/v1/internal/sandbox-tool-responses, or leave the key empty for the runner load balancer on 8083."
    }
    precondition {
      condition     = var.tool_response_url == "" || var.runner_image_tag != "" || !local.chart_needs_runtime_token || nonsensitive(var.runtime_service_token != "")
      error_message = "Chart ${var.chart_version} needs the runtime service token whenever tool_response_url is set: its runner does not start without it, and api-server-go refuses tool results without it. Set runtime_service_token to the runtime_service_token output of compositions/azure 5.2.0 or later, or leave tool_response_url empty to send tool results through Temporal (the default)."
    }
  }
}

# SSH key for the runner VMs when the customer passes none. The private half is
# kept only in the Terraform state.
resource "tls_private_key" "runner" {
  count     = var.admin_ssh_public_key == "" ? 1 : 0
  algorithm = "ED25519"
}

module "runner" {
  source = "../../modules/azure/runner-vmss"

  namespace   = var.namespace
  environment = var.environment
  name        = var.name
  attributes  = ["runner"]
  tags        = var.tags

  resource_group_name = local.rg
  location            = var.location
  subnet_id           = local.subnet_id

  temporal_host              = var.temporal_address
  temporal_tls               = var.temporal_tls
  temporal_server_name       = var.temporal_server_name
  temporal_token             = var.temporal_token
  temporal_ca_certificate    = var.temporal_ca_certificate
  custom_ca_certificate      = var.custom_ca_certificate
  tool_response_callback_url = var.tool_response_url
  tool_response_token        = var.tool_response_token
  runtime_service_token      = var.runtime_service_token
  temporal_ip                = var.temporal_ip
  runner_network_cidr        = var.runner_network_cidr
  runner_image               = local.runner_image
  sandbox_image              = var.sandbox_image
  runner_name                = "${local.id}-runner"
  vm_sku                     = var.vm_size
  os_disk_size_gb            = var.os_disk_size_gb
  max_concurrent_activities  = var.max_concurrent_activities
  instance_count             = var.instance_count

  # Manual, so an apply that changes the image or settings updates and reimages
  # each instance (azurerm features roll_instances_when_required and
  # reimage_on_manual_upgrade, both on by default). Automatic starts a rolling
  # OS upgrade, which fails without a health probe.
  upgrade_mode = "Manual"

  admin_ssh_public_key = var.admin_ssh_public_key != "" ? var.admin_ssh_public_key : tls_private_key.runner[0].public_key_openssh

  # AcrPull is gated on plan-time inputs. With acr_id the VMs log in to the
  # registry, for the runner image and the sandbox images runner-go pulls.
  acr_id           = var.acr_id
  acr_pull_enabled = var.acr_id != "" && var.create_role_assignments
  acr_name         = local.acr_name
}
