# compositions/azure-cluster

The cluster step for an AKS cluster you bring. Run it after `compositions/azure`
and before `compositions/app`, only when `compositions/azure` has
`existing_aks_cluster_id` set. A cluster that `compositions/azure` creates needs
no cluster step: it is federated in the same apply.

`compositions/azure` never reads a brought cluster, so the data subscription
does not depend on the cluster. This composition is where the cluster comes in.
It:

1. reads the cluster in its own subscription, which may differ from the data
   subscription, or, when the deployer may not read it, takes its OIDC issuer
   from `cluster_details` (below);
2. stops when the OIDC issuer is off, and warns when the Key Vault secrets
   provider add-on is off (a CSI driver you install yourself also works, so
   that is a warning, not an error). Both only when it reads the cluster;
3. creates one federated credential per chart service account on the three
   workload identities, trusting the cluster's OIDC issuer, so pods in the
   Autoheal namespace can sign in as them;
4. outputs `cluster`, with the endpoint and CA certificate, for
   `compositions/app`.

It creates nothing in the cluster's subscription. The federated credentials are
child resources of the identities, in the data subscription.

## Inputs

| Input | Contents |
|-------|----------|
| `cluster` | The `cluster` output of `compositions/azure`. Only `name`, `resource_group` and `subscription_id` are read. |
| `federation` | The `federation` output of `compositions/azure`: the data subscription, and per identity its resource ID and the service accounts it trusts. It is null for a cluster `compositions/azure` created, and the plan stops. |
| `cluster_details` | Default `null`: the cluster is read. Set it when the deployer may not read the cluster (below): `oidc_issuer_url`, and `endpoint` with `ca_certificate` when `compositions/app` installs the chart. `tenant_id` only for a cluster in another tenant. |
| `import_federated_credentials` | Default `false`. Set `true` for one apply when upgrading from 3.x without a sign-in gap (below). |

## Outputs

| Output | Contents |
|--------|----------|
| `cluster` | `cloud`, `name`, `resource_group`, `subscription_id`, `endpoint`, base64 `ca_certificate`. Pass to `compositions/app`. No credential. |
| `oidc_issuer_url` | The issuer the federated credentials trust, read or given. |
| `federated_credentials` | One line per credential: identity, credential name and subject. |

None of the outputs holds a secret.

## Who runs it

The deployer is whoever runs the apply: the person after `az login`, or the
pipeline's identity. It needs:

- Azure Kubernetes Service Cluster User Role on the cluster, to read it and its
  connection details. The `required_cluster_owner_actions` output of
  `compositions/azure` lists this grant for the cluster owner. Not needed with
  `cluster_details`.
- Write on the federated credentials of the three workload identities
  (`Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials/write`),
  which Managed Identity Contributor or Contributor on the data resource group
  gives. The identity that applied `compositions/azure` has it already.

Usually one identity runs all three steps. The provider registers no resource
providers, so no subscription-level right is needed for that.

## With Terragrunt

A `cluster` folder between `infra` and `app`, as in `examples/azure/split`:

```hcl
dependency "infra" {
  config_path = "../infra"
}

inputs = {
  cluster    = dependency.infra.outputs.cluster
  federation = dependency.infra.outputs.federation
}
```

The `app` folder takes `cluster = dependency.cluster.outputs.cluster`, and
`infra_values` from the `infra` folder as before.

## When you may not read the cluster

Some cluster owners do not give the deployer the Azure Kubernetes Service
Cluster User Role, which reads the cluster. Then the owner sends you the
cluster's OIDC issuer, and you set it in `cluster_details`:

```bash
az aks show --resource-group <cluster resource group> --name <cluster> \
  --query oidcIssuerProfile.issuerUrl --output tsv
```

When `compositions/app` installs the chart (the `app` folder of the examples),
or when you run `kubectl`, the owner also sends the API server address and the
CA certificate. These two lines of the cluster's kubeconfig hold them, and no
credential:

```bash
az aks get-credentials --resource-group <cluster resource group> --name <cluster> \
  --file - | grep -E 'server:|certificate-authority-data:'
```

```hcl
inputs = {
  cluster    = dependency.infra.outputs.cluster
  federation = dependency.infra.outputs.federation

  cluster_details = {
    oidc_issuer_url = "https://eastus2.oic.prod-aks.azure.com/<tenant ID>/<ID>/"
    endpoint        = "https://<cluster>.hcp.eastus2.azmk8s.io:443" # server
    ca_certificate  = "<certificate-authority-data>"
  }
}
```

