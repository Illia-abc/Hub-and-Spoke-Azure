resource "azurerm_public_ip" "firewall" {
  count               = var.deploy_firewall ? 1 : 0
  name                = "pip-afw-hub"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_public_ip" "firewall_management" {
  count               = var.deploy_firewall ? 1 : 0
  name                = "pip-afw-mgmt"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_firewall_policy" "hub" {
  count               = var.deploy_firewall ? 1 : 0
  name                = "afwp-hub"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "Basic"
  tags                = local.tags
}

resource "azurerm_firewall_policy_rule_collection_group" "network" {
  count              = var.deploy_firewall ? 1 : 0
  name               = "DefaultNetworkRuleCollectionGroup"
  firewall_policy_id = azurerm_firewall_policy.hub[0].id
  priority           = 200

  network_rule_collection {
    name     = "net-rules"
    priority = 100
    action   = "Allow"

    rule {
      name                  = "dev-to-prod-web"
      protocols             = ["TCP"]
      source_addresses      = var.dev_address_space
      destination_addresses = var.prod_address_space
      destination_ports     = ["80", "443"]
    }
  }
}

resource "azurerm_firewall_policy_rule_collection_group" "application" {
  count              = var.deploy_firewall ? 1 : 0
  name               = "DefaultApplicationRuleCollectionGroup"
  firewall_policy_id = azurerm_firewall_policy.hub[0].id
  priority           = 300

  application_rule_collection {
    name     = "app-rules"
    priority = 200
    action   = "Allow"

    rule {
      name = "ubuntu-updates"

      protocols {
        type = "Http"
        port = 80
      }

      protocols {
        type = "Https"
        port = 443
      }

      source_addresses  = concat(var.dev_address_space, var.prod_address_space)
      destination_fqdns = ["azure.archive.ubuntu.com"]
    }
  }

  depends_on = [azurerm_firewall_policy_rule_collection_group.network]
}

resource "azurerm_firewall" "hub" {
  count               = var.deploy_firewall ? 1 : 0
  name                = "afw-hub"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku_name            = "AZFW_VNet"
  sku_tier            = "Basic"
  firewall_policy_id  = azurerm_firewall_policy.hub[0].id
  tags                = local.tags

  ip_configuration {
    name                 = "ipconfig-fw"
    subnet_id            = azurerm_subnet.firewall.id
    public_ip_address_id = azurerm_public_ip.firewall[0].id
  }

  management_ip_configuration {
    name                 = "ipconfig-mgmt"
    subnet_id            = azurerm_subnet.firewall_management.id
    public_ip_address_id = azurerm_public_ip.firewall_management[0].id
  }

  depends_on = [azurerm_firewall_policy_rule_collection_group.application]
}

resource "azurerm_monitor_diagnostic_setting" "firewall" {
  count                          = var.deploy_firewall ? 1 : 0
  name                           = "diag-afw-to-law"
  target_resource_id             = azurerm_firewall.hub[0].id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.main.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category_group = "allLogs"
  }
}

locals {
  # null when the firewall is disabled; in this case, spokes do not create default routes
  firewall_private_ip = try(azurerm_firewall.hub[0].ip_configuration[0].private_ip_address, null)
}