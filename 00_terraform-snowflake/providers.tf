locals {
  org     = "KOEKYAU"
  account = "ES78919"
  user    = "DANNIELARAMIREZCA@GMAIL.COM"
  key     = file("D:/SECRETS/SECRETS_INSURANCE/account_admin_key.p8")
}

provider "snowflake" {
  organization_name = local.org
  account_name      = local.account
  user              = local.user
  role              = "ACCOUNTADMIN"
  authenticator     = "SNOWFLAKE_JWT"
  private_key       = local.key
}

provider "snowflake" {
  alias             = "useradmin"
  organization_name = local.org
  account_name      = local.account
  user              = local.user
  role              = "USERADMIN"
  authenticator     = "SNOWFLAKE_JWT"
  private_key       = local.key
}

provider "snowflake" {
  alias             = "securityadmin"
  organization_name = local.org
  account_name      = local.account
  user              = local.user
  role              = "SECURITYADMIN"
  authenticator     = "SNOWFLAKE_JWT"
  private_key       = local.key
}

# Solo para probar la conexión
data "snowflake_warehouses" "prueba" {}

output "total_warehouses" {
  value = length(data.snowflake_warehouses.prueba.warehouses)
}