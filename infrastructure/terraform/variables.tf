variable "subscription_id" {
  description = "The subscription ID for the Azure account."
  type        = string
}

variable "location" {
  description = "The Azure region where resources will be deployed."
  type        = string
}

variable "resource_group_name" {
  description = "Name of the resource group."
  type        = string
}

variable "environment" {
  description = "Environment tag applied to resources."
  type        = string
  default     = "lab"
}

# VM access
variable "admin_username" {
  description = "Admin username for the VMs."
  type        = string
  default     = "azureuser"
}

variable "ssh_public_key" {
  description = "SSH public key (one line) for the VMs."
  type        = string
}

variable "vm_size" {
  description = "Size of the test VMs."
  type        = string
  default     = "Standard_D2alds_v6"
}

# Phase switches
variable "deploy_compute" {
  description = "Deploy test VMs."
  type        = bool
  default     = false
}

variable "deploy_firewall" {
  description = "Deploy Azure Firewall (billed hourly)."
  type        = bool
  default     = false
}

variable "deploy_bastion" {
  description = "Deploy Azure Bastion (billed hourly)."
  type        = bool
  default     = false
}

variable "deploy_policy" {
  description = "Assign Azure Policy."
  type        = bool
  default     = false
}

# Network
variable "hub_address_space" {
  description = "Address space of the hub VNet."
  type        = list(string)
  default     = ["10.0.0.0/22"]
}

variable "dev_address_space" {
  description = "Address space of the dev spoke VNet."
  type        = list(string)
  default     = ["10.1.0.0/16"]
}

variable "prod_address_space" {
  description = "Address space of the prod spoke VNet."
  type        = list(string)
  default     = ["10.2.0.0/16"]
}