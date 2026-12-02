variable "name" {
  description = "Spoke name (dev or prod)."
  type        = string
}

variable "location" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "address_space" {
  description = "Address space of the spoke VNet."
  type        = list(string)
}

variable "subnet_name" {
  type = string
}

variable "subnet_prefix" {
  type = string
}

variable "bastion_subnet_prefix" {
  description = "Address prefix of AzureBastionSubnet."
  type        = string
}

variable "dev_address_space" {
  description = "Dev VNet address space used as the source for the prod web rule."
  type        = list(string)
}

variable "allow_dev_web" {
  description = "Allow HTTP/HTTPS from the dev VNet to the web ASG."
  type        = bool
  default     = false
}

variable "route_via_firewall" {
  description = "Create the default route to the firewall."
  type        = bool
  default     = false
}

variable "firewall_private_ip" {
  description = "Private IP of the firewall (next hop)."
  type        = string
  default     = null
}

variable "create_asg" {
  description = "Create the application security group asg-web."
  type        = bool
  default     = false
}

variable "deploy_compute" {
  type    = bool
  default = false
}

variable "vm_name" {
  type = string
}

variable "vm_size" {
  type = string
}

variable "admin_username" {
  type = string
}

variable "ssh_public_key" {
  type = string
}