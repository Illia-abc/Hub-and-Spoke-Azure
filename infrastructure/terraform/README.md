# Deployment using Terraform

The same environment that was built by hand in the [Portal](../../README.md#deployment-using-azure-portal) and described as code in [Bicep](../bicep/README.md) is described here with Terraform. The resources, names, rules and tags are the same, only the tool is different.

Why it is done this way → [WHY.md](WHY.md) · Back to the [main README](../../README.md)

> Terraform deploys into its own resource group `rg-hubspoke-tf`, so it does not collide with the Portal and Bicep group `rg-hubspoke-lab`. Still, deploy **one method at a time**: the Firewall and Bastion are billed per hour, and two copies cost twice as much.

---

## What Terraform creates

| File | Resources |
| ---- | --------- |
| `main.tf` | `locals` (tags), `azurerm_resource_group` |
| `monitoring.tf` | Log Analytics workspace `law-hubspoke` |
| `hub.tf` | `vnet-hub` and the subnets `AzureFirewallSubnet`, `AzureBastionSubnet`, `AzureFirewallManagementSubnet` |
| `firewall.tf` | Public IPs, firewall policy `afwp-hub` with rules, `afw-hub`, diagnostic setting |
| `bastion.tf` | Public IP and `bas-hub` |
| `spokes.tf` | Two calls of the `spoke` module: `spoke_dev` and `spoke_prod` |
| `modules/spoke/` | VNet, subnet, NSG with rules, route table, ASG (prod only), NIC and VM |
| `peering.tf` | Four peerings: `hub-to-dev`, `dev-to-hub`, `hub-to-prod`, `prod-to-hub` |
| `policy.tf` | Three policy assignments: `deny-nic-public-ips`, `require-env-tag`, `allowed-locations-poland` |
| `outputs.tf` | Firewall private IP, VNet names, VM private IPs, workspace ID |

```text
infrastructure/terraform/
├── providers.tf
├── variables.tf
├── main.tf
├── monitoring.tf
├── hub.tf
├── firewall.tf
├── bastion.tf
├── spokes.tf
├── peering.tf
├── policy.tf
├── outputs.tf
├── terraform.tfvars.example     # example values (copy to terraform.tfvars)
├── .terraform.lock.hcl          # locked provider versions (commit it)
├── modules/
│   └── spoke/
│       ├── main.tf
│       ├── variables.tf
│       └── outputs.tf
├── README.md                    # steps (this file)
└── WHY.md                       # explanations
```

Not in Git (see `.gitignore`): `terraform.tfvars`, `.terraform/`, `terraform.tfstate*`.

---

## Prerequisites

- An [Azure account](https://azure.microsoft.com/free/) and the [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli)
- [Terraform](https://developer.hashicorp.com/terraform/install)
- An SSH key pair: `ssh-keygen -t ed25519`

```powershell
az --version
terraform -version
```

---

## Variables and phases

| Variable | Required | Default | Purpose |
| -------- | -------- | ------- | ------- |
| `subscription_id` | yes | none | Azure subscription |
| `location` | yes | none | Azure region (`polandcentral`) |
| `resource_group_name` | yes | none | Name of the resource group (`rg-hubspoke-tf`) |
| `ssh_public_key` | yes | none | Public key for the VMs, one line |
| `environment` | no | `lab` | Value of the `env` tag |
| `admin_username` | no | `azureuser` | VM administrator |
| `vm_size` | no | `Standard_B2ats_v2` | VM size |
| `deploy_compute` | no | `false` | Phase 1: VMs |
| `deploy_firewall` | no | `false` | Phase 2: Firewall, policy, rules, default route |
| `deploy_bastion` | no | `false` | Phase 2: Bastion |
| `deploy_policy` | no | `false` | Phase 3: Azure Policy |

The phases are the same as in Bicep:

| Phase | Switches | Creates | Cost |
| ----- | -------- | ------- | ---- |
| 1 | `deploy_compute = true` | Network, NSG/ASG, peerings, Log Analytics, VMs | Low |
| 2 | `deploy_firewall = true`, `deploy_bastion = true` | Firewall + policy + rules + diagnostics, route tables with the default route, Bastion | **Billed per hour** |
| 3 | `deploy_policy = true` | Azure Policy assignments | None |

A value in `terraform.tfvars` overrides the `default` from `variables.tf`, and `-var` on the command line overrides both ([why](WHY.md#variables-and-phase-switches)).

---

## Step 1: Sign in

```powershell
az login
az account show --query "{name:name, id:id}" -o table
```

Copy the `id`, it is your subscription ID.

---

## Step 2: Create `terraform.tfvars`

Go to the Terraform folder and copy the example:

```powershell
cd infrastructure\terraform
Copy-Item terraform.tfvars.example terraform.tfvars
```

Put the real values into `terraform.tfvars`:

```hcl
# Azure
subscription_id = "<your-subscription-id>"
location        = "polandcentral"

# Project
resource_group_name = "rg-hubspoke-tf"

# VM access (output of: Get-Content ~/.ssh/id_ed25519.pub)
ssh_public_key = "ssh-ed25519 AAAA... user@host"

# Phases (expensive ones are off by default)
deploy_compute  = false
deploy_firewall = false
deploy_bastion  = false
deploy_policy   = false
```

> `terraform.tfvars` is ignored by Git, so your subscription ID and key are not published. Git has only `terraform.tfvars.example`.

---

## Step 3: Initialize

All Terraform commands run from `infrastructure/terraform/`.

```powershell
terraform init
```

Downloads the `azurerm` provider and creates `.terraform.lock.hcl`.

**Expected:** `Terraform has been successfully initialized!`

![terraform init](../../docs/screenshots/tf-01-init.png)

---

## Step 4: Format and validate

```powershell
terraform fmt -recursive
terraform validate
```

**Expected:** `Success! The configuration is valid.`

![terraform validate](../../docs/screenshots/tf-02-validate.png)

---

## Phase 1: Network, NSG, ASG, VMs

### Step 5: Preview the changes

Set `deploy_compute = true` in `terraform.tfvars`, the other switches stay `false`.

```powershell
terraform plan
```

Read the summary line. It has to show resources to add, **0 to destroy**, and no errors. Nothing is created by `plan`.

![terraform plan phase 1](../../docs/screenshots/tf-03-plan-base.png)

---

### Step 6: Deploy

```powershell
terraform apply
```

Type `yes` to confirm. After it finishes, Terraform prints the outputs.

**Expected:** `Apply complete!` and the `Outputs` block with the VNet names and the VM private IPs.

![terraform apply phase 1](../../docs/screenshots/tf-04-apply-base.png)

---

### Step 7: Check the result in the Portal

Resource group `rg-hubspoke-tf` → **Overview**:

![resources](../../docs/screenshots/tf-05-resources.png)

The **Tags** column shows `deployment = terraform` and `env = lab`:

![tags](../../docs/screenshots/tf-06-tags.png)

`vnet-hub` → **Peerings**: all four peerings are `Connected`:

![peering connected](../../docs/screenshots/tf-07-peering-connected.png)

The VMs `vm-dev-01` and `vm-prod-01` have no public IP:

![virtual machines](../../docs/screenshots/tf-13-vms.png)

#### Check phase 1

- [x] Three VNets with non-overlapping ranges
- [x] All four peerings are `Connected`
- [x] No peering between `vnet-dev` and `vnet-prod`
- [x] VMs have **no public IP**
- [x] NSGs are associated with the workload subnets

---

## Phase 2: Firewall, routing and Bastion (paid)

### Step 8: Deploy the Firewall and Bastion

Set `deploy_firewall = true` and `deploy_bastion = true` in `terraform.tfvars`. These resources are **billed per hour**.

```powershell
terraform plan
terraform apply
```

**Expected:** the plan adds the Firewall, its policy and rules, the public IPs, the route tables with the default route, the diagnostic setting and Bastion. Nothing from phase 1 is changed or destroyed. The Firewall deployment takes several minutes.

![terraform plan phase 2](../../docs/screenshots/tf-08-plan-firewall.png)

---

### Step 9: Check the result in the Portal

The Firewall `afw-hub` is `Succeeded`, its private IP is `10.0.0.4` (also shown by `terraform output firewall_private_ip`):

![firewall](../../docs/screenshots/tf-09-firewall.png)

Firewall policy `afwp-hub` with the collections `net-rules` and `app-rules`:

![firewall rules](../../docs/screenshots/tf-10-firewall-rules.png)

Bastion `bas-hub`:

![bastion](../../docs/screenshots/tf-12-bastion.png)

`vm-dev-01` → network interface → **Effective routes**: `0.0.0.0/0`, next hop type `Virtual appliance`, next hop `10.0.0.4`, source `User`:

![effective routes](../../docs/screenshots/tf-11-effective-routes.png)

---

### Step 10: Install a test web server on the prod VM

The prod VM must answer web requests, otherwise the dev to prod test proves nothing.

1. Open **Virtual machines → `vm-prod-01` → Connect → Connect via Bastion**.
2. Sign in with **SSH Private Key from Local File** and select the `.pem` file.
3. Run:

```bash
sudo apt update
sudo apt install -y nginx
curl -s localhost | head -n 5
```

`apt update` works only because the application rule allows the Ubuntu mirror, so this step already tests the rule.

---

### Step 11: Verification tests

The commands and the explanation of each test are in the [Portal verification](../../README.md#verification). Run the tests below from `vm-dev-01` (Connect via Bastion).

| # | Test | Command | Expected |
| - | ---- | ------- | -------- |
| 1 | Allowed: dev → prod over HTTP | `curl -s --max-time 10 http://10.2.1.4 \| head -n 5` | HTML of the default nginx page |
| 2 | Denied: ICMP and port 8080 | `ping -c 3 10.2.1.4` and `curl -s --max-time 5 http://10.2.1.4:8080 ; echo "exit code: $?"` | no replies, `curl` exit code `28` |
| 3 | Ubuntu updates are allowed | `sudo apt update` | no errors |
| 4 | Other websites are blocked | `curl -s --max-time 5 -I https://youtube.com ; echo "exit code: $?"` | exit code `35` or `28` |
| 5 | Firewall logs | KQL query from the main README, after 5 to 10 minutes | `Allow` and `Deny` rows |

Allowed traffic (test 1):

![allowed](../../docs/screenshots/tf-14-dev-to-prod-allowed.png)

Denied traffic (test 2):

![denied](../../docs/screenshots/tf-15-dev-to-prod-denied.png)

Firewall logs in Log Analytics (test 5):

![firewall logs](../../docs/screenshots/tf-17-firewall-logs.png)

---

## Phase 3: Azure Policy

### Step 12: Assign the policies

Set `deploy_policy = true` and run:

```powershell
terraform plan
terraform apply
```

**Expected:** three assignments are added: `deny-nic-public-ips`, `require-env-tag` and `allowed-locations-poland`. Policy goes last so a `Deny` effect cannot block the deployment itself.

Policy → Assignments, the Scope column shows `rg-hubspoke-tf`:

![policy assignments](../../docs/screenshots/tf-16-policy-assignments.png)

---

## Step 13: Clean up

### Option 1: remove only the paid resources

Set `deploy_firewall = false` and `deploy_bastion = false`, then:

```powershell
terraform apply
```

Unlike Bicep, Terraform **does delete** what is no longer wanted: the Firewall, its public IPs, Bastion, the route tables and the default route are removed. Spoke VMs lose internet access and cannot reach each other. This is expected.

### Option 2: delete everything

```powershell
terraform destroy
```

Type `yes` to confirm. Terraform deletes every resource it created, including the public IPs and the policy assignments.

**Expected:** `Destroy complete!`

![terraform destroy](../../docs/screenshots/tf-18-destroy.png)

---

## Commands cheat sheet

| Command | What it does |
| ------- | ------------ |
| `terraform init` | Download providers, prepare the folder |
| `terraform fmt -recursive` | Format the code |
| `terraform validate` | Check the syntax and references |
| `terraform plan` | Preview changes, creates nothing |
| `terraform apply` | Create, update or delete resources |
| `terraform output` | Show output values |
| `terraform destroy` | Delete all resources |
| `terraform console` | Evaluate an expression, for example `cidrsubnet("10.0.0.0/22", 4, 1)` |

Override a value once without editing the file:

```powershell
terraform plan -var="deploy_firewall=true"
```

---

## CI

`.github/workflows/validate.yml` runs `terraform fmt -check`, `terraform init -backend=false` and `terraform validate` on every pull request and on every push to `main`. It needs no Azure login and creates nothing. A green check means the code is syntactically correct and formatted, not that the deployment will succeed.
