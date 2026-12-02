# Terraform: why it is done this way

Explanations for the Terraform configuration in [README.md](README.md). Why the Azure resources themselves are designed this way is in [docs/portal-explained.md](../../docs/portal-explained.md).

---

## Structure

```text
infrastructure/terraform/
├── providers.tf              # terraform block and provider
├── variables.tf              # input variables and phase switches
├── main.tf                   # locals (tags) and resource group
├── monitoring.tf             # Log Analytics workspace
├── hub.tf                    # hub VNet and subnets
├── firewall.tf               # firewall, policy, rules, diagnostics
├── bastion.tf                # Bastion and its public IP
├── spokes.tf                 # module calls: spoke_dev, spoke_prod
├── peering.tf                # hub <-> spoke peerings
├── policy.tf                 # Azure Policy assignments
├── outputs.tf                # values shown after apply
├── terraform.tfvars.example
├── .terraform.lock.hcl
└── modules/
    └── spoke/
        ├── main.tf
        ├── variables.tf
        └── outputs.tf
```

| Choice | Why |
| ------ | --- |
| Flat files in the root, one module (`spoke`) | Most resources exist once, so separate modules would need more code to pass variables than the resources themselves. Dev and prod are almost identical, so one module called twice removes the duplication |
| Files named by topic (`firewall.tf`, `bastion.tf`) | The structure reads like the architecture. Terraform merges all `.tf` files in a folder, so file names do not affect the order of creation |
| `providers.tf` separate from `main.tf` | Connection settings (provider, versions) are kept apart from the resources. The `provider` block is written only in the root, modules inherit it |
| `modules/spoke/` is a template, `spokes.tf` calls it | The module creates nothing until it is called. The two calls in `spokes.tf` are where dev differs from prod |
| Module has its own `variables.tf` | A module sees only what is passed to it in the `module` block. It does not read `terraform.tfvars` or the root variables |

Values reach the module like this:

```text
terraform.tfvars → variables.tf (root) → module "spoke_dev" { ... } → modules/spoke/variables.tf
```

Why not seven modules like in Bicep? A module is worth it when a block is **repeated** or when it is a boundary that is switched and changed on its own. Bastion, monitoring and policy exist once, so a module for each would be three files, a call and a chain of variables around two resources.

---

## Variables and phase switches

| Choice | Why |
| ------ | --- |
| `terraform.tfvars` not in Git | It contains the subscription ID and the SSH key. Git has only `terraform.tfvars.example` |
| `variables.tf` declares, `terraform.tfvars` sets values | A key in tfvars without a declaration is ignored with a warning |
| `ssh_public_key` without `default` | Terraform asks for it instead of deploying VMs with a wrong key |
| `deploy_compute / firewall / bastion / policy` | The same phases as in the Bicep version. Expensive resources are off by default |
| `environment` default `lab` | It becomes the value of the `env` tag |

Priority of a variable value, from the weakest to the strongest:

| # | Source | Example |
| - | ------ | ------- |
| 1 | `default` in `variables.tf` | `default = false` |
| 2 | environment variable | `$env:TF_VAR_deploy_firewall = "true"` |
| 3 | `terraform.tfvars` | `deploy_firewall = true` |
| 4 | `*.auto.tfvars` | `prod.auto.tfvars` |
| 5 | `-var` and `-var-file` | `terraform apply -var="deploy_firewall=true"` |

So `true` in `terraform.tfvars` wins over `default = false`.

---

## Tags

```hcl
locals {
  tags = {
    project    = "hub-spoke"
    owner      = "illia"
    env        = var.environment   # "lab"
    deployment = "terraform"
    purpose    = "Pet-Project"
  }
}
```

| Choice | Why |
| ------ | --- |
| The key is `env`, not `environment` | The policy `require-env-tag` denies every resource without the tag `env`. A different key would make the resources fail the policy |
| `deployment = "terraform"` | Resources from the Portal, Bicep and Terraform can be told apart in Cost Management |
| One `local.tags` object on every resource | The tags are defined once and changed in one place |

