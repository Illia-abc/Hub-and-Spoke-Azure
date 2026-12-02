# Azure Hub-and-Spoke Network

![Validate](https://github.com/Illia-abc/Hub-and-Spoke-Azure/actions/workflows/validate.yml/badge.svg)

A small but complete model of how companies build networks in Azure: a central hub with shared services and separate spoke networks for dev and prod. All traffic between environments and to the internet is forced through one control point, Azure Firewall, and every decision is logged.

The same environment is built in three ways: **by hand in the Azure Portal**, **as code with Bicep** and **as code with Terraform**. The result is verified with evidence: command output and Firewall logs.

---

## Deployment methods

| Method           | Steps                                                                | Explanations (why it is done this way)                       |
| ---------------- | -------------------------------------------------------------------- | ------------------------------------------------------------ |
| **Azure Portal** | [below in this README](#deployment-using-azure-portal)               | [docs/portal-explained.md](docs/portal-explained.md)         |
| **Bicep**        | [infrastructure/bicep/README.md](infrastructure/bicep/README.md)     | [infrastructure/bicep/WHY.md](infrastructure/bicep/WHY.md)   |
| **Terraform**    | [infrastructure/terraform/README.md](infrastructure/terraform/README.md) | [infrastructure/terraform/WHY.md](infrastructure/terraform/WHY.md) |

Start with the Portal: it shows every resource and setting by hand. The Bicep and Terraform guides then describe the same environment as code.

> Deploy **one method at a time**. Portal and Bicep use the resource group `rg-hubspoke-lab`, Terraform uses `rg-hubspoke-tf`. Delete the previous deployment before starting another one, otherwise the Firewall and Bastion are billed twice.

---

## Goals

What this project demonstrates:

- Designing a network with non-overlapping address ranges and room to grow
- Isolating dev and prod, so they cannot reach each other directly
- Centralizing traffic control in one Firewall instead of scattered rules
- Least privilege with a second layer of defense (NSG + ASG)
- Proving the result with logs instead of claiming it works
- Governance with Azure Policy and cost control for expensive resources
- Infrastructure as Code (Bicep and Terraform) with phased deployment

---

## Architecture

```text
                          Internet
                             ▲
                             │  only allowed FQDNs (Ubuntu updates)
                  ┌──────────┴───────────┐
                  │       vnet-hub       │
                  │     10.0.0.0/22      │
                  │                      │
                  │  ┌────────────────┐  │   ┌────────────────┐
                  │  │ Azure Firewall │  │   │ Azure Bastion  │
                  │  └────────────────┘  │   └────────────────┘
                  └───────┬──────────┬───┘
              VNet peering│          │VNet peering
                          │          │
              ┌───────────┴──┐    ┌──┴───────────┐
              │   vnet-dev   │    │  vnet-prod   │
              │  10.1.0.0/16 │    │ 10.2.0.0/16  │
              │              │    │              │
              │  vm-dev-01   │    │ vm-prod-01   │
              └──────────────┘    └──────────────┘
                     ▲                  ▲
                     └──── no direct ───┘
                           peering
```

---

## Traffic rules

| #  | From        | To            | Port / protocol | Result      | Enforced by                |
| -- | ----------- | ------------- | --------------- | ----------- | -------------------------- |
| 1  | dev         | prod          | 80, 443 (TCP)   | ✅ Allowed  | Firewall + NSG             |
| 2  | dev         | prod          | 22 (SSH)        | ❌ Blocked  | Firewall + NSG             |
| 3  | prod        | dev           | any             | ❌ Blocked  | Firewall + NSG             |
| 4  | dev / prod  | Ubuntu repos  | 80, 443 (FQDN)  | ✅ Allowed  | Firewall application rule  |
| 5  | dev / prod  | internet      | any other       | ❌ Blocked  | Firewall (deny by default) |
| 6  | admin       | VMs           | SSH via browser | ✅ Allowed  | Azure Bastion              |
| 7  | internet    | VMs           | any             | ❌ Blocked  | No public IPs              |

---

## Key design decisions

| Decision                                  | Rationale                                                                                                                                     |
| ----------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| Hub-and-Spoke topology                    | Shared services are centralized in the hub, while workloads are isolated in separate spokes.                                                  |
| No peering between Dev and Prod           | VNet peering is not transitive, preventing direct communication between the environments through the network topology.                        |
| UDR `0.0.0.0/0` → Firewall private IP     | Routes outbound and inter-spoke traffic through Azure Firewall instead of allowing it to bypass the firewall.                                 |
| Default-deny Firewall policy              | All traffic is denied by default. Only explicitly authorized and documented traffic is allowed.                                               |
| NSG on every workload subnet              | Provides an additional security layer, reducing the impact of incorrectly configured Firewall rules.                                          |
| ASGs instead of IP addresses in NSG rules | Rules reference application roles, such as `asg-web`, rather than individual IP addresses, making them easier to maintain.                    |
| Subnets without default outbound access   | VMs without public IP addresses access the internet through Azure Firewall rather than relying on implicit outbound connectivity.             |
| Azure Bastion instead of public SSH       | Enables secure VM management without exposing SSH or RDP ports directly to the internet.                                                      |
| Azure Policy                              | Enforces governance requirements, such as preventing public IP assignments to NICs, requiring resource tags, and restricting allowed regions. |
| Phased deployment                         | Deploys the low-cost network foundation first and provisions the more expensive Azure Firewall and Bastion only when needed for testing.      |

More detail on each decision: [docs/portal-explained.md](docs/portal-explained.md).

---

## Address plan

| Network     | Range          | Size              | Why                                                       |
| ----------- | -------------- | ----------------- | --------------------------------------------------------- |
| `vnet-hub`  | `10.0.0.0/22`  | 1,024 addresses   | Only shared services, room for Firewall, Bastion and more |
| `vnet-dev`  | `10.1.0.0/16`  | 65,536 addresses  | Large spoke with room to grow                             |
| `vnet-prod` | `10.2.0.0/16`  | 65,536 addresses  | Large spoke with room to grow                             |

All ranges come from the private `10.0.0.0/8` block, and the second octet identifies the network (`10.0` hub, `10.1` dev, `10.2` prod). The ranges do not overlap, which is required for peering. Reasoning: [Address plan and subnet sizes](docs/portal-explained.md#address-plan-and-subnet-sizes).

### Subnets

| Network     | Subnet                          | Range            | Purpose                                      |
| ----------- | ------------------------------- | ---------------- | -------------------------------------------- |
| `vnet-hub`  | `AzureFirewallSubnet`           | `10.0.0.0/26`    | Azure Firewall (name is mandatory, min. /26) |
| `vnet-hub`  | `AzureBastionSubnet`            | `10.0.0.64/26`   | Azure Bastion (name is mandatory, min. /26)  |
| `vnet-hub`  | `AzureFirewallManagementSubnet` | `10.0.0.128/26`  | Only if the Basic Firewall SKU is used       |
| `vnet-dev`  | `snet-dev-workload`             | `10.1.1.0/24`    | Dev virtual machines                         |
| `vnet-prod` | `snet-prod-web`                 | `10.2.1.0/24`    | Prod web servers                             |

---

## Azure resources

| Resource                 | Name                                                                 | Notes                                       |
| ------------------------ | -------------------------------------------------------------------- | ------------------------------------------- |
| Resource group           | `rg-hubspoke-lab` (Terraform: `rg-hubspoke-tf`)                      | One container, easy to delete               |
| Virtual networks         | `vnet-hub`, `vnet-dev`, `vnet-prod`                                  | See address plan                            |
| VNet peering             | `hub-to-dev`, `dev-to-hub`, `hub-to-prod`, `prod-to-hub`             | Both directions required                    |
| Azure Firewall           | `afw-hub`                                                            | SKU: `Basic`                                |
| Firewall policy          | `afwp-hub`                                                           | Deny by default                             |
| Route tables             | `rt-dev`, `rt-prod`                                                  | `0.0.0.0/0` → Firewall private IP           |
| NSGs                     | `nsg-dev`, `nsg-prod`                                                | Least privilege                             |
| ASGs                     | `asg-web`                                                            | "All web servers"                           |
| Azure Bastion            | `bas-hub`                                                            | Basic SKU                                   |
| Virtual machines         | `vm-dev-01`, `vm-prod-01`                                            | Ubuntu, no public IP                        |
| Log Analytics workspace  | `law-hubspoke`                                                       | Firewall logs and KQL queries               |
| Azure Policy assignments | `deny-nic-public-ips`, `require-env-tag`, `allowed-locations-poland` | Scoped to the resource group                |

### Tags

All resources use the same tags. Four are fixed, and `deployment` records which tool created the resource:

| Name         | Value                            |
| ------------ | -------------------------------- |
| `project`    | `hub-spoke`                      |
| `owner`      | `illia`                          |
| `env`        | `lab`                            |
| `deployment` | `portal`, `bicep` or `terraform` |
| `purpose`    | `Pet-Project`                    |

The tag makes it easy to see how any resource was created, and to compare resources from different methods in **Cost Management** and in the resource list. The tag `env` is also required by the Azure Policy `Require a tag on resources`.

---

## Project structure

```text
Hub-and-Spoke-Azure/
│
├── infrastructure/
│   ├── bicep/
│   │   ├── main.bicep                  # Orchestrates the modules
│   │   ├── main.bicepparam             # Parameters and phase switches
│   │   ├── modules/
│   │   │   ├── network.bicep           # VNets, subnets, peering, NSG, ASG
│   │   │   ├── firewall.bicep          # Firewall, policy, rules, diagnostics
│   │   │   ├── routing.bicep           # Route tables (UDR)
│   │   │   ├── compute.bicep           # Test virtual machines
│   │   │   ├── bastion.bicep           # Azure Bastion
│   │   │   ├── monitoring.bicep        # Log Analytics workspace
│   │   │   └── policy.bicep            # Azure Policy assignments
│   │   ├── README.md                   # Bicep deployment steps
│   │   └── WHY.md                      # Why it is done this way
│   │
│   └── terraform/
│       ├── providers.tf                # Terraform and provider versions
│       ├── variables.tf                # Inputs and phase switches
│       ├── main.tf                     # Tags and resource group
│       ├── monitoring.tf               # Log Analytics workspace
│       ├── hub.tf                      # Hub VNet and subnets
│       ├── firewall.tf                 # Firewall, policy, rules, diagnostics
│       ├── bastion.tf                  # Azure Bastion
│       ├── spokes.tf                   # Calls of the spoke module (dev, prod)
│       ├── peering.tf                  # Hub <-> spoke peerings
│       ├── policy.tf                   # Azure Policy assignments
│       ├── outputs.tf                  # Values shown after apply
│       ├── terraform.tfvars.example    # Example values
│       ├── modules/
│       │   └── spoke/                  # VNet, NSG, route table, VM (used twice)
│       ├── README.md                   # Terraform deployment steps
│       └── WHY.md                      # Why it is done this way
│
├── docs/
│   ├── portal-explained.md             # Why the Portal steps look like this
│   ├── address-plan.md                 # Why these ranges
│   ├── test-matrix.md                  # Test results with evidence
│   ├── cost.md                         # Cost notes and cost log
│   ├── lessons-learned.md              # What went wrong and how it was fixed
│   └── screenshots/
│
├── scripts/                            # Helper scripts (bootstrap, tests, cleanup)
│
├── .github/
│   └── workflows/
│       └── validate.yml                # Validate Bicep and Terraform on every change
│
├── .gitignore
├── LICENSE
└── README.md
```

---

## Prerequisites

- An [Azure account](https://azure.microsoft.com/free/) and permission to create resources and policy assignments in the subscription
- An SSH key pair for the VMs (public key is entered in the VM settings):

```powershell
ssh-keygen -t ed25519
```

For the code-based methods only:

- [Azure CLI](https://learn.microsoft.com/cli/azure/install-azure-cli) and Bicep: `az --version`, `az bicep install`
- [Terraform](https://developer.hashicorp.com/terraform/install): `terraform -version`

---

# Deployment using Azure Portal

Open the [Azure Portal](https://portal.azure.com/). Every step has a link to the explanation in [docs/portal-explained.md](docs/portal-explained.md).

## Phase 1: Network foundation

### Step 1: Create a Resource Group

Search for **Resource groups** → **Create**:

| Setting          | Value                  |
| ---------------- | ---------------------- |
| `Subscription`   | `Azure subscription 1` |
| `Resource group` | `rg-hubspoke-lab`      |
| `Region`         | `Poland Central`       |

On the **Tags** tab add the tags from the [Tags](#tags) table with `deployment` = `portal`. Click **Review + create**, then **Create**.

![Azure Resource Group](docs/screenshots/01-resource-group.png)

---

### Step 2: Create the hub virtual network

Search for **Virtual networks** → **Create**. On the **Basics** tab:

| Setting                | Value                  |
| ---------------------- | ---------------------- |
| `Subscription`         | `Azure subscription 1` |
| `Resource group`       | `rg-hubspoke-lab`      |
| `Virtual network name` | `vnet-hub`             |
| `Region`               | `Poland Central`       |

On the **Security** tab leave Azure Bastion, Azure Firewall and DDoS protection **disabled**. They are created separately later.

On the **IP addresses** tab remove the default address space and subnet, then set `IPv4 address space` to `10.0.0.0/22` and add the subnets:

| Subnet name                     | Range           | Note                                        |
| ------------------------------- | --------------- | ------------------------------------------- |
| `AzureFirewallSubnet`           | `10.0.0.0/26`   | Exact name is mandatory, minimum size `/26` |
| `AzureBastionSubnet`            | `10.0.0.64/26`  | Exact name is mandatory, minimum size `/26` |
| `AzureFirewallManagementSubnet` | `10.0.0.128/26` | Only for the Basic Firewall SKU             |

Add the tags, click **Review + create**, then **Create**.

**Result:** the central network that will hold the shared services.

> **Why:** [Hub virtual network](docs/portal-explained.md#hub-virtual-network), [Address plan and subnet sizes](docs/portal-explained.md#address-plan-and-subnet-sizes)

![Hub virtual network](docs/screenshots/02-vnet-hub.png)

---

### Step 3: Create the dev virtual network

**Virtual networks → Create**. On the **Basics** tab use the same subscription, resource group and region as in Step 2 and the name `vnet-dev`. On the **IP addresses** tab:

| Setting                                       | Value               |
| --------------------------------------------- | ------------------- |
| `IPv4 address space`                          | `10.1.0.0/16`       |
| `Subnet name`                                 | `snet-dev-workload` |
| `Starting address`                            | `10.1.1.0`          |
| `Size`                                        | `/24`               |
| `Private subnet (no default outbound access)` | `Enabled`           |

Add the tags, click **Review + create**, then **Create**.

**Result:** an isolated network for the development environment.

> **Why:** [Private subnets](docs/portal-explained.md#private-subnets)

![Dev virtual network](docs/screenshots/03-vnet-dev.png)

---

### Step 4: Create the prod virtual network

Repeat Step 3 with these values:

| Setting                                       | Value           |
| --------------------------------------------- | --------------- |
| `Virtual network name`                        | `vnet-prod`     |
| `IPv4 address space`                          | `10.2.0.0/16`   |
| `Subnet name`                                 | `snet-prod-web` |
| `Starting address`                            | `10.2.1.0`      |
| `Size`                                        | `/24`           |
| `Private subnet (no default outbound access)` | `Enabled`       |

**Result:** an isolated network for production. The three ranges do not overlap.

![Prod virtual network](docs/screenshots/04-vnet-prod.png)

---

### Step 5: Create the VNet peering

There is **no** peering between `vnet-dev` and `vnet-prod`. Open **Virtual networks → `vnet-hub` → Peerings → Add** and configure the peering to dev:

| Setting                                                          | Value        |
| ---------------------------------------------------------------- | ------------ |
| `Peering link name` (this network, hub → dev)                    | `hub-to-dev` |
| `Allow 'vnet-hub' to access 'vnet-dev'`                          | `Enabled`    |
| `Allow 'vnet-hub' to receive forwarded traffic from 'vnet-dev'`  | `Enabled`    |
| `Allow gateway or route server in 'vnet-hub' to forward traffic` | `Disabled`   |
| `Enable 'vnet-hub' to use 'vnet-dev' remote gateway`             | `Disabled`   |
| `Remote virtual network`                                         | `vnet-dev`   |
| `Peering link name` (remote network, dev → hub)                  | `dev-to-hub` |
| `Allow 'vnet-dev' to access 'vnet-hub'`                          | `Enabled`    |
| `Allow 'vnet-dev' to receive forwarded traffic from 'vnet-hub'`  | `Enabled`    |

Repeat for prod with the names `hub-to-prod` and `prod-to-hub` and the remote network `vnet-prod`. Check that the **Peering status** is `Connected` for all four peerings.

**Result:** the hub is connected to both spokes. Traffic between the spokes is still impossible.

> **Why:** [VNet peering](docs/portal-explained.md#vnet-peering)

![Peering hub to dev](docs/screenshots/05-peering-hub-dev.png)

![Peering hub to prod](docs/screenshots/06-peering-hub-prod.png)

---

### Step 6: Create the application security group and NSGs

#### Application security group

**Application security groups → Create**:

| Setting          | Value                  |
| ---------------- | ---------------------- |
| `Subscription`   | `Azure subscription 1` |
| `Resource group` | `rg-hubspoke-lab`      |
| `Name`           | `asg-web`              |
| `Region`         | `Poland Central`       |

Add the tags, click **Review + create**, then **Create**.

**Result:** a label for "all web servers". NSG rules use it instead of IP addresses.

> **Why:** [Application security group](docs/portal-explained.md#application-security-group)

![Application security group](docs/screenshots/07-asg-web.png)

#### NSG for dev

**Network security groups → Create** with the name `nsg-dev` (same subscription, resource group and region, add the tags). Then open `nsg-dev` → **Inbound security rules → Add**:

| Priority | Name                | Source         | Source port | Destination | Dest. port | Protocol | Action |
| -------- | ------------------- | -------------- | ----------- | ----------- | ---------- | -------- | ------ |
| `100`    | `allow-bastion-ssh` | `10.0.0.64/26` | `*`         | `Any`       | `22`       | `TCP`    | Allow  |
| `4000`   | `deny-all-inbound`  | `Any`          | `*`         | `Any`       | `*`        | `Any`    | Deny   |

Open `nsg-dev` → **Subnets → Associate** and select `vnet-dev` / `snet-dev-workload`.

Dev accepts nothing from prod. Administration from Bastion is the only exception.

![NSG dev](docs/screenshots/08-nsg-dev.png)

#### NSG for prod

Create `nsg-prod` in the same way and add the inbound rules:

| Priority | Name                | Source         | Source port | Destination | Dest. port | Protocol | Action |
| -------- | ------------------- | -------------- | ----------- | ----------- | ---------- | -------- | ------ |
| `100`    | `allow-dev-web`     | `10.1.0.0/16`  | `*`         | `asg-web`   | `80,443`   | `TCP`    | Allow  |
| `110`    | `allow-bastion-ssh` | `10.0.0.64/26` | `*`         | `Any`       | `22`       | `TCP`    | Allow  |
| `4000`   | `deny-all-inbound`  | `Any`          | `*`         | `Any`       | `*`        | `Any`    | Deny   |

Associate `nsg-prod` with `vnet-prod` / `snet-prod-web`.

**Result:** the second layer of defense. Prod accepts only web traffic from dev and SSH from Bastion.

> **Why:** [Network security groups](docs/portal-explained.md#network-security-groups)

![NSG prod](docs/screenshots/09-nsg-prod.png)

---

### Step 7: Create the virtual machines

**Virtual machines → Create → Azure virtual machine**. On the **Basics** tab for the dev VM:

| Setting                | Value                                        |
| ---------------------- | -------------------------------------------- |
| `Subscription`         | `Azure subscription 1`                       |
| `Resource group`       | `rg-hubspoke-lab`                            |
| `Virtual machine name` | `vm-dev-01`                                  |
| `Region`               | `Poland Central`                             |
| `Availability options` | `No infrastructure redundancy required`      |
| `Image`                | `Ubuntu Server 24.04 LTS`                    |
| `Size`                 | `Standard_B2ats_v2 - 2 vcpus, 1 GiB memory`  |
| `Authentication type`  | `SSH public key`                             |
| `SSH Key Type`         | `Ed25519 SSH Format`                         |
| `Username`             | `azureuser`                                  |
| `Public inbound ports` | `None`                                       |

On the **Networking** tab:

| Setting                      | Value                           |
| ---------------------------- | ------------------------------- |
| `Virtual network`            | `vnet-dev`                      |
| `Subnet`                     | `snet-dev-workload`             |
| `Public IP`                  | `None`                          |
| `NIC network security group` | `None` (the subnet NSG is used) |

Add the tags, click **Review + create**, then **Create**.

> **Note:** auto-shutdown is not available in `Poland Central`. Stop the VMs manually after testing and make sure the status is **Stopped (deallocated)**, because only then compute is not billed.

![Dev virtual machine](docs/screenshots/10-vm-dev.png)

Create the prod VM in the same way:

| Setting                | `vm-prod-01`    |
| ---------------------- | --------------- |
| `Virtual network`      | `vnet-prod`     |
| `Subnet`               | `snet-prod-web` |
| `Public IP`            | `None`          |
| `Public inbound ports` | `None`          |

> A second prod VM would better demonstrate how `asg-web` applies a rule to a group of servers, but the subscription has VM quota limits in this region, so a single prod VM is used.

#### Add the prod VM to the ASG

Open `vm-prod-01` → **Networking → Network interface → Application security groups**, select `asg-web` and save. Without this step the group is empty and dev cannot reach prod.

**Result:** two VMs without public IPs. The prod VM is labeled as a web server.

> **Why:** [Virtual machines](docs/portal-explained.md#virtual-machines)

![Prod virtual machine](docs/screenshots/11-vm-prod.png)

#### Check phase 1

- [x] Three VNets with non-overlapping ranges
- [x] All four peerings are `Connected`
- [x] No peering between `vnet-dev` and `vnet-prod`
- [x] VMs have **no public IP** (check **Virtual machines → Public IP address** column)
- [x] NSGs are associated with the workload subnets

---

## Phase 2: Firewall, routing and Bastion (paid)

### Step 8: Create the Log Analytics workspace

**Log Analytics workspaces → Create**:

| Setting          | Value                  |
| ---------------- | ---------------------- |
| `Subscription`   | `Azure subscription 1` |
| `Resource group` | `rg-hubspoke-lab`      |
| `Name`           | `law-hubspoke`         |
| `Region`         | `Poland Central`       |

Add the tags, click **Review + create**, then **Create**.

**Result:** a place where the Firewall writes its logs, so each decision can be proved later with a query.

> **Why:** [Log Analytics workspace](docs/portal-explained.md#log-analytics-workspace)

![Log Analytics workspace](docs/screenshots/12-log-analytics.png)

---

### Step 9: Create Azure Firewall

**Firewalls → Create**. On the **Basics** tab:

| Setting                                     | Value                       |
| ------------------------------------------- | --------------------------- |
| `Subscription`                              | `Azure subscription 1`      |
| `Resource group`                            | `rg-hubspoke-lab`           |
| `Name`                                      | `afw-hub`                   |
| `Region`                                    | `Poland Central`            |
| `Firewall SKU`                              | `Basic`                     |
| `Firewall policy`                           | `Add new` → `afwp-hub`      |
| `Choose a virtual network`                  | `Use existing` → `vnet-hub` |
| `Public IP address`                         | `Add new` → `pip-afw-hub`   |
| `Management public IP address` (Basic only) | `Add new` → `pip-afw-mgmt`  |

Add the tags, click **Review + create**, then **Create**. The deployment takes several minutes.

When it is done, open the Firewall → **Overview** and write down the **Private IP address**. It is needed for the route tables.

| Value               | Result     |
| ------------------- | ---------- |
| Firewall private IP | `10.0.0.4` |

**Result:** the central control point in the hub.

> **Why:** [Azure Firewall](docs/portal-explained.md#azure-firewall) (policy, public IP, management IP)

![Azure Firewall](docs/screenshots/13-firewall.png)

---

### Step 10: Configure the Firewall policy

Open **Firewall policies → `afwp-hub`**.

#### Network rule: dev to prod

**Network rules → Add a rule collection**:

| Setting                  | Value                               |
| ------------------------ | ----------------------------------- |
| `Name`                   | `net-rules`                         |
| `Rule collection type`   | `Network`                           |
| `Priority`               | `100`                               |
| `Rule collection action` | `Allow`                             |
| `Rule collection group`  | `DefaultNetworkRuleCollectionGroup` |

Rule:

| Setting             | Value             |
| ------------------- | ----------------- |
| `Name`              | `dev-to-prod-web` |
| `Source`            | `10.1.0.0/16`     |
| `Protocol`          | `TCP`             |
| `Destination ports` | `80, 443`         |
| `Destination`       | `10.2.0.0/16`     |

#### Application rule: Ubuntu updates

**Application rules → Add a rule collection**:

| Setting                  | Value                                   |
| ------------------------ | --------------------------------------- |
| `Name`                   | `app-rules`                             |
| `Rule collection type`   | `Application`                           |
| `Priority`               | `200`                                   |
| `Rule collection action` | `Allow`                                 |
| `Rule collection group`  | `DefaultApplicationRuleCollectionGroup` |

Rule:

| Setting            | Value                      |
| ------------------ | -------------------------- |
| `Name`             | `ubuntu-updates`           |
| `Source`           | `10.1.0.0/16, 10.2.0.0/16` |
| `Protocol`         | `http:80, https:443`       |
| `Destination type` | `FQDN`                     |
| `Destination`      | `azure.archive.ubuntu.com` |

Everything that matches no rule is **denied by default**, so no extra deny rule is needed.

**Result:** only the allowed flows pass. Everything else is blocked and logged.

> **Why:** [Firewall rules](docs/portal-explained.md#firewall-rules)

![Firewall rules](docs/screenshots/14-firewall-rules.png)

---

### Step 11: Create the route tables

**Route tables → Create**:

| Setting                    | Value                  |
| -------------------------- | ---------------------- |
| `Subscription`             | `Azure subscription 1` |
| `Resource group`           | `rg-hubspoke-lab`      |
| `Region`                   | `Poland Central`       |
| `Name`                     | `rt-dev`               |
| `Propagate gateway routes` | `No`                   |

Add the tags, click **Review + create**, then **Create**. Open `rt-dev` → **Routes → Add**:

| Setting                    | Value               |
| -------------------------- | ------------------- |
| `Route name`               | `default-to-firewall` |
| `Destination type`         | `IP Addresses`      |
| `Destination IP addresses` | `0.0.0.0/0`         |
| `Next hop type`            | `Virtual appliance` |
| `Next hop address`         | `10.0.0.4`          |

Open `rt-dev` → **Subnets → Associate** and select `vnet-dev` / `snet-dev-workload`.

![Route table dev](docs/screenshots/15-route-table-dev.png)

Create `rt-prod` in the same way, with the same route, and associate it with `vnet-prod` / `snet-prod-web`.

![Route table prod](docs/screenshots/16-route-table-prod.png)

**Result:** everything that leaves a spoke towards a network it does not know goes to the Firewall, which becomes the single point where every connection is inspected, allowed or denied.

> **Why:** [Route tables](docs/portal-explained.md#route-tables) (why `0.0.0.0/0`, why `10.0.0.4`, why both tables)

---

### Step 12: Create Azure Bastion

**Bastions → Create**:

| Setting             | Value                          |
| ------------------- | ------------------------------ |
| `Subscription`      | `Azure subscription 1`         |
| `Resource group`    | `rg-hubspoke-lab`              |
| `Name`              | `bas-hub`                      |
| `Region`            | `Poland Central`               |
| `Tier`              | `Basic`                        |
| `Virtual network`   | `vnet-hub`                     |
| `Subnet`            | `AzureBastionSubnet`           |
| `Public IP address` | `Create new` → `vnet-hub-IPv4` |

Add the tags, click **Review + create**, then **Create**.

**Result:** secure access to the VMs through the browser. No SSH port is open to the internet. Bastion is billed per hour, so delete it after testing.

> **Why:** [Azure Bastion](docs/portal-explained.md#azure-bastion)

![Azure Bastion](docs/screenshots/17-bastion.png)

---

### Step 13: Send Firewall logs to Log Analytics

Open the Firewall `afw-hub` → **Monitoring → Diagnostic settings → Add diagnostic setting**:

| Setting                   | Value                                                            |
| ------------------------- | ---------------------------------------------------------------- |
| `Diagnostic setting name` | `diag-afw-to-law`                                                |
| `Logs`                    | Select Network rule, Application rule and DNS logs, or `allLogs` |
| `Destination`             | `Send to Log Analytics workspace`                                |
| `Subscription`            | `Azure subscription 1`                                           |
| `Log Analytics workspace` | `law-hubspoke`                                                   |
| `Destination table`       | `Resource specific`                                              |

Click **Save**.

> **Why:** [Diagnostic settings](docs/portal-explained.md#diagnostic-settings)

![Diagnostic settings](docs/screenshots/18-diagnostic-settings.png)

#### Install a test web server on the prod VM

The prod VM must answer web requests, otherwise the dev to prod test proves nothing.

1. Open **Virtual machines → `vm-prod-01` → Connect → Connect via Bastion**.
2. Sign in with **SSH Private Key from Local File** and select the `.pem` file.
3. Run:

```bash
sudo apt update
sudo apt install -y nginx
systemctl status nginx --no-pager
curl -s localhost | head -n 5
```

`apt update` goes to the internet. It works only because the application rule allows the Ubuntu mirror, so this step already tests the rule.

#### Check phase 2

- [x] Firewall is `Succeeded` and has a private IP
- [x] Route tables point to the Firewall private IP and are associated with the spoke subnets
- [x] Bastion connects to the VMs from the Portal
- [x] Diagnostic logs are sent to the workspace

---

## Phase 3: Governance and cost control

### Step 14: Assign Azure Policy

**Policy → Authoring → Assignments → Assign policy**. Create three assignments with scope `rg-hubspoke-lab`:

| Assignment name            | Policy definition                               | Parameters                            | Effect |
| -------------------------- | ----------------------------------------------- | ------------------------------------- | ------ |
| `deny-nic-public-ips`      | `Network interfaces should not have public IPs` | none                                  | Deny   |
| `require-env-tag`          | `Require a tag on resources`                    | `Tag name`: `env`                     | Deny   |
| `allowed-locations-poland` | `Allowed locations`                             | `Allowed locations`: `Poland Central` | Deny   |

For each assignment select the **Scope** → resource group, select the **Policy definition**, fill in the **Parameters**, click **Review + create**, then **Create**.

**Result:** risky configurations are rejected at creation time.

> **Why:** [Azure Policy](docs/portal-explained.md#azure-policy)

![Policy assignments](docs/screenshots/19-policy-assignments.png)

---

### Step 15: Create a budget alert

**Cost Management → Budgets → Add**:

| Setting        | Value                               |
| -------------- | ----------------------------------- |
| `Scope`        | Subscription (or `rg-hubspoke-lab`) |
| `Name`         | `budget-hubspoke-lab`               |
| `Reset period` | `Monthly`                           |
| `Amount`       | `<amount you are ready to spend>`   |

On the **Set alerts** page:

| Alert condition              | Value          |
| ---------------------------- | -------------- |
| `Actual cost`, `% of budget` | `50`, `80`, `100` |
| `Alert recipients (email)`   | `<your email>` |

Click **Create**.

**Result:** an email arrives before the spending gets out of control.

> **Why:** [Budget alert](docs/portal-explained.md#budget-alert)

![Budget](docs/screenshots/21-budget.png)

---

## Result of the Portal deployment

Open **Resource group → Overview** and check that all resources are in place.

![Deployed Azure resources](docs/screenshots/30-resources.png)

---

## Verification

The tests prove that the design works: traffic between the spokes is controlled by the Firewall, allowed traffic passes, and everything else is blocked. Run them in one session while the Firewall and Bastion exist, then delete the expensive resources (see [Clean up](#clean-up)).

**Before you start:**

- `afw-hub` and `bas-hub` are `Succeeded`.
- Both VMs are **Running**, not Stopped (deallocated).
- `nginx` is installed on `vm-prod-01` (Step 13).
- Note the private IP of `vm-prod-01` (VM → **Overview**). The tests below use `10.2.1.4`.

| #  | Test                              | How                                                                        | Expected                                                   | Evidence                                     |
| -- | --------------------------------- | -------------------------------------------------------------------------- | ---------------------------------------------------------- | -------------------------------------------- |
| 1  | Peering is connected              | `vnet-hub` → **Peerings**                                                  | all four peerings show `Connected`                         | ![22](docs/screenshots/22-peering-connected.png)      |
| 2  | Traffic goes through the Firewall | `vm-dev-01` → NIC → **Effective routes**                                   | `0.0.0.0/0`, `Virtual appliance`, `10.0.0.4`, source `User`| ![23](docs/screenshots/23-effective-routes.png)       |
| 3  | Allowed: dev → prod over HTTP     | on `vm-dev-01`: `curl -s --max-time 10 http://10.2.1.4 \| head -n 5`        | HTML of the default nginx page                             | ![24](docs/screenshots/24-dev-to-prod-allowed.png)    |
| 4  | Denied: ICMP and port 8080        | on `vm-dev-01`: `ping -c 3 10.2.1.4` and `curl -s --max-time 5 http://10.2.1.4:8080 ; echo "exit code: $?"` | no ping replies, `curl` times out (exit code `28`) | ![25](docs/screenshots/25-dev-to-prod-denied.png)     |
| 5  | Ubuntu updates are allowed        | on any VM: `sudo apt update`                                               | package lists downloaded without errors                    | ![26](docs/screenshots/26-apt-update.png)             |
| 6  | Other websites are blocked        | on any VM: `curl -s --max-time 5 -I https://youtube.com ; echo "exit code: $?"` | request fails (exit code `35` or `28`)                | ![27](docs/screenshots/27-internet-blocked.png)       |
| 7  | Firewall logs                     | wait 5 to 10 minutes, then run the KQL query below                         | rows with `Allow` (tests 3, 5) and `Deny` (tests 4, 6)     | ![28](docs/screenshots/28-firewall-logs.png)          |
| 8  | Policy blocks a risky resource    | create a public IP in `rg-hubspoke-lab` with an empty `env` tag            | `RequestDisallowedByPolicy`, policy `Require a tag on resources` | ![20](docs/screenshots/20-policy-work-check.png) |

KQL query for test 7:

```kusto
let net = AZFWNetworkRule
| project TimeGenerated, Type="Network", SourceIp, Target=DestinationIp, Port=DestinationPort, Protocol, Action, Rule;
let app = AZFWApplicationRule
| project TimeGenerated, Type="Application", SourceIp, Target=Fqdn, Port=DestinationPort, Protocol, Action, Rule;
union net, app
| where TimeGenerated > ago(3h)
| summarize Hits=count(), Last=max(TimeGenerated) by Type, SourceIp, Target, Port, Protocol, Action, Rule
| order by Last desc
```

Error text for test 8:

```text
Resource 'pip-policy-test' was disallowed by policy.
Code: RequestDisallowedByPolicy
Policy: Require a tag on resources
```

What each test proves and why it behaves this way: [Verification tests](docs/portal-explained.md#verification-tests).

---

## Clean up

Azure Firewall and Azure Bastion are billed per hour for as long as they exist, so delete them as soon as the tests are finished. The rest (virtual networks, peerings, NSGs, route tables, Log Analytics, policies) costs almost nothing and can stay.

### Option 1: delete only the expensive resources

1. Open **Resource groups → `rg-hubspoke-lab`**, select **Azure Firewall** (`afw-hub`) and **Azure Bastion** (`bas-hub`), and click **Delete**.
2. Delete the public IP addresses. They are separate resources and **are not removed together with the Firewall or Bastion**, and a Standard public IP is billed even when nothing uses it. Open **Public IP addresses**, filter by `rg-hubspoke-lab` and delete every address with an empty **Associated to** column (`pip-afw-hub`, `pip-afw-mgmt` and the Bastion address).
3. Stop the virtual machines and make sure the status is **Stopped (deallocated)**.
4. Keep the firewall policy `afwp-hub`: it holds the rules, costs nothing and can be attached to a new Firewall later.
5. Open **Cost Management → Cost analysis** and check that no unexpected charges appear.

> Route tables point to the Firewall private IP `10.0.0.4`. While the Firewall does not exist, spoke VMs lose internet access and cannot reach each other. This is expected.

### Option 2: delete everything

Open **Resource groups → `rg-hubspoke-lab` → Delete resource group** and type the group name to confirm. All resources inside are removed, including the public IP addresses and the policy assignments scoped to this resource group.

---

## What's next

The same environment as code:

- **Bicep:** [infrastructure/bicep/README.md](infrastructure/bicep/README.md), explanations in [WHY.md](infrastructure/bicep/WHY.md)
- **Terraform:** [infrastructure/terraform/README.md](infrastructure/terraform/README.md), explanations in [WHY.md](infrastructure/terraform/WHY.md)

Other documents: [address plan](docs/address-plan.md), [test matrix](docs/test-matrix.md), [cost notes](docs/cost.md), [lessons learned](docs/lessons-learned.md).

### CI

`.github/workflows/validate.yml` validates the Bicep and Terraform code on every pull request and on every push to `main`. A broken template is caught before it is merged.
