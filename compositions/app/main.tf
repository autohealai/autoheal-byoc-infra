locals {
  # A chart_repository that is not a URL is a local chart directory or .tgz.
  chart_is_local = !can(regex("^(oci|https?)://", var.chart_repository))

  lbc         = var.aws_load_balancer_controller
  install_lbc = var.cluster.cloud == "aws" && local.lbc.enabled

  # The first chart that takes global.infra.observability, which the infra
  # compositions write with observability.enabled. An older chart's schema
  # refuses the key and helm upgrade fails, so the release checks this first.
  # Keep it in step with the CHANGELOG.
  observability_min_chart_version = "1.0.0-rc.23"
  infra_has_observability         = try(var.infra_values.global.infra.observability, null) != null

  # Chart versions as numbers to compare: major, minor and patch, then the
  # number that ends a pre-release (rc.23 is 23). A release ranks above its
  # pre-releases.
  chart_version_rank = { for k, v in {
    chart         = var.chart_version
    observability = local.observability_min_chart_version
    } : k => (
    tonumber(split(".", split("-", v)[0])[0]) * 1e15 +
    tonumber(split(".", split("-", v)[0])[1]) * 1e10 +
    tonumber(split(".", split("-", v)[0])[2]) * 1e5 +
    (strcontains(v, "-") ? try(tonumber(regex("[0-9]+$", v)), 0) : 99999)
  ) }
}

# The AWS Load Balancer Controller, on EKS when compositions/aws creates a load
# balancer: the edge one in loadbalancer mode, the runner one with
# runner_lb_enabled. The chart binds its Services to their target groups with
# TargetGroupBinding objects, and this controller registers the pod IPs in them.
# The service account name is the one compositions/aws federates
# (create_load_balancer_controller_role). The
# controller only serves TargetGroupBinding here: no IngressClass, no Service
# webhook, no WAF or Shield, which its role does not allow anyway.
resource "helm_release" "aws_load_balancer_controller" {
  count = local.install_lbc ? 1 : 0

  name       = "aws-load-balancer-controller"
  namespace  = "kube-system"
  repository = local.lbc.repository
  chart      = "aws-load-balancer-controller"
  version    = local.lbc.chart_version

  values = compact([
    yamlencode({
      clusterName                 = var.cluster.name
      region                      = var.cluster.region
      vpcId                       = var.cluster.vpc_id
      serviceAccount              = { create = true, name = "aws-load-balancer-controller" }
      replicaCount                = 2
      podDisruptionBudget         = { maxUnavailable = 1 }
      createIngressClassResource  = false
      ingressClassParams          = { create = false }
      enableServiceMutatorWebhook = false
      enableShield                = false
      enableWaf                   = false
      enableWafv2                 = false
    }),
    local.lbc.values,
  ])

  atomic  = true
  wait    = true
  timeout = 600

  lifecycle {
    precondition {
      condition     = var.cluster.vpc_id != ""
      error_message = "cluster.vpc_id is required for the AWS Load Balancer Controller: the pods cannot read it from instance metadata. Pass the cluster output of compositions/aws, which includes it."
    }
  }
}

resource "helm_release" "autoheal" {
  name             = var.release_name
  namespace        = var.namespace
  create_namespace = var.create_namespace

  repository = local.chart_is_local ? null : var.chart_repository
  chart      = local.chart_is_local ? var.chart_repository : "autoheal"
  version    = local.chart_is_local ? null : var.chart_version

  values = compact([yamlencode(var.infra_values), var.customer_values])

  atomic  = true
  wait    = true
  timeout = var.timeout

  # The TargetGroupBinding CRD and its webhook must be up before the chart
  # installs, and on destroy the controller must outlive the bindings to remove
  # their finalizers.
  depends_on = [helm_release.aws_load_balancer_controller]

  lifecycle {
    # A local chart has no version to check.
    precondition {
      condition     = !local.infra_has_observability || local.chart_is_local || local.chart_version_rank.chart >= local.chart_version_rank.observability
      error_message = "infra_values has global.infra.observability (observability.enabled in the infra composition), which chart ${var.chart_version} does not take: helm upgrade would fail on the chart's schema. Set chart_version to ${local.observability_min_chart_version} or later, or turn observability off in the infra composition."
    }
  }
}