---

## Why `count`, `[0]` and `try`

```hcl
count = var.deploy_firewall ? 1 : 0
```

| `deploy_firewall` | `count` | Result |
| ----------------- | ------- | ------ |
| `false` | `0` | nothing is created, and nothing is billed |
| `true` | `1` | one instance is created |

- Switching from `true` to `false` and running `terraform apply` **deletes** the resource. This turns an expensive phase off without `destroy`.
- A resource with `count` is a list of instances, so it is referenced by index: `azurerm_public_ip.firewall[0].id`. The `1` and `0` in `? 1 : 0` are the number of instances, the `[0]` is the index of an instance.
- `count` is set on **every** resource of a group (public IP, policy, firewall, diagnostic setting), so a `[0]` reference is never evaluated while they are off.

### Why `firewall_private_ip` uses `try`

```hcl
firewall_private_ip = try(azurerm_firewall.hub[0].ip_configuration[0].private_ip_address, null)
```

| Part | Meaning |
| ---- | ------- |
| `azurerm_firewall.hub[0]` | the first instance of the firewall (`count` makes it a list) |
| `.ip_configuration[0]` | the first `ip_configuration` block (blocks are lists too) |
| `.private_ip_address` | the address assigned by Azure, known only after creation |
| `try(..., null)` | return `null` if the firewall does not exist |

The value is read **always**, also when the firewall is off, because the spokes receive it. Without `try` Terraform would fail on an empty list.

The route itself is switched by the boolean `route_via_firewall` (= `deploy_firewall`), **not** by checking the IP for `null`. `count` must be known at `plan` time, and the firewall IP is known only after `apply`. So the IP is passed as a plain value (`next_hop_in_ip_address`), and the on/off decision is made by a value that is known in advance.

| Firewall | `route_via_firewall` | `firewall_private_ip` | Route `0.0.0.0/0` |
| -------- | -------------------- | --------------------- | ----------------- |
| on | `true` | `10.0.0.4` | created |
| off | `false` | `null` | not created |

---

## Hub network

### `address_space` and `address_prefixes`

| Level | What it is | Where it is set |
| ----- | ---------- | --------------- |
| `address_space` | the whole VNet range | variable `hub_address_space` = `10.0.0.0/22` |
| `address_prefixes` | one subnet inside that range | `hub.tf`, calculated with `cidrsubnet()` |

A subnet must lie inside the `address_space` of its VNet. The VNet ranges must not overlap, otherwise peering cannot be created. Both parameters are lists, because Azure allows several ranges. This project uses one, so `[0]` is taken.

### Why `cidrsubnet(var.hub_address_space[0], 4, N)`

```hcl
cidrsubnet(var.hub_address_space[0], 4, 1)
#          ^ 10.0.0.0/22             ^ ^ block number
#                                    └ bits added to the mask
```

- `/22` plus 4 bits gives `/26`. Azure Firewall, its management subnet and Bastion need at least `/26`.
- The `/22` splits into 16 blocks of `/26`. The number `N` picks one of them.

| `N` | Block | Subnet |
| --- | ----- | ------ |
| `0` | `10.0.0.0/26` | `AzureFirewallSubnet` |
| `1` | `10.0.0.64/26` | `AzureBastionSubnet` |
| `2` | `10.0.0.128/26` | `AzureFirewallManagementSubnet` |
| 3 to 15 | `10.0.0.192/26` and up | free |

The numbers follow the address plan, so the Terraform subnets are identical to the Portal and Bicep ones. Azure reserves `.0` to `.3` in each subnet, so the first usable address in block `0` is `10.0.0.4`, and that is the private IP of the Firewall.

The addresses are **calculated from the variable**, so changing `hub_address_space` recalculates all subnets. With direct strings every subnet would have to be changed by hand. Check the result without creating anything:

```powershell
terraform console
> cidrsubnet("10.0.0.0/22", 4, 1)
"10.0.0.64/26"
```

