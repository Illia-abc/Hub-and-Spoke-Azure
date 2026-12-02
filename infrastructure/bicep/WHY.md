# Bicep: why it is done this way

Explanations for the steps in [README.md](README.md). Why the Azure resources themselves are designed this way is in [docs/portal-explained.md](../../docs/portal-explained.md).

---

## Design decisions in the code

| Decision | Rationale |
| -------- | --------- |
| Modules per function, wired in `main.bicep` | Each file has one responsibility and can be reviewed on its own |
| Values in `main.bicepparam` | The template stays reusable, only the values and phase switches change. The desired state lives in Git, so a change is reviewed in a pull request |
| Route tables are created before the network | Subnets reference them. Creating them after the Firewall would be a circular dependency |
| Firewall private IP is a parameter (`10.0.0.4`) | It is the first usable address of `AzureFirewallSubnet` (Azure reserves the first four). `main.bicep` outputs both the expected and the actual IP, so a mismatch is visible |
| Default route is added only when `deployFirewall = true` | Otherwise traffic would be sent to a Firewall that does not exist |
| Conditional modules (`if (deployX)`) | Paid resources never appear by accident |
| Policy is deployed last | A policy with `Deny` effect must not block the deployment itself |
| Subnets use `defaultOutboundAccess = false` | VMs reach the internet only through the Firewall |
| Same tags everywhere, `deployment = bicep` | Resources from the Portal and Bicep phases can be told apart in Cost Management |
| VMs use an SSH key only, no public IP | The key comes from the `SSH_PUBLIC_KEY` variable, so no secret is stored in the repository |
| `what-if` before `create` | It shows what Azure is going to change before anything is created |

---

## Why the modules are in this order

```text
monitoring → routing → network → compute → firewall → bastion → policy
```

| Module | Why here |
| ------ | -------- |
| `monitoring` | The Firewall logs need a workspace to exist first |
| `routing` | The spoke subnets in `network` reference the route tables |
| `network` | The foundation: VNets, subnets, peerings, NSGs, ASG |
| `compute` | VMs need the subnets and the ASG |
| `firewall` | Needs the hub subnet and the workspace. It outputs the real private IP |
| `bastion` | Needs only the hub subnet |
| `policy` | Last, so `Deny` effects cannot block the earlier deployments |

---

## Why phases

| Phase | Why |
| ----- | --- |
| 1: network and VMs | Almost free. It can be deployed and checked without paying for the Firewall |
| 2: Firewall and Bastion | Billed per hour, so they exist only for the tests |
| 3: Policy | Governance goes last, after everything else works |

The switches live in `main.bicepparam`, so a phase is turned on by changing one value and reviewing it in a pull request.

---

## Why a bootstrap script

The resource group and the identity used by CI/CD are created once by `scripts/bootstrap.ps1`, not by Bicep.

1. **Chicken and egg.** `main.bicep` deploys *into* an existing resource group (`targetScope = 'resourceGroup'`), so the group must exist first.
2. **Least privilege.** The CI/CD identity gets `Contributor` and `Resource Policy Contributor` on this one resource group only. Creating a group needs rights on the whole subscription, so the pipeline deliberately cannot do it.
3. **Different lifecycles.** The group is a long-lived container. Its content changes with every pull request.
4. **OIDC instead of passwords.** The script also creates three federated credentials (environment `lab`, branch `main`, pull requests), so GitHub Actions can log in to Azure without any stored secret.

Everything *inside* the group is Bicep. Scripts are used only for what Bicep cannot or should not do.

### Why three federated credentials

| Credential | Used when |
| ---------- | --------- |
| `gh-pull-request` | A job runs on a pull request (build, validate, what-if) |
| `gh-environment-lab` | A job uses the GitHub environment `lab` |
| `gh-branch-main` | A job runs on a push to `main` |

A federated credential matches the token subject **exactly**, so every kind of trigger needs its own credential.

---

## Errors and what they teach

### Error: `AADSTS700213`

GitHub puts the numeric IDs of the owner and the repository into the token subject:

