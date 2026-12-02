locals {
  tags = {
    project    = "hub-spoke"
    owner      = "illia"
    env        = var.environment
    deployment = "terraform"
    purpose    = "Pet-Project"
  }
}

resource "azurerm_resource_group" "rg" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}