The subnets are free, so they have no `count`. Their names are mandatory: `AzureFirewallSubnet`, `AzureBastionSubnet`, `AzureFirewallManagementSubnet`.

### Spoke subnets

```hcl
subnet_prefix = cidrsubnet(var.dev_address_space[0], 8, 1)
```

`/16` plus 8 bits gives `/24`, and block `1` is the third octet `1`: `10.1.1.0/24` for dev and `10.2.1.0/24` for prod.

### Private subnets

```hcl
default_outbound_access_enabled = false
```

This is the Terraform form of the Portal setting **Private subnet (no default outbound access)**. A VM then reaches the internet only through the route table and the Firewall, not through an implicit Azure address that bypasses it.

---

## Log Analytics workspace

`law-hubspoke` is a plain workspace (`PerGB2018`). It is created before the Firewall, because the diagnostic setting needs its ID.

---

## Firewall

| Choice | Why |
| ------ | --- |
| SKU `Basic` (`sku_tier`) | Enough for network and application rules. The policy `sku` has to match |
| Two public IPs, `pip-afw-hub` and `pip-afw-mgmt` | The Basic SKU needs a separate management IP and the `AzureFirewallManagementSubnet` |
| Public IPs: `Standard` SKU, `Static` allocation | Requirements of the Firewall. A dynamic address would change after a restart |
| Policy `afwp-hub` is a separate resource | The firewall only references it with `firewall_policy_id`. Rules can be changed without touching the firewall |
| Diagnostic setting `diag-afw-to-law` | Allowed and denied traffic is visible in the logs and is used as evidence |
| `log_analytics_destination_type = "Dedicated"` | The Terraform form of **Resource specific**. Logs go to `AZFWNetworkRule` and `AZFWApplicationRule` instead of `AzureDiagnostics` |
| `count` on every resource | The whole group exists only in phase 2 |

### Rules

Azure Firewall **denies all traffic by default**. Only what is allowed explicitly passes.

```text
azurerm_firewall_policy              afwp-hub
├── rule collection group            DefaultNetworkRuleCollectionGroup
│   └── network rule collection      net-rules (priority 100, Allow)
│       └── rule                     dev-to-prod-web: TCP 80, 443, 10.1.0.0/16 → 10.2.0.0/16
└── rule collection group            DefaultApplicationRuleCollectionGroup
    └── application rule collection  app-rules (priority 200, Allow)
        └── rule                     ubuntu-updates: http:80, https:443 → azure.archive.ubuntu.com
```

| Rule | Why |
| ---- | --- |
| `dev-to-prod-web` | Dev and prod are not peered with each other, so traffic goes through the firewall, which lets only the web ports pass |
| `ubuntu-updates` by FQDN | VMs have no public IP and the default route goes to the firewall. Without it `apt update` would fail. A domain name keeps working when the mirror changes its IPs |

A lower priority number is checked first. Network rules are evaluated before application rules.

---

## Bastion

| Choice | Why |
| ------ | --- |
| Azure Bastion instead of public IPs on VMs | VMs stay private. SSH works from the browser through the Portal |
| SKU `Basic` | It supports peered networks, so one Bastion in the hub serves both spokes |
| Standard static public IP `pip-bas-hub` | Required by Bastion |
| `count = var.deploy_bastion ? 1 : 0` | Bastion is billed hourly, so it is a separate switch |

---

## The spoke module

`modules/spoke/` is a template. `spokes.tf` calls it twice with different parameters.

| Resource | Name | Created when |
| -------- | ---- | ------------ |
| VNet | `vnet-dev` / `vnet-prod` | always |
| Subnet | `snet-dev-workload` / `snet-prod-web` | always |
| NSG | `nsg-dev` / `nsg-prod` | always |
| NSG rules and the subnet association | | always |
| Route table, route and association | `rt-dev` / `rt-prod` | `route_via_firewall = true` |
| ASG | `asg-web` | `create_asg = true` (prod only) |
| NIC, VM, ASG association | `vm-dev-01` / `vm-prod-01` | `deploy_compute = true` |

