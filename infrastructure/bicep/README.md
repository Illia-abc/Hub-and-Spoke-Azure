# Deployment using Bicep

The same environment that was built by hand in the [Portal](../../README.md#deployment-using-azure-portal) is described here as code. Every resource, setting and rule from the Portal guide has a counterpart in a Bicep module, so the whole lab can be rebuilt (or reviewed in a pull request) from the repository alone.

Why it is done this way → [WHY.md](WHY.md) · Back to the [main README](../../README.md)

> Portal and Bicep both use the resource group `rg-hubspoke-lab`. Delete the Portal deployment before running Bicep, otherwise resources with the same names collide and the Firewall is billed twice.

---

## What was created and why

| File | What it describes | Why it is a separate file |
| ---- | ----------------- | ------------------------- |
| `main.bicep` | Parameters, phase switches, tags, and the order in which modules are called | One entry point that wires everything together |
| `main.bicepparam` | Parameter values and the phase switches (`deployCompute`, `deployFirewall`, `deployBastion`, `deployPolicy`) | The desired state lives in Git, so a change is reviewed in a pull request |
| `modules/monitoring.bicep` | Log Analytics workspace `law-hubspoke` | Firewall logs need a destination before the Firewall exists |
| `modules/routing.bicep` | Route tables `rt-dev`, `rt-prod` with `0.0.0.0/0` → Firewall private IP | Must exist **before** the network, because spoke subnets reference them |
| `modules/network.bicep` | 3 VNets, subnets, 4 peerings (no dev↔prod), NSGs, `asg-web` | The network foundation (Phase 1) |
| `modules/compute.bicep` | `vm-dev-01`, `vm-prod-01` (Ubuntu 24.04, SSH key only, no public IP) | Test workloads for the connectivity tests |
| `modules/firewall.bicep` | Azure Firewall (Basic), firewall policy, rules, diagnostic settings | The paid central control point (Phase 2) |
| `modules/bastion.bicep` | Azure Bastion (Basic) | Browser-based SSH without public IPs (Phase 2) |
| `modules/policy.bicep` | Three Azure Policy assignments (deny NIC public IPs, require `env` tag, allowed locations) | Governance (Phase 3), deployed last |

```text
infrastructure/bicep/
├── main.bicep
├── main.bicepparam
├── modules/
│   ├── monitoring.bicep
│   ├── routing.bicep
│   ├── network.bicep
│   ├── compute.bicep
│   ├── firewall.bicep
│   ├── bastion.bicep
│   └── policy.bicep
├── README.md        # steps (this file)
└── WHY.md           # explanations
```

---

## Prerequisites

- An [Azure account](https://azure.microsoft.com/free/) and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- Bicep tools:

```powershell
az --version
az bicep install
az bicep version
```

- An SSH key pair: `ssh-keygen -t ed25519` (the public key is passed to the VMs)
- A GitHub repository (for the CI part: pull request checks)

---

## Deploy in phases

Phases are controlled by switches in `main.bicepparam`, so the expensive Azure Firewall and Bastion are created only when needed.

| Phase | Switches | Creates | Cost |
| ----- | -------- | ------- | ---- |
| 1 | `deployCompute = true` | Network, NSG/ASG, peerings, route tables (empty), Log Analytics, VMs | Low |
| 2 | `deployFirewall = true`, `deployBastion = true` | Firewall + policy + rules + diagnostics, default route to the Firewall, Bastion | **Billed per hour** |
| 3 | `deployPolicy = true` | Azure Policy assignments | None |

---

## One-time bootstrap (outside Bicep)

The resource group and the identity used by CI/CD are created once by a script, not by Bicep. Reasons are in [WHY.md](WHY.md#why-a-bootstrap-script).

---

## Step 1: Run the bootstrap script

Creates the resource group and the app registration that GitHub Actions uses to log in to Azure (OIDC, no stored password). It runs once, outside Bicep.

```powershell
az login
.\scripts\bootstrap.ps1 -Owner Illia-abc -Repo Hub-and-Spoke-Azure
```

Write down the `appId` that the script prints. It is the `AZURE_CLIENT_ID` in Step 3.

![bootstrap output](../../docs/screenshots/31-bootstrap-output.png)

---

## Step 2: Check the federated credentials in Entra ID

Portal → Entra ID → App registrations → your app → Certificates & secrets → Federated credentials. Three credentials are needed:

| Entity type  | Based on selection | Name                 |
| ------------ | ------------------ | -------------------- |
| Pull request | n/a                | `gh-pull-request`    |
| Environment  | `lab`              | `gh-environment-lab` |
| Branch       | `main`             | `gh-branch-main`     |

When creating a credential, **Organization ID** and **Repository ID** must be filled in. Both are numbers and are printed in the `subject claim` line of a failed login log (see the error below).

![credential form](../../docs/screenshots/32-federated-credential-form.png)

![credentials list](../../docs/screenshots/33-federated-credentials-list.png)

### Error: `AADSTS700213`

If the IDs are left empty, the login is rejected:

```text
AADSTS700213: No matching federated identity record found for presented
assertion subject 'repo:Illia-abc@<owner-id>/Hub-and-Spoke-Azure@<repo-id>:pull_request'.
```

**Fix:** delete the old credentials and create them again with Organization ID and Repository ID. Then re-run the failed job (Checks → Re-run failed jobs). No new commit is needed. Explanation: [WHY.md](WHY.md#error-aadsts700213).

![aadsts700213](../../docs/screenshots/34-aadsts700213-error.png)

---

## Step 3: Add the GitHub secrets and the environment

Repository → Settings → Secrets and variables → Actions → New repository secret:

| Secret                  | Value                                          |
| ----------------------- | ---------------------------------------------- |
| `AZURE_CLIENT_ID`       | Application (client) ID of the app from bootstrap |
| `AZURE_TENANT_ID`       | Entra tenant ID                                |
| `AZURE_SUBSCRIPTION_ID` | Target subscription ID                         |
| `SSH_PUBLIC_KEY`        | Contents of `~/.ssh/id_ed25519.pub` (one line) |

Then Settings → Environments → New environment, name `lab`.

![github secrets](../../docs/screenshots/35-github-secrets.png)

### Error: `client-id` and `tenant-id` not supplied

The job `Build + lint` passes, but `Azure validate + what-if` fails on the first Azure step in about 10 seconds:

```text
Login failed with Error: Using auth-type: SERVICE_PRINCIPAL.
Not all values are present. Ensure 'client-id' and 'tenant-id' are supplied.
```

**Fix:** add the secrets from the table and re-run the failed job. Explanation: [WHY.md](WHY.md#error-client-id-and-tenant-id-not-supplied).

![login-failed](../../docs/screenshots/36-login-failed-no-secrets.png)

---

## Step 4: Create a branch and push

Nothing is committed to `main` directly.

```powershell
git switch main
git pull
git switch -c <new-branch-name>
git add <changed files>
git commit -m "<message>"
git push -u origin <new-branch-name>
```

---

## Step 5: Open a Pull Request and check CI

1. On GitHub click **Compare & pull request**.
2. Base `main`, compare your branch.
3. Click **Create pull request**.
4. Wait for both checks: `Build + lint` and `Azure validate + what-if` (compile, template validation, preview of changes).

![pr-checks](../../docs/screenshots/37-pr-checks-green.png)

![what-if-summary](../../docs/screenshots/38-what-if-summary.png)

---

## Step 6: Merge the Pull Request

**Merge pull request** → **Confirm merge** → **Delete branch**. Then update the local copy:

```powershell
git switch main
git pull
```

---

## Step 7: Deploy phase 1 (network, compute, monitoring)

Run locally. For phase 1 only `deployCompute = true` in `main.bicepparam`, the other switches are `false`.

```powershell
az login
$env:SSH_PUBLIC_KEY = (Get-Content ~/.ssh/id_ed25519.pub)

az deployment group what-if -g rg-hubspoke-lab `
  -f infrastructure/bicep/main.bicep -p infrastructure/bicep/main.bicepparam

az deployment group create -g rg-hubspoke-lab `
  -f infrastructure/bicep/main.bicep -p infrastructure/bicep/main.bicepparam
```

**Expected:** the deployments `monitoring`, `routing`, `network` and `compute` are `Succeeded`.

![deployments phase 1](../../docs/screenshots/39-deployments-phase1.png)

Resource list with the **Tags** column showing `deployment = bicep`:

![bicep tags](../../docs/screenshots/40-resources-bicep-tags.png)

---

## Step 8: Deploy phase 2 (Azure Firewall and Bastion)

Set `deployFirewall = true` and `deployBastion = true`, run `what-if`, then `create` (same commands as Step 7). These resources are **billed per hour**.

**Expected:** the deployments `firewall` and `bastion` are `Succeeded`.

![deployments phase 2](../../docs/screenshots/41-deployments-phase2.png)

VM network interface → Effective routes: `0.0.0.0/0` with next hop `10.0.0.4` (the Firewall private IP):

![effective routes](../../docs/screenshots/42-effective-routes.png)

---

## Step 9: Verification tests

Run while the Firewall is up. The commands are the same as in the [Portal verification](../../README.md#verification).

| # | Test | Expected | Result | Evidence |
| - | ---- | -------- | ------ | -------- |
| 1 | Dev VM traffic reaches the hub Firewall | Allowed | ✅ Requests from `vm-dev-01` (`10.1.1.4`) appear in the Firewall logs, and the default route points to the Firewall (`0.0.0.0/0` → `10.0.0.4`) | 42, 44 |
| 2 | Prod VM reaches the hub | Allowed | ✅ `apt update` on `vm-prod-01` succeeded during the nginx installation | n/a |
| 3 | Allowed destination via Firewall | Allowed | ✅ `curl -I http://azure.archive.ubuntu.com/ubuntu/` returned `HTTP/1.1 200 OK`; the log shows `Allow` by rule `ubuntu-updates` | 43, 44 |
| 4 | Blocked destination via Firewall | Blocked | ✅ `contracts.canonical.com` (not in any rule) was denied; the log shows `Deny` with an empty rule (default deny) | 44 |
| 5 | `apt update` via Firewall | Succeeds | ✅ Package lists downloaded without errors | 43 |
| 6 | youtube.com | Blocked | ✅ `curl` returned `HTTP/1.1 470` (Azure Firewall block response); the log shows `Deny` for `youtube.com` | 43, 44 |
| 7 | dev to prod directly | No direct connectivity (no peering) | ✅ Verified by configuration: only `hub-to-dev` and `hub-to-prod` peerings exist, no dev↔prod peering. Not tested with traffic | 22 |
| 8 | Firewall logs (KQL) | Entries visible | ✅ `AZFWApplicationRule` shows `Allow` (`ubuntu-updates`) and `Deny` entries from `10.1.1.4` | 44 |

![test output](../../docs/screenshots/43-tests-output.png)

Terminal on the VM with the output of the tests.

![firewall logs](../../docs/screenshots/44-firewall-logs.png)

Log Analytics: KQL query result with Firewall allow and deny entries.

---

## Step 10: Deploy phase 3 (Azure Policy)

Set `deployPolicy = true`, run `what-if`, then `create`. Policy goes last so a `Deny` effect cannot block the deployment itself.

![policy assignments](../../docs/screenshots/45-policy-assignments.png)

Policy → Assignments, the Scope column shows `rg-hubspoke-lab`.

---

## Step 11: Clean up the paid resources

```powershell
az network firewall delete -g rg-hubspoke-lab -n afw-hub
az network bastion delete  -g rg-hubspoke-lab -n bas-hub
az network public-ip delete -g rg-hubspoke-lab -n pip-afw-hub
az network public-ip delete -g rg-hubspoke-lab -n pip-afw-mgmt
az network public-ip delete -g rg-hubspoke-lab -n pip-bas-hub
az group delete -n rg-hubspoke-lab --yes --no-wait
az ad app delete --id <appId>
```

Then set `deployFirewall` and `deployBastion` back to `false` in `main.bicepparam`, otherwise the next deployment creates them again. Bicep incremental mode never deletes, so changing the switch alone is not enough ([why](WHY.md#incremental-mode-never-deletes)).

![cleanup](../../docs/screenshots/46-cleanup.png)

Resource list after the clean up, without the Firewall, Bastion and public IPs.

---

## CI

`.github/workflows/validate.yml` compiles the Bicep code on every pull request and on every push to `main`. A broken template is caught before it is merged. The job `Azure validate + what-if` additionally logs in with OIDC, validates the template and previews the changes.
