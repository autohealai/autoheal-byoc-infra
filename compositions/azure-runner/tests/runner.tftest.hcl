# Plans of compositions/azure-runner against mocked providers: the network we
# create or the subnet we use, the image and registry login, the path to
# Temporal (through the edge, the runner load balancers or a Temporal VM), the
# network owner's rules, and the input checks. Nothing here reaches Azure.
# (OpenTofu needs every attribute of a mocked object.) The runner VMs'
# cloud-init is tested in cloudinit.tftest.hcl.

mock_provider "azurerm" {
  mock_data "azurerm_subnet" {
    defaults = {
      address_prefixes                              = ["10.50.4.0/24"]
      default_outbound_access_enabled               = false
      network_security_group_id                     = ""
      private_endpoint_network_policies             = "Disabled"
      private_link_service_network_policies_enabled = true
      route_table_id                                = ""
      service_endpoints                             = []
    }
  }
  # Well-formed IDs where one resource takes another's: OpenTofu fills computed
  # strings at random, and the provider parses these.
  mock_resource "azurerm_resource_group" {
    defaults = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal-runner" }
  }
  mock_resource "azurerm_virtual_network" {
    defaults = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal-runner/providers/Microsoft.Network/virtualNetworks/acme-prod-autoheal-runner" }
  }
  mock_resource "azurerm_subnet" {
    defaults = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal-runner/providers/Microsoft.Network/virtualNetworks/acme-prod-autoheal-runner/subnets/snet-runner" }
  }
  mock_resource "azurerm_public_ip" {
    defaults = {
      id         = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal-runner/providers/Microsoft.Network/publicIPAddresses/acme-prod-autoheal-runner-nat-ip"
      ip_address = "198.51.100.30"
    }
  }
  mock_resource "azurerm_nat_gateway" {
    defaults = { id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal-runner/providers/Microsoft.Network/natGateways/acme-prod-autoheal-runner-nat" }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal-runner/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-prod-autoheal-runner-uai"
      principal_id = "44444444-4444-4444-4444-444444444444"
      client_id    = "55555555-5555-5555-5555-555555555555"
      tenant_id    = "00000000-0000-0000-0000-000000000000"
    }
  }
}