| Choice | Why |
| ------ | --- |
| One module for dev and prod | The two spokes differ only in parameters: name, address range, subnet, VM name, `create_asg` |
| VM has no public IP and no inbound rule from the internet | The only way in is Bastion, and the only way out is the Firewall |
| SSH key only (`admin_ssh_key`) | No password. The key comes from the `ssh_public_key` variable |
| Ubuntu 24.04 LTS, `Standard_B2ats_v2` | The same image and size as in the Portal and Bicep |

Module outputs: VNet ID and name, subnet ID, ASG ID, VM private IP. The root uses them for peering and outputs.

---

## Network security group

```text
nsg-dev:   100  allow-bastion-ssh   10.0.0.64/26 → any : 22
           4000 deny-all-inbound    any → any
nsg-prod:  100  allow-dev-web       10.1.0.0/16 → asg-web : 80, 443
           110  allow-bastion-ssh   10.0.0.64/26 → any : 22
           4000 deny-all-inbound    any → any
```

| Choice | Why |
| ------ | --- |
| One NSG per spoke | Every spoke is its own security zone, and the module is called once per spoke |
| NSG is attached to the **subnet** | The rules apply to every VM in the subnet, including VMs added later |
| The association is a separate resource | In Terraform an NSG and its subnet are linked by `azurerm_subnet_network_security_group_association`. Without it the NSG exists but filters nothing |
| Rules are separate `azurerm_network_security_rule` resources | The web rule exists only in prod, so it needs `count`. Inline `security_rule` blocks and separate rule resources must not be mixed in one NSG |
| `deny-all-inbound` at `4000` | It sits before the default `AllowVnetInBound` (`65000`), so it blocks traffic from the peered networks too |
| `allow-bastion-ssh` from `10.0.0.64/26` | SSH is accepted only from the Bastion subnet |
| Destination `asg-web` instead of an IP | The rule follows the role of a server, not its address. In Terraform this is `destination_application_security_group_ids`, and it cannot be combined with `destination_address_prefix` |
| Source of `allow-dev-web` is the range `10.1.0.0/16` | An ASG works only within one VNet, so the dev source is a range |

The module receives the Bastion subnet range and the web source range as variables, so no address is hard-coded in the rules.

### Default rules every NSG has

| Direction | Priority | Rule | Effect |
| --------- | -------- | ---- | ------ |
| Inbound | 65000 | `AllowVnetInBound` | allow traffic from the `VirtualNetwork` tag (own VNet and peered VNets) |
| Inbound | 65001 | `AllowAzureLoadBalancerInBound` | allow health probes |
| Inbound | 65500 | `DenyAllInBound` | deny everything else |
| Outbound | 65000 | `AllowVnetOutBound` | allow traffic to the `VirtualNetwork` tag |
| Outbound | 65001 | `AllowInternetOutBound` | allow traffic to the internet |
| Outbound | 65500 | `DenyAllOutBound` | deny everything else |

---

## Route table

```hcl
resource "azurerm_route_table" "this" {
  count                         = var.route_via_firewall ? 1 : 0
  bgp_route_propagation_enabled = false

  route {
    name                   = "default-to-firewall"
    address_prefix         = "0.0.0.0/0"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = var.firewall_private_ip
  }
}
```

| Choice | Why |
| ------ | --- |
| `bgp_route_propagation_enabled = false` | The Terraform form of **Propagate gateway routes: No**. Routes from a VPN or ExpressRoute gateway cannot override the route to the Firewall |
| `0.0.0.0/0` | "Any destination". Azure picks the most specific route, so this one catches only what no other route claims. Local and hub traffic stays direct |
| `next_hop_type = "VirtualAppliance"` | Send the packet to the Firewall address and let it decide |
| Next hop is the Firewall **private** IP | The Firewall is inside the hub VNet, and the spokes reach it through the peering |
| Association with the **workload subnet** only | A `0.0.0.0/0` route on the Firewall, Bastion or management subnet would break them |
| One table per spoke (`rt-dev`, `rt-prod`) | The reply from prod to dev must also pass the Firewall. Otherwise it bypasses it and is lost (asymmetric routing) |
| Table, route and association are created together, only with the Firewall | A route to a Firewall that does not exist would drop all traffic of the spoke. This differs from Bicep, where the empty tables exist from phase 1 |