```text
repo:Illia-abc@<owner-id>/Hub-and-Spoke-Azure@<repo-id>:pull_request
```

If the credential was created without the IDs, its subject is `repo:Illia-abc/Hub-and-Spoke-Azure:pull_request`. The comparison is exact, so the login is rejected. The fix is to recreate the credentials with Organization ID and Repository ID and re-run the failed job. No new commit is needed, because the code was never the problem.

### Error: `client-id` and `tenant-id` not supplied

The workflow reads `client-id` and `tenant-id` from repository secrets, and they did not exist yet. The job `Build + lint` passes (it needs no Azure access) and the job `Azure validate + what-if` fails on the first Azure step in about 10 seconds. The steps after it are skipped. The fix is to add the secrets and re-run the failed job.

---

## Things to know about Bicep

### Incremental mode never deletes

Setting `deployFirewall = false` after the Firewall exists does **not** remove it. The default deployment mode is incremental: it creates and updates, but never deletes what is missing from the template. The paid resources have to be deleted explicitly (see Step 11 in the README), and the switch has to be set back to `false` afterwards. Otherwise the next deployment creates them again.

### The code is the source of truth

A manual change in the Portal can be overwritten by the next deployment. Changes go through a pull request.

### Control plane and data plane

| Plane | What it manages | Example in this project |
| ----- | --------------- | ----------------------- |
| Control plane | Creating and configuring Azure resources | Everything in the modules |
| Data plane | Data inside a resource | The SSH session to a VM, the contents of the VMs (nginx is installed by hand over Bastion) |

Bicep manages the control plane only, so installing nginx and running the tests are manual steps.

### Bicep compiles to ARM JSON

The compiled JSON does not need to be committed. The CI job compiles the code on every change to catch errors early.

---

## Verification: what each result means

| Result | What it proves |
| ------ | -------------- |
| Request from `vm-dev-01` appears in the Firewall logs | The default route works and traffic really goes through the Firewall |
| `HTTP/1.1 200 OK` from `azure.archive.ubuntu.com` and an `Allow` log entry by `ubuntu-updates` | The application rule allows exactly this domain |
| `contracts.canonical.com` denied, `Deny` with an empty rule | Default deny works. The empty rule name means no rule matched |
| `HTTP/1.1 470` for `youtube.com` | This is the response the Azure Firewall sends for a blocked domain |
| Only `hub-to-dev` and `hub-to-prod` peerings exist | Dev and prod are isolated **by topology**. This was verified by configuration, not tested with traffic |

---

## Troubleshooting

| Problem | Solution |
| ------- | -------- |
| `ResourceGroupNotFound` | The bootstrap script was not run, or the name differs from `rg-hubspoke-lab` |
| Red underline or error in `main.bicepparam` | A parameter name or type differs from `main.bicep`, or a deployment function was used in the parameters file |
| `AADSTS700213` | Federated credentials were created without Organization ID and Repository ID |
| `client-id` and `tenant-id` not supplied | The repository secrets are missing |
| Firewall still exists after setting `deployFirewall = false` | Incremental mode never deletes. Delete it explicitly |
| Firewall and Bastion created again by the next deployment | The switches were not set back to `false` after the clean up |
| Spoke VMs lose internet after the Firewall is deleted | Route tables still point to `10.0.0.4`. Expected, see the clean up |
| `RequestDisallowedByPolicy` during a deployment | Policy was applied before the other phases. Deploy it last |
| `what-if` shows unexpected changes | A resource was changed in the Portal. Bicep will revert it |
| VM deployment fails | A missing `SSH_PUBLIC_KEY` variable, or a VM quota limit in the region |

---

## What I learned

- Writing a modular Bicep structure with parameters, conditions and phase switches
- Separating values (`.bicepparam`) from the template (`.bicep`)
- Controlling the order of deployment with module dependencies
- Previewing changes with `what-if` before every deployment
- Logging in from GitHub Actions to Azure with OIDC, without a stored secret
- Why federated credentials need exact subject matching
- Incremental mode never deletes, so paid resources have to be removed explicitly