mock_provider "tls" {
  mock_resource "tls_private_key" {
    defaults = { public_key_openssh = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINFlvSQOlsXadV0jY203l2L/29Z+UVVS7GE+uwtP18N1 acme" }
  }
}

variables {
  subscription_id  = "11111111-2222-3333-4444-555555555555"
  location         = "eastus2"
  namespace        = "acme"
  environment      = "prod"
  temporal_address = "runner.autoheal.acme.example:443"
  temporal_token   = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ01" # pragma: allowlist secret
  chart_version    = "1.0.0-rc.12"
}

# The defaults: a VNet of our own with snet-runner and a NAT gateway, public
# images, Temporal through the edge with tool results over Temporal, and a
# generated SSH key.
run "creates_network_and_runner" {
  command = plan

  assert {
    condition     = azurerm_resource_group.this[0].name == "rg-acme-prod-autoheal-runner"
    error_message = "The resource group defaults to rg-<namespace>-<environment>-<name>-runner."
  }

  assert {
    condition = (
      azurerm_virtual_network.runner[0].name == "acme-prod-autoheal-runner" &&
      azurerm_virtual_network.runner[0].address_space == toset(["10.61.0.0/24"]) &&
      azurerm_subnet.runner[0].name == "snet-runner" &&
      azurerm_subnet.runner[0].address_prefixes == tolist(["10.61.0.0/24"])
    )
    error_message = "We create a VNet from address_space, all of it for snet-runner."
  }

  assert {
    condition = (
      azurerm_public_ip.runner_nat[0].allocation_method == "Static" &&
      azurerm_public_ip.runner_nat[0].sku == "Standard" &&
      length(azurerm_nat_gateway_public_ip_association.runner) == 1 &&
      length(azurerm_subnet_nat_gateway_association.runner) == 1
    )
    error_message = "The runner subnet gets a NAT gateway with a static public IP."
  }

  assert {
    condition     = module.runner.identity_name == "acme-prod-autoheal-runner-uai"
    error_message = "The runner module is named <id>-runner."
  }

  assert {
    condition     = local.runner_image == "public.ecr.aws/e4h3h0d9/app/runner-go:chart-1.0.0-rc.12" && local.acr_name == ""
    error_message = "The runner pulls app/runner-go:chart-<chart_version> from the public registry, with no ACR login."
  }

  assert {
    condition     = length(tls_private_key.runner) == 1
    error_message = "Without admin_ssh_public_key a key pair is generated."
  }

  assert {
    condition     = output.subnet_cidr == "10.61.0.0/24"
    error_message = "subnet_cidr is address_space."
  }

  assert {
    condition = output.required_network_owner_actions == [
      "Give the runner VNet acme-prod-autoheal-runner (10.61.0.0/24, resource group rg-acme-prod-autoheal-runner) a route to runner.autoheal.acme.example: connect it privately to the edge's network, through your hub or a VNet peering, or let it reach a public edge through its NAT gateway.",
      "Allow the runner subnet 10.61.0.0/24, or its NAT gateway's IP over the internet (the egress_ip output), to runner.autoheal.acme.example on TCP 443 (Temporal through the edge).",
      "Point runner.autoheal.acme.example at the edge like the app hostnames: it is the chart's global.edge.runner.host. The edge certificate must cover it, and a shared Istio Gateway must list it in its hosts.",
    ]
    error_message = "The owner routes the VNet to the edge, allows it on 443, and points the runner host at the edge."
  }

  assert {
    condition     = length(output.required_role_assignments) == 0
    error_message = "No grant is listed without a registry."
  }
}

# A subnet the customer already routes to the cluster: no VNet or NAT gateway,
# no egress IP, and the owner's list says what the subnet needs.
run "existing_subnet" {
  command = plan

  variables {
    existing_subnet_id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-net/providers/Microsoft.Network/virtualNetworks/vnet-acme-spoke/subnets/snet-autoheal-runner"
  }

  assert {
    condition = (
      length(azurerm_virtual_network.runner) == 0 &&
      length(azurerm_subnet.runner) == 0 &&
      length(azurerm_public_ip.runner_nat) == 0 &&
      length(azurerm_nat_gateway.runner) == 0
    )
    error_message = "With existing_subnet_id no network is created."
  }

  assert {
    condition     = output.egress_ip == null && output.subnet_id == var.existing_subnet_id && output.subnet_cidr == "10.50.4.0/24"
    error_message = "egress_ip is null, and the subnet and its range come from existing_subnet_id."
  }

  assert {
    condition = output.required_network_owner_actions == [
      "Allow the runner subnet 10.50.4.0/24 to runner.autoheal.acme.example on TCP 443 (Temporal through the edge).",
      "Point runner.autoheal.acme.example at the edge like the app hostnames: it is the chart's global.edge.runner.host. The edge certificate must cover it, and a shared Istio Gateway must list it in its hosts.",
      "The runner subnet snet-autoheal-runner uses your routes and no NAT gateway is created: it needs a route to runner.autoheal.acme.example and outbound access to the image registry (public.ecr.aws), the git hosts and the endpoints the tools call.",
    ]
    error_message = "The rule names the brought subnet's range, and a note lists what the subnet needs."
  }
}

# The chart's runner load balancers: a private address, no TLS and no key, and
# the tool-result listener on the same address gets 8083 in the rule.
run "runner_load_balancers" {
  command = plan

  variables {
    temporal_address  = "10.40.15.253:7233"
    temporal_tls      = false
    temporal_token    = ""
    tool_response_url = "http://10.40.15.253:8083/api/v1/internal/sandbox-tool-responses"
  }

  assert {
    condition = output.required_network_owner_actions == [
      "Connect the runner VNet acme-prod-autoheal-runner (10.61.0.0/24, resource group rg-acme-prod-autoheal-runner) privately to the cluster's VNet, through your hub or a VNet peering. Do not publish Temporal on the internet: it has no login, and the traffic carries git tokens and command output.",
      "Allow the runner subnet 10.61.0.0/24 to 10.40.15.253 on TCP 7233 and 8083 (Temporal and sandbox tool results).",
    ]
    error_message = "The owner connects the VNet privately and allows the runner subnet to the address on 7233 and 8083."
  }
}

# A tool_response_url on another host gets its own rule. https may be any host.
run "tool_results_elsewhere" {
  command = plan

  variables {
    temporal_address  = "10.40.15.253:7233"
    temporal_tls      = false
    temporal_token    = ""
    tool_response_url = "https://tools.acme.internal/api/v1/internal/sandbox-tool-responses"
  }

  assert {
    condition = output.required_network_owner_actions == [
      "Connect the runner VNet acme-prod-autoheal-runner (10.61.0.0/24, resource group rg-acme-prod-autoheal-runner) privately to the cluster's VNet, through your hub or a VNet peering. Do not publish Temporal on the internet: it has no login, and the traffic carries git tokens and command output.",
      "Allow the runner subnet 10.61.0.0/24 to 10.40.15.253 on TCP 7233 (Temporal).",
      "Allow the runner subnet 10.61.0.0/24 to tools.acme.internal on TCP 443 (sandbox tool results).",
    ]
    error_message = "The tool-result host gets its own rule on the URL's port, and an https host name is accepted."
  }
}

# A public edge address is fine through the edge: TLS and the key protect it.
run "public_edge_address" {
  command = plan

  variables {
    temporal_address        = "20.30.40.60:443"
    temporal_server_name    = "runner.autoheal.acme.example"
    temporal_ca_certificate = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
  }

  assert {
    condition     = output.required_network_owner_actions[1] == "Allow the runner subnet 10.61.0.0/24, or its NAT gateway's IP over the internet (the egress_ip output), to 20.30.40.60 on TCP 443 (Temporal through the edge)."
    error_message = "A public address is accepted with TLS."
  }
}

# A Temporal VM of compositions/azure-temporal, dialed on its IP with the
# private CA. The owner lets the NAT gateway's IP into the VM.
run "temporal_vm_by_ip" {
  command = plan

  variables {
    temporal_address        = "198.51.100.7:7233"
    temporal_ip             = "198.51.100.7"
    temporal_server_name    = "temporal.autoheal.internal"
    temporal_ca_certificate = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
  }

  assert {
    condition = output.required_network_owner_actions == [
      "Add the runner's outbound IP (the egress_ip output, the NAT gateway's IP) to allowed_source_cidrs of compositions/azure-temporal, so the Temporal VM 198.51.100.7 lets the runner in on TCP 7233.",
    ]
    error_message = "With temporal_ip the owner adds the NAT gateway's IP to the Temporal VM's allowed_source_cidrs, and nothing points at the edge."
  }
}

# The Temporal VM on its DNS name, from a brought subnet: the owner also points
# the name at the IP.
run "temporal_vm_by_name_from_existing_subnet" {
  command = plan

  variables {
    temporal_address   = "temporal.acme.example:7233"
    temporal_ip        = "198.51.100.7"
    existing_subnet_id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-net/providers/Microsoft.Network/virtualNetworks/vnet-acme-hub/subnets/snet-runner"
  }

  assert {
    condition = output.required_network_owner_actions == [
      "Add the runner's outbound IP to allowed_source_cidrs of compositions/azure-temporal, so the Temporal VM 198.51.100.7 lets the runner in on TCP 7233.",
      "Point temporal.acme.example at the Temporal VM's IP 198.51.100.7. It must be the dns_name of compositions/azure-temporal, so the gate's certificate covers it.",
      "The runner subnet snet-runner uses your routes and no NAT gateway is created: it needs a route to temporal.acme.example and outbound access to the image registry (public.ecr.aws), the git hosts and the endpoints the tools call.",
    ]
    error_message = "A DNS name for the Temporal VM must point at temporal_ip, and a brought subnet needs its own route."
  }
}

# The runner image from the customer's ACR: AcrPull for the runner identity and
# a registry login on the VMs. runner_image_tag overrides the tag.
run "image_from_acr" {
  command = plan

  variables {
    acr_id           = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal/providers/Microsoft.ContainerRegistry/registries/acmeprodautoheal"
    runner_image     = "acmeprodautoheal.azurecr.io/app/runner-go"
    runner_image_tag = "test-1"
  }

  assert {
    condition     = local.runner_image == "acmeprodautoheal.azurecr.io/app/runner-go:test-1" && local.acr_name == "acmeprodautoheal"
    error_message = "With the image in acr_id the VMs log in to it; runner_image_tag overrides the tag."
  }

  assert {
    condition     = length(output.required_role_assignments) == 0
    error_message = "The AcrPull grant is created, not listed."
  }
}

# The deployer cannot grant roles: the AcrPull grant is listed instead. With a
# public runner image the VMs still log in, for the sandbox images the chart
# names in the same registry.
run "acr_without_role_assignments" {
  command = plan

  variables {
    acr_id                  = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-prod-autoheal/providers/Microsoft.ContainerRegistry/registries/acmeprodautoheal"
    create_role_assignments = false
  }

  assert {
    condition     = length(output.required_role_assignments) == 1 && local.acr_name == "acmeprodautoheal"
    error_message = "The AcrPull grant is listed, and the VMs log in to acr_id for the sandbox images."
  }
}

run "brought_resource_group_and_key" {
  command = plan

  variables {
    existing_resource_group_id = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-acme-runner"
    admin_ssh_public_key       = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINFlvSQOlsXadV0jY203l2L/29Z+UVVS7GE+uwtP18N1 acme"
  }

  assert {
    condition     = length(azurerm_resource_group.this) == 0 && local.rg == "rg-acme-runner" && azurerm_virtual_network.runner[0].resource_group_name == "rg-acme-runner"
    error_message = "With existing_resource_group_id no group is created and the runner goes in it."
  }

  assert {
    condition     = length(tls_private_key.runner) == 0
    error_message = "With admin_ssh_public_key no key pair is generated."
  }
}

# --- Input checks -------------------------------------------------------------

run "temporal_address_needs_a_port" {
  command = plan

  variables {
    temporal_address = "runner.autoheal.acme.example"
  }

  expect_failures = [var.temporal_address]
}

run "temporal_address_port_in_range" {
  command = plan

  variables {
    temporal_address = "runner.autoheal.acme.example:72330"
  }

  expect_failures = [var.temporal_address]
}

# Without TLS Temporal has no key check, so a public address is refused.
run "temporal_address_must_be_private_without_tls" {
  command = plan

  variables {
    temporal_address = "20.30.40.60:7233"
    temporal_tls     = false
    temporal_token   = ""
  }

  expect_failures = [terraform_data.validate_inputs]
}

# A host name could resolve to a public address, so without TLS it is refused.
run "temporal_host_name_refused_without_tls" {
  command = plan

  variables {
    temporal_address = "temporal.acme.internal:7233"
    temporal_tls     = false
    temporal_token   = ""
  }

  expect_failures = [terraform_data.validate_inputs]
}

# The gate on a Temporal VM takes TLS only.
run "temporal_ip_needs_tls" {
  command = plan

  variables {
    temporal_address = "10.40.15.253:7233"
    temporal_tls     = false
    temporal_token   = ""
    temporal_ip      = "10.40.15.253"
  }

  expect_failures = [terraform_data.validate_inputs]
}

# Dialed on its IP, the Temporal VM's certificate does not cover the address:
# the runner must check the name in it.
run "temporal_ip_on_an_ip_needs_server_name" {
  command = plan

  variables {
    temporal_address = "198.51.100.7:7233"
    temporal_ip      = "198.51.100.7"
  }

  expect_failures = [terraform_data.validate_inputs]
}

# An IP in temporal_address must be temporal_ip, or the 7233 rule on the runner
# VMs guards the wrong address.
run "temporal_ip_must_match_address" {
  command = plan

  variables {
    temporal_address = "198.51.100.8:7233"
    temporal_ip      = "198.51.100.7"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "temporal_ip_must_be_ipv4" {
  command = plan

  variables {
    temporal_address = "198.51.100.7:7233"
    temporal_ip      = "198.51.100"
  }

  expect_failures = [var.temporal_ip]
}

run "runner_network_without_host_bits" {
  command = plan

  variables {
    temporal_address     = "198.51.100.7:7233"
    temporal_ip          = "198.51.100.7"
    temporal_server_name = "temporal.autoheal.internal"
    runner_network_cidr  = "172.31.255.241/28"
  }

  expect_failures = [var.runner_network_cidr]
}

# Tool results over plain http go only to a private address.
run "http_tool_results_must_be_private" {
  command = plan

  variables {
    tool_response_url = "http://20.30.40.60:8083/api/v1/internal/sandbox-tool-responses"
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "http_tool_results_host_name_refused" {
  command = plan

  variables {
    tool_response_url = "http://tools.acme.internal:8083/api/v1/internal/sandbox-tool-responses"
  }

  expect_failures = [terraform_data.validate_inputs]
}

# The chart's proxy refuses runner calls without the key.
run "tls_needs_the_key" {
  command = plan

  variables {
    temporal_token = ""
  }

  expect_failures = [terraform_data.validate_inputs]
}

# A key over plain gRPC could be read on the way.
run "key_needs_tls" {
  command = plan

  variables {
    temporal_address = "10.40.15.253:7233"
    temporal_tls     = false
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "key_letters_and_digits" {
  command = plan

  variables {
    temporal_token = "short-key"
  }

  expect_failures = [var.temporal_token]
}

# These go into the VMs' boot file, where a line break would add settings.
run "server_name_must_be_a_host_name" {
  command = plan

  variables {
    temporal_server_name = "runner.autoheal.acme.example\nDEBUG_MODE=true"
  }

  expect_failures = [var.temporal_server_name]
}

run "sandbox_image_one_reference" {
  command = plan

  variables {
    sandbox_image = "public.ecr.aws/e4h3h0d9/app/sandbox:1.2.3 || true"
  }

  expect_failures = [var.sandbox_image]
}

run "runner_image_no_spaces" {
  command = plan

  variables {
    runner_image = "public.ecr.aws/e4h3h0d9/app/runner-go --privileged"
  }

  expect_failures = [var.runner_image]
}

run "ca_must_be_pem" {
  command = plan

  variables {
    temporal_ca_certificate = "not a certificate"
  }

  expect_failures = [var.temporal_ca_certificate]
}

# Two CAs as a bundle file gives them: a name between the blocks and Windows
# line ends. The plan succeeding is the check.
run "custom_ca_bundle" {
  command = plan

  variables {
    custom_ca_certificate = "Acme Root CA\r\n-----BEGIN CERTIFICATE-----\r\nMIIB\r\n-----END CERTIFICATE-----\r\nAcme Issuing CA\r\n-----BEGIN CERTIFICATE-----\r\nMIIC\r\n-----END CERTIFICATE-----\r\n"
  }
}

run "custom_ca_must_be_pem" {
  command = plan

  variables {
    custom_ca_certificate = "not a certificate"
  }

  expect_failures = [var.custom_ca_certificate]
}

# The secret behind a Key Vault certificate holds its key too.
run "custom_ca_refuses_a_private_key" {
  command = plan

  variables {
    custom_ca_certificate = "-----BEGIN PRIVATE KEY-----\nMIIE\n-----END PRIVATE KEY-----\n-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
  }

  expect_failures = [var.custom_ca_certificate]
}

run "custom_ca_refuses_a_crl" {
  command = plan

  variables {
    custom_ca_certificate = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n-----BEGIN X509 CRL-----\nMIIC\n-----END X509 CRL-----\n"
  }

  expect_failures = [var.custom_ca_certificate]
}

# The newlines lost, as when a PEM is pasted into a single-line field.
run "custom_ca_refuses_one_line" {
  command = plan

  variables {
    custom_ca_certificate = "-----BEGIN CERTIFICATE----- MIIB -----END CERTIFICATE-----"
  }

  expect_failures = [var.custom_ca_certificate]
}

# Go's PEM reader finds no block after a byte-order mark.
run "custom_ca_refuses_a_byte_order_mark" {
  command = plan

  variables {
    custom_ca_certificate = "﻿-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n"
  }

  expect_failures = [var.custom_ca_certificate]
}

run "custom_ca_refuses_a_missing_end" {
  command = plan

  variables {
    custom_ca_certificate = "-----BEGIN CERTIFICATE-----\nMIIB\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nMIIC\n"
  }

  expect_failures = [var.custom_ca_certificate]
}

# Azure caps the custom data at 64 KB.
run "custom_ca_at_most_40000_characters" {
  command = plan

  variables {
    custom_ca_certificate = "-----BEGIN CERTIFICATE-----\n${join("", [for i in range(700) : "MIIBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n"])}-----END CERTIFICATE-----\n"
  }

  expect_failures = [var.custom_ca_certificate]
}

run "tool_response_url_must_be_http" {
  command = plan

  variables {
    tool_response_url = "ftp://runner.autoheal.acme.example/results"
  }

  expect_failures = [var.tool_response_url]
}

# Tool results through the edge: the app host on 443 with the callback key.
run "tool_results_through_the_edge" {
  command = plan

  variables {
    tool_response_url   = "https://autoheal.acme.example/api/v1/internal/sandbox-tool-responses"
    tool_response_token = "ZYXWVUTSRQPONMLKJIHGFEDCBA9876543210zyxwvutsrqponmlkjihgfedcba98" # pragma: allowlist secret
  }

  assert {
    condition     = contains(output.required_network_owner_actions, "Allow the runner subnet 10.61.0.0/24 to autoheal.acme.example on TCP 443 (sandbox tool results).")
    error_message = "The app host gets its own rule on 443."
  }
}

run "tool_response_token_must_be_letters_and_digits" {
  command = plan

  variables {
    tool_response_url   = "https://autoheal.acme.example/api/v1/internal/sandbox-tool-responses"
    tool_response_token = "too-short"
  }

  expect_failures = [var.tool_response_token]
}

# The runtime service token goes to the runner load balancer on 8083 too, as
# on Autoheal's hosted runners.
run "runtime_service_token_on_the_load_balancer" {
  command = plan

  variables {
    chart_version         = "1.0.0-rc.23"
    tool_response_url     = "http://10.40.15.253:8083/api/v1/internal/sandbox-tool-responses"
    runtime_service_token = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ01" # pragma: allowlist secret
  }
}

run "runtime_service_token_must_be_letters_and_digits" {
  command = plan

  variables {
    tool_response_url     = "http://10.40.15.253:8083/api/v1/internal/sandbox-tool-responses"
    runtime_service_token = "too-short"
  }

  expect_failures = [var.runtime_service_token]
}

# The runner of chart 1.0.0-rc.23 and later does not start without the token
# when it posts tool results.
run "chart_rc23_needs_the_runtime_service_token" {
  command = plan

  variables {
    chart_version     = "1.0.0-rc.23"
    tool_response_url = "http://10.40.15.253:8083/api/v1/internal/sandbox-tool-responses"
  }

  expect_failures = [terraform_data.validate_inputs]
}

# Tool results through Temporal, the default, need no token.
run "chart_rc23_through_temporal_needs_no_token" {
  command = plan

  variables {
    chart_version = "1.0.0-rc.23"
  }
}

# The key would cross the network in plain text.
run "tool_response_token_needs_https" {
  command = plan

  variables {
    tool_response_url   = "http://10.40.15.253:8083/api/v1/internal/sandbox-tool-responses"
    tool_response_token = "ZYXWVUTSRQPONMLKJIHGFEDCBA9876543210zyxwvutsrqponmlkjihgfedcba98" # pragma: allowlist secret
  }

  expect_failures = [terraform_data.validate_inputs]
}

# A key with no URL goes nowhere: tool results would go through Temporal.
run "tool_response_token_needs_a_url" {
  command = plan

  variables {
    tool_response_token = "ZYXWVUTSRQPONMLKJIHGFEDCBA9876543210zyxwvutsrqponmlkjihgfedcba98" # pragma: allowlist secret
  }

  expect_failures = [terraform_data.validate_inputs]
}

run "chart_version_must_be_semver" {
  command = plan

  variables {
    chart_version = "v1.0.0"
  }

  expect_failures = [var.chart_version]
}

run "runner_image_without_tag" {
  command = plan

  variables {
    runner_image = "public.ecr.aws/e4h3h0d9/app/runner-go:chart-1.0.0"
  }

  expect_failures = [var.runner_image]
}

run "ids_must_be_resource_ids" {
  command = plan

  variables {
    subscription_id    = "acme-prod"
    acr_id             = "acmeprodautoheal"
    existing_subnet_id = "snet-runner"
  }

  expect_failures = [var.subscription_id, var.acr_id, var.existing_subnet_id]
}

run "address_space_must_be_a_network" {
  command = plan

  variables {
    address_space = "10.61.0.5/24"
  }

  expect_failures = [var.address_space]
}

run "address_space_prefix_in_range" {
  command = plan

  variables {
    address_space = "10.61.0.0/30"
  }

  expect_failures = [var.address_space]
}

# The resource group must be in subscription_id, where the provider works.
run "existing_resource_group_in_subscription" {
  command = plan

  variables {
    existing_resource_group_id = "/subscriptions/66666666-7777-8888-9999-000000000000/resourceGroups/rg-acme-runner"
  }

  expect_failures = [terraform_data.validate_inputs]
}

# A VM's network interface must be in a subnet of its own subscription.
run "existing_subnet_in_subscription" {
  command = plan

  variables {
    existing_subnet_id = "/subscriptions/66666666-7777-8888-9999-000000000000/resourceGroups/rg-acme-net/providers/Microsoft.Network/virtualNetworks/vnet-acme-hub/subnets/snet-runner"
  }

  expect_failures = [terraform_data.validate_inputs]
}