How a dev request reaches prod:

```text
vm-dev-01 → rt-dev (0.0.0.0/0) → Firewall 10.0.0.4 → network rule (TCP 80/443)
          → peering hub → prod → vm-prod-01
vm-prod-01 → rt-prod (0.0.0.0/0) → Firewall → peering hub → dev → vm-dev-01   (reply)
```

---

## Application security group

```hcl
resource "azurerm_application_security_group" "web" {
  count = var.create_asg ? 1 : 0
  name  = "asg-web"
}

resource "azurerm_network_interface_application_security_group_association" "vm" {
  count = var.deploy_compute && var.create_asg ? 1 : 0
}
```

An ASG is a label for a group of VMs. NSG rules use the group name instead of IP addresses, so a rule is written by role ("allow web traffic to the web servers").

| Choice | Why |
| ------ | --- |
| ASG instead of IP addresses in rules | If a VM is replaced or its IP changes, the rule stays the same |
| Membership is set on the **NIC** | A VM belongs to a group through its network interface. This is why there is a separate association resource |
| `create_asg = true` only for prod | The web tier is `vm-prod-01`. Dev has no web role |
| `count` on the ASG | It is created only where `create_asg` is `true` |
| `deploy_compute && create_asg` on the association | The association needs a NIC, so it exists only when VMs are deployed **and** the group exists |

The rule `allow-dev-web` uses this group as its destination, so without the association the group is empty and dev cannot reach prod.

---

## Peering

```hcl
resource "azurerm_virtual_network_peering" "hub_to_spoke" {
  for_each = local.spokes
  name     = "hub-to-${each.key}"
  ...
}
```

| Choice | Why |
| ------ | --- |
| Hub ↔ dev and hub ↔ prod only | This is the hub-and-spoke model. There is **no** dev ↔ prod peering |
| Four peering resources | Peering works in one direction each, so both sides are created (`hub-to-dev`, `dev-to-hub`, `hub-to-prod`, `prod-to-hub`). With only one side the status stays `Initiated` |
| `for_each` over a map of spokes | Two resource blocks create four peerings, and a new spoke is one new entry |
| `allow_forwarded_traffic = true` | A spoke accepts packets that the Firewall forwards from somewhere else |
| Gateway options stay off | There is no VPN or ExpressRoute gateway |
| Created in the root (`peering.tf`) | It needs the hub VNet and both spoke VNets, so it fits after the modules |

Dev reaches prod only through the Firewall, which is what the Firewall rules and the tests verify.

---

## Policy

```text
deny-nic-public-ips       Network interfaces should not have public IPs      no parameters
require-env-tag           Require a tag on resources                         tagName = env
allowed-locations-poland  Allowed locations                                  listOfAllowedLocations = polandcentral
```

| Choice | Why |
| ------ | --- |
| Three `azurerm_resource_group_policy_assignment` with `for_each` | The same three assignments as in the Portal and Bicep. One block, three entries |
| Scope: the resource group | Policies affect only this lab, not the whole subscription |
| Built-in definitions found by display name (`data "azurerm_policy_definition"`) | No GUID has to be copied by hand |
| Parameters passed with `jsonencode` | The assignment parameters are a JSON string |
| `count`/filter by `deploy_policy` | Policy is the last phase |
| Phase 3, after everything else | A policy with `Deny` effect must not block the deployment itself |

Because of `require-env-tag`, every resource created after the policy is assigned must carry the tag `env`. That is why `env` is in `local.tags`.

