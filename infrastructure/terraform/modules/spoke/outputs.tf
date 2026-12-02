output "vnet_id" {
  value       = azurerm_virtual_network.this.id
  description = "The ID of the virtual network."
}

output "vnet_name" {
  value       = azurerm_virtual_network.this.name
  description = "The name of the virtual network."
}

output "subnet_id" {
  value       = azurerm_subnet.this.id
  description = "The ID of the subnet."
}

output "subnet_name" {
  value       = azurerm_subnet.this.name
  description = "The name of the subnet."
}

output "nsg_id" {
  value       = azurerm_network_security_group.this.id
  description = "The ID of the network security group."
}

output "asg_web_id" {
  value       = try(azurerm_application_security_group.asg_web[0].id, null)
  description = "The ID of the web application security group, when created."
}

output "vm_private_ip" {
  value       = try(azurerm_network_interface.this[0].private_ip_address, null)
  description = "The private IP address of the VM, when deployed."
}