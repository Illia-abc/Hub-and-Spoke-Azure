# Built-in policy definitions are resolved by their display names.
# Azure Policy display names are not guaranteed to be unique; if lookup becomes
# ambiguous, replace display_name with the corresponding built-in definition GUID.
data "azurerm_policy_definition" "deny_nic_public_ips" {
  display_name = "Network interfaces should not have public IPs"
}

data "azurerm_policy_definition" "require_env_tag" {
  display_name = "Require a tag on resources"
}

data "azurerm_policy_definition" "allowed_locations" {
  display_name = "Allowed locations"
}

# Verify the built-in parameter names against the live Azure definitions:
# az policy definition show --name 83a86a26-fd1f-447c-b59d-e51f44264114 --query "{displayName:displayName,parameters:parameters}" -o json
# az policy definition show --name 871b6d14-10aa-478d-b590-94f262ecfa99 --query "{displayName:displayName,parameters:parameters}" -o json
# az policy definition show --name e56962a6-4747-49cd-b67b-bf8b01975c4c --query "{displayName:displayName,parameters:parameters}" -o json

locals {
  policy_assignments = {
    "deny-nic-public-ips" = {
      display_name  = "Network interfaces should not have public IPs"
      definition_id = data.azurerm_policy_definition.deny_nic_public_ips.id
      parameters    = null
    }
    "require-env-tag" = {
      display_name  = "Require a tag on resources: env"
      definition_id = data.azurerm_policy_definition.require_env_tag.id
      parameters = jsonencode({
        tagName = {
          value = "env"
        }
      })
    }
    "allowed-locations-poland" = {
      display_name  = "Allowed locations"
      definition_id = data.azurerm_policy_definition.allowed_locations.id
      parameters = jsonencode({
        listOfAllowedLocations = {
          value = ["polandcentral"]
        }
      })
    }
  }
}

resource "azurerm_resource_group_policy_assignment" "this" {
  for_each = { for key, value in local.policy_assignments : key => value if var.deploy_policy }

  name                 = each.key
  display_name         = each.value.display_name
  resource_group_id    = azurerm_resource_group.rg.id
  policy_definition_id = each.value.definition_id
  parameters           = each.value.parameters
}