---

## State

Terraform remembers what it created in `terraform.tfstate`. It compares the code, the state and Azure to decide what to change.

- Never edit it by hand.
- Never commit it, it contains resource IDs and other details.
- If you delete it, Terraform forgets the resources and tries to create them again, so the clean up has to be done manually in Azure.

For a pet project a local state file is enough. A team stores it remotely (for example in an Azure Storage container) and runs `plan` and `apply` from a pipeline.

---

## Terraform vs Bicep

| Aspect | Bicep | Terraform |
| ------ | ----- | --------- |
| Phases | parameters `deployFirewall`, ... | variables `deploy_firewall`, ... with `count` |
| Modules | 7 files in `modules/` | one module (`spoke`), the rest in root files |
| Removing a resource | Incremental mode never deletes | Switch to `false` and `apply` deletes it |
| State | Azure itself | `terraform.tfstate` file (not in Git) |
| Preview | `what-if` | `terraform plan` |
| Resource group | created by `bootstrap.ps1` | created by Terraform (`rg-hubspoke-tf`) |
| Empty route tables in phase 1 | yes | no, created together with the Firewall |
| Login in CI | OIDC, `what-if` in the pipeline | validation only, no Azure login |

Terraform and Bicep must **not** deploy into the same resource group at the same time. They would try to manage the same resources.

---

## Troubleshooting

| Problem | Solution |
| ------- | -------- |
| `No configuration files` | Run the commands from `infrastructure/terraform/`, not from the repository root |
| `Value for undeclared variable` | The key from `terraform.tfvars` is missing in `variables.tf`, or the file is not saved |
| `Missing required argument` in a `module` block | The module variable has no `default` and was not passed in the call |
| `Unreadable module directory` | The files are not in `modules/spoke/` |
| `Invalid index` on `[0]` | The resource has `count = 0`. Put `count` on the dependent resource too, or use `try(...)` |
| `count` value depends on resource attributes | `count` was based on a value known only after `apply`. Use a variable (`deploy_*`) |
| Terraform asks for `ssh_public_key` | The value is missing in `terraform.tfvars` |
| Subnet is rejected by Azure | The name differs from `AzureFirewallSubnet` / `AzureBastionSubnet` / `AzureFirewallManagementSubnet`, or the block is smaller than `/26` |
| Peering stays `Initiated` | Only one direction was created |
| `RequestDisallowedByPolicy` | The resource has no `env` tag, or the region is not `polandcentral` |
| Dev cannot reach prod | The NIC of `vm-prod-01` is not in `asg-web`, or the Firewall rule or route table is missing |
| `plan` wants to create everything again | The state is missing, or another resource group is used |
| `destroy` fails on the resource group | Azure created extra resources inside it. Delete them or see `prevent_deletion_if_contains_resources` in the provider settings |
| Unexpected charges | Set `deploy_firewall` and `deploy_bastion` to `false` and apply, or run `terraform destroy` |

---

## What I learned

- Splitting Terraform code by topic and knowing when a module is worth it
- `count`, indexes (`[0]`) and `try()` for optional resources
- Why `count` must depend on a value known at `plan` time
- Variable precedence and why `terraform.tfvars` stays out of Git
- Calculating subnets with `cidrsubnet()`
- `for_each` for repeated resources (peerings, policy assignments)
- Azure Firewall policy, rule collections and default deny
- Peering in both directions and forcing traffic through a firewall with a route table
- NSG rules with an application security group as the destination
- Terraform deletes what is no longer wanted, unlike Bicep incremental mode

---

## Spoke module variables

