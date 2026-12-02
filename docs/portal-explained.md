# Azure Portal: why it is done this way

Explanations for the steps in the [main README](../README.md#deployment-using-azure-portal). Each section matches a step there.

---

## Why a hub-and-spoke network

Without a hub, each environment would need its own Azure Firewall and its own Azure Bastion. That means paying for two hourly-billed services, maintaining two sets of rules that tend to drift apart, and reading logs in two places. Connecting dev and prod directly with peering would be even worse, because the environments could reach each other with no inspection at all.

With a hub, dev and prod are peered only to `vnet-hub` and never to each other. VNet peering is not transitive, so the spokes cannot see one another directly. Route tables on the spoke subnets send `0.0.0.0/0` to the private IP of the Azure Firewall in the hub, so any traffic between environments, and any traffic to the internet, passes through a single control point. The firewall policy then decides what is allowed (for example, dev to prod on ports 80 and 443, and Ubuntu updates by FQDN) and denies everything else by default. Every decision is written to one Log Analytics workspace, so a single KQL query shows what was allowed or blocked and why.

The hub also hosts Azure Bastion, which gives browser-based SSH access to the VMs in both spokes. The VMs have no public IPs and no inbound SSH port is exposed to the internet.

The design also scales: adding a new environment means creating a new spoke VNet, peering it to the hub and attaching a route table. The firewall, Bastion and logging are already in place. This is the same pattern used by Azure Landing Zones in production environments.

---

## Hub virtual network

The hub is the shared core of the architecture. It hosts the services that every environment needs, so they exist once instead of being duplicated in each spoke.

| Choice | Why |
| ------ | --- |
| Hub is small (`10.0.0.0/22`) | It contains only service subnets (`AzureFirewallSubnet`, `AzureBastionSubnet`, `AzureFirewallManagementSubnet`) and no workloads |
| Firewall, Bastion and DDoS protection **disabled** on the Security tab | They are created separately later, so each paid service can be added and removed on its own |
| Exact subnet names | Azure requires the names `AzureFirewallSubnet`, `AzureBastionSubnet` and `AzureFirewallManagementSubnet`. Other names are rejected |
| Subnet size `/26` | It is the minimum size Azure allows for the Firewall and Bastion subnets |

---

## Address plan and subnet sizes

| Network | Range | Why |
| ------- | ----- | --- |
| `vnet-hub` | `10.0.0.0/22` | Only shared services, so 1,024 addresses are enough |
| `vnet-dev` | `10.1.0.0/16` | The spoke grows with the workloads, a large range avoids resizing later |
| `vnet-prod` | `10.2.0.0/16` | Same as dev |

- All ranges come from the private `10.0.0.0/8` block. The second octet identifies the network (`10.0` hub, `10.1` dev, `10.2` prod), so the environment of any address is obvious at a glance.
- In a real company the spokes would usually be smaller to save address space, but for a lab simplicity matters more.
- **The ranges must not overlap.** Overlapping ranges break peering and cannot be fixed easily in a working network.

### Why `/26` subnets in the hub

Which octet changes depends on the subnet size, not on a personal choice. Azure suggests `/24` by default, which is 256 addresses, so each new subnet moves the third octet (`10.0.0.0`, `10.0.1.0`, `10.0.2.0`). We use `/26`, which is 64 addresses, so the subnets step through the fourth octet (`10.0.0.0`, `10.0.0.64`, `10.0.0.128`). `/26` is the minimum size Azure allows for `AzureFirewallSubnet` and `AzureBastionSubnet`, and a `/24` would waste 256 addresses on a service subnet that needs far fewer.

In the spoke VNets the workload subnets are `/24` (`10.1.1.0/24`, `10.2.1.0/24`), because that is where the VMs live.

### Why the Firewall private IP is `10.0.0.4`

Azure reserves the first four addresses of every subnet (`.0` to `.3`). The first usable address of `AzureFirewallSubnet` (`10.0.0.0/26`) is therefore `10.0.0.4`, and the Firewall takes it.

---

## Private subnets

The setting **Private subnet (no default outbound access)** is enabled on the spoke subnets.

Without it, a VM without a public IP can still reach the internet through an implicit outbound address that Azure assigns. That path bypasses the Firewall: no rules, no logs. With the setting enabled, the implicit path is removed, so the VM reaches the internet only through the route table and the Firewall.

---

## VNet peering

Peering connects the hub with each spoke. There is **no** peering between `vnet-dev` and `vnet-prod`.

| Choice | Why |
| ------ | --- |
| Peering is created in both directions (`hub-to-dev` and `dev-to-hub`) | One direction alone leaves the status `Initiated`. Both sides must exist to get `Connected` |
| Four peerings in total | Hub to dev, dev to hub, hub to prod, prod to hub |
| No dev to prod peering | Peering is not transitive, so the environments can reach each other only through the hub, and so only through the Firewall |
| **Allow forwarded traffic** is `Enabled` | A spoke must accept packets that the Firewall forwards from somewhere else, for example from the other spoke |
| Gateway settings are `Disabled` | There is no VPN or ExpressRoute gateway in this lab |

---

## Application security group

An Application Security Group (ASG) is a label for a group of virtual machines that can be used in NSG rules instead of IP addresses. On its own it does nothing and costs nothing: it is just the name of a role, for example "web servers".

Without an ASG, a rule in `nsg-prod` would have to be written for specific addresses, such as "allow traffic to `10.2.1.4` and `10.2.1.5`", and edited every time a new server appears or an IP changes. With an ASG, the rule reads "allow traffic to `asg-web`", and a new VM simply gets the label and immediately falls under the rule, with no changes to the NSG itself.

In this project we create `asg-web`, attach the network interface of `vm-prod-01` to it, and then use it as the destination of the `allow-dev-web` rule. The rules describe the role of a server rather than its address, which is cleaner, scales better and matches the modern approach to micro-segmentation.

**When to use ASGs:** when a network contains several VMs with the same role that share the same access rules. Typical examples are `asg-web` (ports 80 and 443), `asg-db` (port 1433 or 5432, accessible only from `asg-web`) and `asg-app`. If there are only one or two VMs with distinct roles, ASGs are unnecessary and a rule based on an IP address or subnet is enough. In this lab they are used mainly for demonstration: the rule is tied to a role, not an address.

**Limitation:** an ASG works only within a single VNet. That is why the source of the `allow-dev-web` rule is the dev range `10.1.0.0/16`, while `asg-web` is used as the destination in prod.

**Membership is set on the network interface (NIC)** of the VM. This is why the ASG is attached in the VM's network settings in Step 7. Without it the group is empty and dev cannot reach prod, even though everything else is configured.

---

## Network security groups

An NSG is a virtual firewall for a subnet: a list of allow and deny rules, evaluated from the lowest priority number to the highest. The first match wins.

| Choice | Why |
| ------ | --- |
| One NSG per spoke (`nsg-dev`, `nsg-prod`) | Every spoke is its own security zone |
| NSG is attached to the **subnet**, not to the VM | Every VM in the subnet is protected without configuring each one. One place to manage rules is easier to audit |
| An empty NSG filters nothing until it is associated with a subnet | Until the **Subnets → Associate** step the rules exist but are not enforced |
| Rule `deny-all-inbound` at priority `4000` | It sits before the default `AllowVnetInBound` rule (`65000`), so it overrides it and blocks traffic coming from the peered networks as well |
| `allow-bastion-ssh` only from `10.0.0.64/26` | SSH is accepted only from `AzureBastionSubnet`, so the only way to administer a VM is through Bastion |
| `allow-dev-web` only in `nsg-prod` | Prod accepts web traffic (80, 443) from the dev range, and only to servers labeled `asg-web` |

Result: a default-deny policy with explicit exceptions. Dev accepts nothing from prod, and prod accepts only web traffic from dev plus SSH from Bastion.

### Default rules every NSG has

| Direction | Priority | Rule | Effect |
| --------- | -------- | ---- | ------ |
| Inbound | 65000 | `AllowVnetInBound` | allow traffic from the `VirtualNetwork` tag (own VNet and peered VNets) |
| Inbound | 65001 | `AllowAzureLoadBalancerInBound` | allow health probes |
| Inbound | 65500 | `DenyAllInBound` | deny everything else |
| Outbound | 65000 | `AllowVnetOutBound` | allow traffic to the `VirtualNetwork` tag |
| Outbound | 65001 | `AllowInternetOutBound` | allow traffic to the internet |
| Outbound | 65500 | `DenyAllOutBound` | deny everything else |

The default `AllowVnetInBound` would let in traffic from the peered hub. That is exactly why the custom `deny-all-inbound` rule at `4000` is added.

### NSG and Firewall: who decides what

| Layer | What it decides |
| ----- | --------------- |
| Route table + Firewall | Which flows between the spokes and to the internet are allowed |
| NSG | What may enter the subnet. A second layer, which limits the damage if a Firewall rule is configured incorrectly |

---

## Virtual machines

| Choice | Why |
| ------ | --- |
| Ubuntu Server 24.04 LTS | Free, lightweight and managed over SSH |
| `Standard_B2ats_v2` | A small B-series size keeps the cost to a few cents per hour |
| SSH key (Ed25519) instead of a password | A key cannot be guessed or brute-forced like a password, and the private key stays on my computer |
| `Public inbound ports: None` | It stops Azure from creating a rule that exposes SSH to the internet. The only way to reach the VM is Azure Bastion |
| `Public IP: None` | With no public IP the VM is invisible from the internet |
| `NIC network security group: None` | The subnet NSG already protects every VM in the subnet |
| VMs in the spoke subnets | The VM gets a private address from `10.1.1.0/24` or `10.2.1.0/24` and falls under `nsg-dev` or `nsg-prod` |
| Prod VM added to `asg-web` | This single step makes the `allow-dev-web` rule apply to the VM |
| One prod VM | A second one would better demonstrate the ASG, but the subscription has VM quota limits in the region |

**Auto-shutdown** is recommended for lab VMs to avoid paying for forgotten machines. In this project it is not available in `Poland Central` (the Portal shows "The selected region does not support auto-shutdown"). The VMs are stopped manually after testing. Only the status **Stopped (deallocated)** stops compute billing. A plain "Stopped" inside the guest does not.

---

## Log Analytics workspace

A workspace is storage for logs. The pricing tier is Pay-as-you-go, so the cost depends only on how much data is sent to it, and an empty workspace costs nothing. The workspace collects nothing on its own: it starts receiving data only after diagnostic settings are enabled on the Firewall (Step 13). It is created before the Firewall so that the logs have a destination from the first minute.

---

## Azure Firewall

The Firewall is deployed into the hub. It gets a private address from `AzureFirewallSubnet` and a public IP for outbound internet traffic. The rules do not live on the firewall itself but in the firewall policy `afwp-hub`.

| Choice | Why |
| ------ | --- |
| SKU `Basic` | Enough for this project, because it uses network and application rules |
| Policy is a separate resource | It can be reused or changed separately from the Firewall |
| Public IP `pip-afw-hub` | The VMs are private, so the Firewall needs its own public address to reach the internet |
| Management public IP `pip-afw-mgmt` | Mandatory for the Basic SKU |
| Management subnet `AzureFirewallManagementSubnet` | Mandatory for the Basic SKU |

### Firewall policy

A policy is a collection of rules (network, application and DNAT) together with settings such as Threat Intelligence and DNS. The firewall itself makes no decisions. It only executes the instructions defined in the policy.

- The policy is a standalone resource, so it can be attached to several firewalls and supports inheritance, for example a company-wide baseline with regional rules on top.
- The legacy approach, where rules were embedded in the firewall ("classic rules"), is obsolete.
- Without a policy no rules exist, so the "default deny" stance applies and nothing passes, for example from dev to prod.
- The policy tier must match the firewall SKU: a `Basic` policy requires a `Basic` firewall.
- If the firewall is deleted, the policy stays intact, so the rules do not need to be recreated.

### Public IP

A public IP is required because the VMs are private, and `10.x` addresses are not routable on the internet. When a VM runs `apt update`, the Firewall applies SNAT: it replaces the source address (`10.1.1.4`) with its own public address. The response returns to this public address, and the Firewall forwards it back to the VM. Without this address the `ubuntu-updates` rule would not work.

- Requirements: Standard SKU and Static assignment (a dynamic address would change after a restart).
- The zones of the address must match the zones of the Firewall. A mismatch gives the error "Public IP zones must match the firewall zones".
- This is not a security hole: without a DNAT rule, inbound traffic to this address is blocked.

### Management public IP

It is required only for the Basic SKU. Microsoft uses it to manage the firewall itself: updates and health monitoring. It is attached to the second (management) IP configuration of the firewall, not to a VM or a spoke.

The firewall runs inside the VNet with two network interfaces: the data NIC in `AzureFirewallSubnet` (`10.0.0.4`, with the main public IP) and the management NIC in `AzureFirewallManagementSubnet` (minimum `/26`, with the management public IP). Every NIC needs a private address from some subnet, which is why the management NIC needs its own subnet.

The subnet is separate so that the management channel has its own route table. If the data subnet were given a `0.0.0.0/0` route towards on-premises (forced tunneling), management traffic to Azure would follow it and break. In the dedicated subnet, which has no route table attached, management traffic goes straight to the internet. Our route tables (`0.0.0.0/0` → `10.0.0.4`) are attached to the spoke subnets only, so they have nothing to do with this.

None of this applies in the lab (there is no VPN or ExpressRoute, and no forced tunneling), but the separate subnet is a requirement of the Basic tier. Firewall rules do not apply to this IP, user traffic does not pass through it, and it cannot be configured. In the Standard SKU it is optional (needed only for forced tunneling), in the Basic SKU it is always mandatory.

---

## Firewall rules

The rules are grouped into collections, collections are grouped into collection groups, and every level has a priority. A lower number is checked first.

| Rule | What it does | Why |
| ---- | ------------ | --- |
| `net-rules` / `dev-to-prod-web` (network) | Allows TCP 80 and 443 from `10.1.0.0/16` to `10.2.0.0/16` | The only flow allowed between the environments. Everything else between them (other ports, ICMP, traffic from prod to dev) stays blocked |
| `app-rules` / `ubuntu-updates` (application) | Allows HTTP and HTTPS from both spokes to `azure.archive.ubuntu.com` | VMs can download updates and packages (`apt install nginx`), but only from the Ubuntu mirror used by the default Ubuntu images on Azure |

- The Ubuntu destination is identified by its **domain name** (FQDN) instead of an IP address, so the rule keeps working when the mirror's IP addresses change.
- Any other website is not allowed. A request to it is dropped and logged.
- Everything that matches no rule is **denied by default**, so no extra deny rule is needed.
- Network rules are evaluated before application rules.

---

## Route tables

### The problem

Every subnet already has automatic system routes: its own virtual network stays local, a peered network goes through the peering, and everything else (`0.0.0.0/0`) goes straight to the internet. Azure follows these routes by itself, and nothing sends the traffic to the Firewall. A Firewall does not intercept traffic on its own, it only inspects what reaches it. The route table changes that default.

### What the settings mean

| Setting | Why |
| ------- | --- |
| `Propagate gateway routes: No` | Routes learned from a VPN or ExpressRoute gateway cannot override the custom `0.0.0.0/0` route to the Firewall. There is no gateway in this lab, but the setting keeps the design safe if one is added later |
| `0.0.0.0/0` | "Any destination" (zero fixed bits, so every address matches). Azure always picks the **most specific** matching route, so this route only catches what no other route claims |
| `10.0.0.4` | The private IP of the Firewall: the first usable address of `AzureFirewallSubnet`. Check it in **Firewall → Overview**, because it may change if the Firewall is recreated |
| `Virtual appliance` | "Send the packet to the machine at this address, and it decides what to do" |

Other next hop types do not fit: `Internet` is exactly the bypass this route removes, `None` drops the traffic, `Virtual network` is the default local behavior, and `Virtual network gateway` leads to a VPN or ExpressRoute.

### Why local traffic is not affected

Traffic to the own VNet (`10.1.0.0/16`) and to the hub (`10.0.0.0/22`) is more specific than `0.0.0.0/0`, so it stays direct. That is why Bastion SSH into the hub does not go through the Firewall.

### How dev reaches prod

The system routes of `vnet-dev` contain no route to `10.2.0.0/16`, because dev and prod are not peered. A packet to prod therefore matches only the default `0.0.0.0/0 → Internet`. The custom route has the same prefix and wins over the system one (user-defined routes have priority), so the packet goes to the Firewall instead. The subnet does not tell internal and external addresses apart, it only matches the destination against its route table. The Firewall knows where to send it: the hub is peered with both spokes, so `10.2.0.0/16` is reachable through the peering to `vnet-prod`.

```text
vm-dev-01 → rt-dev (0.0.0.0/0) → Firewall 10.0.0.4 → network rule (TCP 80/443)
          → peering hub → prod → vm-prod-01
```

### Without this route

The packet to prod would follow `0.0.0.0/0 → Internet`. A private `10.2.x.x` address is not routable on the internet, so the packet would be lost and dev to prod would not work at all. Internet access would either not exist or would bypass the Firewall, with no rules, no SNAT through the Firewall public IP and no logs. The Firewall would exist, but no Firewall rule would ever be applied.

### Why both tables

The reply from prod to dev must also pass through the Firewall. Without `rt-prod` the reply would take the system route, bypass the Firewall and be lost, because the Firewall tracks the state of each connection. This is called **asymmetric routing** and is a typical cause of timeouts.

---

## Azure Bastion

Azure Bastion is a managed jump service that lets you open an SSH session to a VM from the browser, while the VM stays fully private (no public IP, port 22 closed to the internet).

1. You sign in to the Azure Portal, open the VM and choose **Connect → Bastion** with the private key (`.pem`). The session runs in the browser over HTTPS (port 443) to the Bastion public IP.
2. Bastion checks that your Azure account is allowed to access this VM.
3. Bastion opens the SSH connection **from inside the network** to the private IP of the VM on port 22 and relays the session to your browser.

| Choice | Why |
| ------ | --- |
| One Bastion in the hub | It serves both spokes, because the hub is peered with both and the **Basic** tier supports peered networks |
| NSG allows port 22 only from `10.0.0.64/26` | Nobody else, including the internet and other VMs, can reach SSH |
| SSH does not pass through the Firewall | The route to the hub is more specific than the `0.0.0.0/0` route to the Firewall |
| Delete it after testing | Bastion is billed per hour |

Without Bastion there would be only two options, both worse: a public IP with port 22 open to the internet (constantly scanned by bots, and inbound traffic would bypass the Firewall), or no remote access at all.

---

## Diagnostic settings

Azure Firewall does not store its own logs, so a diagnostic setting streams them to the workspace `law-hubspoke`.

- The selected categories (network rule, application rule and DNS logs) record every connection that the Firewall allows or denies. This makes it possible to prove that the rules work and to troubleshoot blocked traffic with KQL queries.
- The destination table type **Resource specific** stores each log category in its own table with structured columns (`AZFWNetworkRule`, `AZFWApplicationRule`). That is easier to query than the single `AzureDiagnostics` table.
- Logs appear a few minutes after the Firewall processes traffic, so the tables stay empty until a workload generates some.

---

## Azure Policy

Three assignments are scoped to the resource group `rg-hubspoke-lab`, so they affect only this lab.

| Assignment | What it prevents |
| ---------- | ---------------- |
| `deny-nic-public-ips` | A public IP on a network interface. It backs up the rule "VMs have no public IPs" |
| `require-env-tag` | Creating a resource without the tag `env` |
| `allowed-locations-poland` | Creating resources outside Poland Central |

The effect is `Deny`: a non-compliant resource is rejected when the deployment is validated, so it is never created. The rules for tags, regions and public IPs are enforced by Azure itself, not by convention.

---

## Budget alert

A budget does not stop spending. It sends an email when the actual cost reaches 50, 80 and 100 percent of the amount, so an unexpected charge (a forgotten Firewall, an unattached public IP) is noticed before the end of the month. The Firewall, Bastion and Standard public IPs are the main costs of this lab.

---

## Verification tests

| # | What the test proves | Why it behaves this way |
| - | -------------------- | ----------------------- |
| 1 | All four peerings are `Connected` | Both directions of each peering exist |
| 2 | Traffic goes through the Firewall | Effective routes show what the network really uses after Azure combines the system routes and the custom route table. The route `0.0.0.0/0 → Virtual appliance → 10.0.0.4` with the source `User` proves that `rt-dev` is applied |
| 3 | Dev to prod over HTTP works | The packet goes from the dev subnet to the Firewall (route table), matches the network rule `dev-to-prod-web` (ports 80 and 443) and is forwarded to prod over the hub-to-prod peering |
| 4 | ICMP and port 8080 are blocked | They are not in any rule, so the Firewall drops the packets (deny by default). `curl` exit code `28` is a timeout |
| 5 | `apt update` works | The VM has no public IP, so the request goes through the Firewall, where the application rule `ubuntu-updates` allows the Ubuntu mirror |
| 6 | Other websites are blocked | The Firewall inspects the requested domain name and terminates connections to every domain that is not in the application rule. `curl` exit code `35` is a TLS connection reset, `28` is a timeout |
| 7 | Logs confirm the tests | The diagnostic setting streams every decision to the workspace, so each test can be confirmed in the logs, not only in the terminal |
| 8 | Policy rejects a resource without the `env` tag | The policy is evaluated when the deployment is validated, so the non-compliant resource is never created |

---

## Clean up

| Choice | Why |
| ------ | --- |
| Delete the Firewall and Bastion first | They are billed per hour for as long as they exist |
| Delete the public IPs too | They are separate resources and are not removed with the Firewall or Bastion. A Standard public IP is billed even when nothing uses it |
| Stop VMs until **Stopped (deallocated)** | Only then compute is not billed |
| Keep the policy `afwp-hub` | It holds the rules, costs nothing and can be attached to a new Firewall later |
| Spoke VMs lose connectivity after the Firewall is deleted | Route tables still point to `10.0.0.4`, which no longer exists. This is expected |
| Delete the resource group to remove everything | It removes all resources inside, including public IPs and policy assignments scoped to the group |

---

## Portal vs Bicep vs Terraform

| Aspect | Portal | Bicep | Terraform |
| ------ | ------ | ----- | --------- |
| First deployment | Fastest, nothing to learn | Template has to be written | Configuration has to be written |
| Repeatability | Manual clicks every time | One command | One command |
| Risk of human error | Higher (typos, forgotten tags) | Lower, values are in files | Lower, values are in files |
| Version control | Only screenshots and README | Template stored in Git | Configuration stored in Git |
| Preview of changes | None | `what-if` | `terraform plan` |
| Phases (Firewall, Bastion) | Created by hand | Switches in `main.bicepparam` | Variables `deploy_*` |
| Removing a resource | Delete it by hand | Incremental mode never deletes | Switch to `false` and `apply` deletes it |
| State | Azure itself | Azure itself | `terraform.tfstate` file |
| Works with | Azure | Azure only | Many clouds |

---

## Troubleshooting

| Problem | Solution |
| ------- | -------- |
| "The selected region does not support auto-shutdown" | Not available in `Poland Central`. Stop the VMs manually (**Stopped (deallocated)**) |
| VM creation fails with a quota error | The subscription has VM quota limits in the region. Use a smaller number of VMs or another size |
| "Public IP zones must match the firewall zones" | Select the same zones for the public IP and the Firewall |
| Dev cannot reach prod | The NIC of `vm-prod-01` is not in `asg-web` (the group is empty), or the NSG is not associated with the subnet |
| Dev to prod times out although the rules are correct | A route table is missing. The reply must also pass the Firewall (asymmetric routing), so both `rt-dev` and `rt-prod` are needed |
| Spoke VMs have no internet | The Firewall was deleted but the route tables still point to `10.0.0.4`, or the Firewall private IP changed after it was recreated |
| Peering status is `Initiated` | Only one direction of the peering was created |
| `apt update` fails | The application rule is missing or the source range does not include the VM |
| Firewall tables in Log Analytics are empty | Wait 5 to 10 minutes after generating traffic and check the diagnostic setting |
| `RequestDisallowedByPolicy` | A policy assignment blocks the resource. Read the policy name in the error: add the `env` tag, use `Poland Central`, or remove the public IP from the NIC |
| Unexpected charges | Delete the Firewall, Bastion and **public IPs** (they are billed even when unused) and check **Cost analysis** |

---

## What I learned

- Designing a hub-and-spoke network with non-overlapping address ranges
- Why VNet peering is not transitive and how that isolates dev from prod
- Forcing traffic through Azure Firewall with route tables and a user-defined route
- Writing Firewall policy rules: network and application rules, default deny
- Using NSGs and ASGs as a second layer of defense
- Reading Firewall logs with KQL to prove the result
- Enforcing governance with Azure Policy and tracking cost with budgets
