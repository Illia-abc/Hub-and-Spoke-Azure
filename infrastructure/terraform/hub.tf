locals {
  # Hub address space /22 split into /26 subnets:
  # 0 -> 10.0.0.0/26 (Firewall)
  # 1 -> 10.0.0.64/26 (Bastion)
  # 2 -> 10.0.0.128/26 (Firewall management)
  firewall_subnet_prefix            = cidrsubnet(var.hub_address_space[0], 4, 0)
  bastion_subnet_prefix             = cidrsubnet(var.hub_address_space[0], 4, 1)
  firewall_management_subnet_prefix = cidrsubnet(var.hub_address_space[0], 4, 2)
}

resource "azurerm_virtual_network" "hub" {
  name                = "vnet-hub"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  address_space       = var.hub_address_space
  tags                = local.tags
}

resource "azurerm_subnet" "firewall" {
  name                 = "AzureFirewallSubnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [local.firewall_subnet_prefix]
}

resource "azurerm_subnet" "bastion" {
  name                 = "AzureBastionSubnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [local.bastion_subnet_prefix]
}

resource "azurerm_subnet" "firewall_management" {
  name                 = "AzureFirewallManagementSubnet"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [local.firewall_management_subnet_prefix]
}