| Variable | Why it is passed this way |
| -------- | ------------------------- |
| `bastion_subnet_prefix` | The SSH rule must trust only the Bastion subnet. Passing the prefix keeps the rule aligned with the hub address plan; hard-coding it would make the module incorrect if that subnet changes |
| `dev_address_space` | The prod web rule needs to identify traffic coming from dev. Passing the range lets the same module know the source network without embedding environment-specific addresses in its code |
| `allow_dev_web` | The web access rule is optional. A boolean switch makes the intention explicit and lets dev/prod use the same module without creating an unnecessary rule in dev |
| `route_via_firewall` | The route table is created only when a Firewall exists. Otherwise a default route pointing to a missing next hop would black-hole outbound traffic |
| `firewall_private_ip = null` by default | The module can be used before the Firewall is deployed. The root passes the real IP when the Firewall phase is enabled |
| `create_asg` | Only the prod web workload needs the `asg-web` group. A switch avoids creating an empty, unused ASG in dev |
| `deploy_compute` | Network resources can be deployed and tested without paying for VMs. The same switch also controls NIC and ASG association resources that depend on the VM |
| `tags` as `map(string)` | The root defines the common tags once and passes them to both spokes. A map allows the module to accept additional or changed tags without adding a variable for every tag |
| `ssh_public_key` without a default | A VM must not be deployed with an invented or empty SSH key. Terraform should require the operator to provide the intended public key |

The module declares these inputs explicitly because a child module cannot automatically use root variables or read the root `terraform.tfvars`. Every value it needs must be passed through the module call.

## Spoke module outputs

| Output | Why it is exposed |
| ------ | ----------------- |
| `vnet_id` and `vnet_name` | The root needs the VNet ID to create peerings and the name for readable deployment outputs. Without outputs, the root module cannot directly reference resources inside the child module |
| `subnet_id` and `subnet_name` | Other root resources may need the workload subnet, and the name helps identify which subnet was created without opening the Azure Portal |
| `nsg_id` | Exposes the created security boundary for later references or verification from the root module |
| `asg_web_id` | The ASG is optional, so `try(..., null)` returns `null` when `create_asg` is false instead of failing with an invalid index on an empty `count` list |
| `vm_private_ip` | The NIC exists only when compute is enabled. `try(..., null)` lets Terraform evaluate the output safely when no VM/NIC was created |

Outputs are kept in the child module because the resources belong to that module. The root can then consume only the values it needs instead of reaching into the module's internal resource definitions.

---

## GitHub Actions: `validate.yml`

| Choice | Why |
| ------ | --- |
| Run on `pull_request` and `workflow_dispatch` | Every proposed change can be checked before merging, and a manual run is available when needed |
| `contents: read` | Validation only reads the repository. It does not need permission to change source files |
| No path filter | Required checks should still report a result for documentation-only pull requests; otherwise branch protection may wait for a check that never starts |
| `concurrency` with `cancel-in-progress: true` | If a newer commit is pushed to the same PR, the older validation run is no longer useful and can be cancelled |
| Separate `bicep` and `terraform` jobs | Both infrastructure implementations are checked independently. A failure in one does not hide which tool has the problem |
| `terraform fmt -check -recursive` | Checks formatting without rewriting files. CI reports formatting mistakes but does not silently modify the contributor's code |
| `terraform init -backend=false` | Downloads provider/module information needed for validation without connecting to or initializing a remote state backend |
| `terraform validate` | Checks Terraform configuration structure and arguments. It does not deploy resources or prove that Azure will accept every runtime setting |
| Bicep `build` and `build-params` | Compilation catches syntax and parameter-file errors before Azure deployment is attempted |
| `what-if` after Bicep validation | Shows the expected Azure changes in the PR run. The reviewer can inspect the impact before anything is deployed |
| OIDC login instead of a stored client secret | GitHub exchanges a short-lived identity token with Entra ID. A long-lived password or client secret does not need to be stored in GitHub |

The Terraform job is deliberately validation-only. The deployment workflow below deploys the Bicep implementation; it does not run `terraform apply`.

## GitHub Actions: `deploy.yml`

