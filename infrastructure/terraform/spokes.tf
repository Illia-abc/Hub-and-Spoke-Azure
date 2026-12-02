module "spoke_dev" {
  source = "./modules/spoke"

  name                = "dev"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  tags                = local.tags

  address_space         = var.dev_address_space
  subnet_name           = "snet-dev-workload"
  subnet_prefix         = cidrsubnet(var.dev_address_space[0], 8, 1) # 10.1.1.0/24
  bastion_subnet_prefix = local.bastion_subnet_prefix
  dev_address_space     = var.dev_address_space

  route_via_firewall  = var.deploy_firewall
  firewall_private_ip = local.firewall_private_ip

  deploy_compute = var.deploy_compute
  vm_name        = "vm-dev-01"
  vm_size        = var.vm_size
  admin_username = var.admin_username
  ssh_public_key = var.ssh_public_key
  create_asg     = false
  allow_dev_web  = false
}

module "spoke_prod" {
  source = "./modules/spoke"

  name                = "prod"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  tags                = local.tags

  address_space         = var.prod_address_space
  subnet_name           = "snet-prod-web"
  subnet_prefix         = cidrsubnet(var.prod_address_space[0], 8, 1) # 10.2.1.0/24
  bastion_subnet_prefix = local.bastion_subnet_prefix
  dev_address_space     = var.dev_address_space

  route_via_firewall  = var.deploy_firewall
  firewall_private_ip = local.firewall_private_ip

  deploy_compute = var.deploy_compute
  vm_name        = "vm-prod-01"
  vm_size        = var.vm_size
  admin_username = var.admin_username
  ssh_public_key = var.ssh_public_key
  create_asg     = true
  allow_dev_web  = true
}