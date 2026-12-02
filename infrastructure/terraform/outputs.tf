
output "resource_group_name" {
  value = azurerm_resource_group.rg.name
}

output "hub_vnet_name" {
  value = azurerm_virtual_network.hub.name
}

output "spoke_vnet_names" {
  value = {
    dev  = module.spoke_dev.vnet_name
    prod = module.spoke_prod.vnet_name
  }
}

output "firewall_private_ip" {
  value = local.firewall_private_ip
}

output "vm_private_ips" {
  value = {
    dev  = module.spoke_dev.vm_private_ip
    prod = module.spoke_prod.vm_private_ip
  }
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.main.id
}