| Choice | Why |
| ------ | --- |
| Trigger on `main` only when `infrastructure/**` or this workflow changes | A deployment is relevant when infrastructure code changes. Ordinary application or documentation changes should not trigger an Azure deployment |
| Keep `workflow_dispatch` | Allows an operator to start the workflow deliberately when an automatic push trigger is not suitable |
| `cancel-in-progress: false` | Cancelling an active infrastructure deployment can leave resources part-way through an operation. A later deployment should wait instead |
| Separate `plan` and `apply` jobs | The `plan` job displays the proposed changes first. The `apply` job runs only after the preview job succeeds |
| `needs: plan` | Prevents deployment from starting if the preview step fails |
| Separate OIDC subjects for branch and environment | The plan job is trusted when it runs from `main`; apply is trusted through the protected `lab` environment. These identities can be given different approval and access rules |
| `environment: lab` on `apply` | GitHub Environment protection rules can require a reviewer before the actual deployment proceeds |
| `timeout-minutes: 60` for apply | Firewall and Bastion provisioning can take several minutes. A short default timeout could stop a valid deployment before Azure finishes |
| `az deployment group what-if` in `plan` | Previews the changes without applying them, giving the operator a chance to inspect the impact |
| `az deployment group create` in `apply` | Performs the actual Bicep deployment only after the preview job has completed successfully |
| Show failed deployment operations on failure | Azure's operation details help identify which resource failed and why, instead of leaving only a generic pipeline error |

This workflow deploys **Bicep**, not Terraform. The Terraform workflow currently checks formatting and configuration validity only. Keeping the two deployment methods separate prevents both tools from trying to manage the same Azure resources and state.

## Bootstrap script: `bootstrap.ps1`

| Choice | Why |
| ------ | --- |
| Require `Owner` and `Repo` | The federated identity must trust the exact GitHub repository. Guessing these values could create a credential that never matches the GitHub token |
| Support `OwnerId` and `RepoId` | New GitHub OIDC subjects can include numeric owner and repository IDs. The script needs the exact subject format or Entra ID rejects the token because the subject does not match character by character |
| `SubjectFormat` supports `Ids` and `Names` | Older repositories may use the name-only subject format. Supporting both avoids configuring the wrong trust format for an existing repository |
| Read missing numeric IDs from the GitHub API | This avoids asking the operator to look up IDs manually. Explicit parameters remain available when API access is unavailable |
| Allow `GITHUB_TOKEN` or authenticated `gh` for private repositories | GitHub may require authentication to read private repository metadata. Without a token, the API request can fail even when the repository details are correct |
| `$ErrorActionPreference = 'Stop'` and `Check` after Azure CLI calls | PowerShell 5.1 does not automatically stop on every failed native `az` command. Checking `$LASTEXITCODE` prevents the script from continuing with empty or incorrect IDs |
| Reuse an existing Entra application and service principal | Running bootstrap again should not create duplicate identities each time. Reusing them makes setup repeatable |
| Create separate federated credentials for PR, `main`, and `lab` | Each workflow context has a different OIDC subject. One broad credential would either fail to match or require unnecessarily broad trust |
| Use OIDC rather than a client secret | GitHub receives a short-lived token from its identity provider. There is no long-lived Azure password to store or rotate in repository secrets |
| Scope role assignments to the lab resource group | The GitHub identity needs rights to manage this project, not the entire subscription. A narrower scope limits the damage if the identity is misused |
| Assign `Contributor` and `Resource Policy Contributor` | The deployment identity needs to create/update resources and manage policy assignments within the project resource group. These roles are scoped to that group |
| Check whether role assignments already exist | Prevents repeated bootstrap runs from creating duplicate assignments |
| Print the values needed for GitHub secrets | The operator can copy the correct client, tenant and subscription IDs into repository settings without exposing a client secret |
| Do not call Bicep or Terraform from this script | Bootstrap prepares the resource group and identity only. Infrastructure deployment stays in the GitHub Actions workflows or is run separately, so setup and deployment remain distinct steps |

`bootstrap.ps1` is therefore a one-time (or repeatable setup) script for Azure/GitHub trust and permissions. It does not deploy the hub, spokes, Firewall, Bastion or VMs.