Leave out `endpoint` and `ca_certificate` only when your own pipeline installs
the chart: the `cluster` output then has them empty, and `compositions/app`
warns on an empty endpoint (infra 6.0.0 will stop on it). Give both or neither.

Without the role, `az aks get-credentials` fails for you too. To run `kubectl`
or Helm yourself, build a kubeconfig from the same server address and CA
certificate, as in
[kubectl without the Cluster User Role](../../docs/azure-two-subscriptions-public-runbook.md#kubectl-without-the-cluster-user-role).
What they may do then comes from your Azure RBAC roles in the cluster, such as
Azure Kubernetes Service RBAC Admin on the namespace.

The composition then:

- does not read the cluster, so it needs no right in the cluster's
  subscription, only write on the federated credentials;
- does not check the cluster. The owner confirms that the OIDC issuer and
  workload identity are on, and that the Secrets Store CSI driver with the
  Azure Key Vault provider runs (the add-on `azure-keyvault-secrets-provider`
  or their own install);
- stops when the issuer is not `https://...` with a `/` at the end, as
  `az aks show` prints it, or when only one of `endpoint` and `ca_certificate`
  is given;
- warns when the issuer names a tenant other than the deployer's: the issuer
  was likely copied from the wrong cluster. A cluster in another tenant works,
  since the chart signs its pods in to the identities' tenant. For such a
  cluster set `tenant_id` in `cluster_details` to the cluster's tenant: the plan
  then compares the issuer with it, and warns only when they differ.

The issuer is not checked against `cluster` or against `endpoint`: that needs a
read of the cluster, which is what `cluster_details` avoids. An issuer copied
from another cluster of the same tenant, dev for prod say, passes the plan, and
the pods fail to sign in to Key Vault with `AADSTS70021: No matching federated
identity record found`. So the owner runs both commands above for the same
`--resource-group` and `--name`, the cluster in `cluster`. If the pods fail that
way, ask the owner for the issuer again, set it, and apply this step again.
When you move an install that reads the cluster to `cluster_details`, the plan
must show no change to the federated credentials; a change to their `issuer`
means the issuer is not the one the pods use now, so do not apply.

The issuer belongs to one cluster. When the cluster is rebuilt, or the OIDC
issuer is turned off and on, it gets a new one: set the new issuer and apply,
or the pods fail to sign in.

## Upgrading from 3.x

In 3.x `compositions/azure` read the cluster and made the federated credentials
itself. In 4.x it makes none for a brought cluster, so its first 4.x apply
deletes them, and this composition creates them again. Pods whose tokens are
exchanged between the two applies fail to sign in. For a short gap, run the two
applies one after the other.

To keep the credentials, move them instead of deleting them:

1. Before the 4.x apply of `compositions/azure`, remove the credentials from
   its state. In its folder:

   ```bash
   terragrunt state rm 'module.secrets_identity.azurerm_federated_identity_credential.sa'
   terragrunt state rm 'module.api_server_identity.azurerm_federated_identity_credential.sa'
   terragrunt state rm 'module.agents_worker_identity.azurerm_federated_identity_credential.sa'
   ```

   This changes only the state; the credentials stay in Azure. The 4.x plan of
   `compositions/azure` then shows no change to them.

2. Apply `compositions/azure`.

3. Apply this composition once with `import_federated_credentials = true`. The
   plan shows each credential as imported. The names are the same as 3.x made
   (`<namespace>-<service account>`), so each import finds its credential.

4. Remove `import_federated_credentials`, or set it back to `false`.

If step 1 was skipped, the credentials are gone after step 2 and the import
fails with "Cannot import non-existent remote object". Apply without
`import_federated_credentials` instead.

## Tests

```bash
terraform init -backend=false
terraform test
```

`tests/cluster.tftest.hcl` plans against mocked providers: one credential per
service account, a namespace other than `autoheal`, a cluster without the OIDC
issuer (stops), a cluster without the CSI add-on (warns), a null `federation`
and a malformed identity ID (both stop). With `cluster_details`: the cluster
is not read or checked, the credentials trust the given issuer, the `cluster`
output carries the given endpoint and CA certificate, an issuer of the older
form without a tenant is taken, an issuer of another tenant warns unless
`tenant_id` names that tenant, an issuer not in `tenant_id` warns, and an
issuer without `https://` or the final `/`, an endpoint without `https://` or
with a port that is not a number, a CA certificate not in base64, an endpoint
without a CA certificate or the other way round, and a `tenant_id` that is not
a GUID stop. They pass on Terraform 1.9 and OpenTofu 1.11.
