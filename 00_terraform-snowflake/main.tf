# Mismos nombres que los scripts 01 y 02 (borrar antes los objetos manuales).
variable "env" { default = "dev" }
variable "project" { default = "insurance" }
variable "project_code" { default = "ins" }

variable "admin_password" {
  type      = string
  sensitive = true
}

locals {
  public_keys = {
    OWNER  = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA21NCABzX/5ltvl4mbShsR+AiQrML3t1tpSS01C26Oog+PAcJ5tG2CVfffvC7wPoTddL9W0dwMKsGr4GeTAkBFqYWfyBbrQPhtZxShW8/nmriQaE/S07xvC4kpFGiAWyjSJBI9l3OfJsq7TYGV+KV6/fPzsdplNkBasaV6/U9Rm1e3ZzqxA+4hC/HRcFrsG30jBj8i2eE2K0nJhgSg1MtSUMpVes9HsLxZOEerTdcBEyrK0XYXQ1+fSAzJl9gOOEHf/ANXgSc3gF1trgJQO1OhgYdFl9B3Tr12fNiji2Ah5QQTdtAWD5J2qtjAdoqzwSagSV30YwgtNk51vegNLScMwIDAQAB"
    LOADER = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAtK9sgBVj7EZAiHsEM6hn/zCqSDQ/kGYdVWmXxjdEDF0+edDTi2dKmzsBjMNJLJimnjL3rSDMsMt9llo0Pl0ZDOGh/zStfMu8RsPyAmyo1ejyXBEFOwitkKSt7Og4k1hszzsa1SODf0Iux7Fj2lENrNUdNUCTIzr0uDZ5YKCfvjxzgC79nAiVtVxGvEKMgF5tRw7oommw6YJxZuSCpxWsxf9DrkHoG9Vn/6B9uoMtSGWyMkjE1Srw6WNawFnuN1aMkS19cXYQrgD+fgMS3E4eEnCvrQc/Kur/PQqS1q6+atP8iZqAcjKT/xxXdmq+6fcgkflrNsqeFWVBAI4PhateawIDAQAB"
  }

  prefix = upper("${var.env}_${var.project_code}")
}

# ---------- Script 01: usuarios ----------
resource "snowflake_user" "admin" {
  provider             = snowflake.useradmin
  name                 = upper("${var.project}_admin")
  default_role         = "SYSADMIN"
  password             = var.admin_password
  must_change_password = "true"
}

resource "snowflake_service_user" "svc" {
  provider     = snowflake.useradmin
  for_each     = toset(["OWNER", "LOADER"])
  name         = "SVC_${local.prefix}_${each.key}"
  default_role   = "${local.prefix}_${each.key}_ROLE"
  rsa_public_key = local.public_keys[each.key]
}

# ---------- Script 01: roles ----------
resource "snowflake_account_role" "owner" {
  provider = snowflake.securityadmin
  name     = "${local.prefix}_OWNER_ROLE"
}

resource "snowflake_account_role" "functional" {
  provider = snowflake.securityadmin
  for_each = toset(["LOADER", "TRANSFORM", "ANALYTICS"])
  name     = "${local.prefix}_${each.key}_ROLE"
}

# Los roles funcionales suben a SYSADMIN
resource "snowflake_grant_account_role" "functional_to_sysadmin" {
  provider         = snowflake.securityadmin
  for_each         = snowflake_account_role.functional
  role_name        = each.value.name
  parent_role_name = "SYSADMIN"
}

# El owner queda como dueno de los roles funcionales
resource "snowflake_grant_ownership" "functional" {
  provider            = snowflake.securityadmin
  for_each            = snowflake_account_role.functional
  account_role_name   = snowflake_account_role.owner.name
  outbound_privileges = "COPY"

  on {
    object_type = "ROLE"
    object_name = each.value.name
  }

  depends_on = [snowflake_grant_account_role.functional_to_sysadmin]
}

resource "snowflake_grant_account_role" "owner_to_sysadmin" {
  provider         = snowflake.securityadmin
  role_name        = snowflake_account_role.owner.name
  parent_role_name = "SYSADMIN"
}

resource "snowflake_grant_account_role" "owner_to_users" {
  provider = snowflake.securityadmin
  for_each = {
    service = snowflake_service_user.svc["OWNER"].name
    admin   = snowflake_user.admin.name
  }
  role_name = snowflake_account_role.owner.name
  user_name = each.value
}

# Permisos de cuenta: solo ACCOUNTADMIN (provider por defecto)
resource "snowflake_grant_privileges_to_account_role" "owner" {
  account_role_name = snowflake_account_role.owner.name
  privileges        = ["CREATE WAREHOUSE", "CREATE DATABASE", "CREATE ROLE"]
  on_account        = true
}

# ---------- Script 02: resource monitor ----------
resource "snowflake_resource_monitor" "monitor" {
  name            = upper("${var.project_code}_resource_monitor")
  credit_quota    = 5
  frequency       = "MONTHLY"
  start_timestamp = "IMMEDIATELY"
  notify_triggers = [80]
  suspend_trigger = 100
}

resource "snowflake_execute" "attach_monitor" {
  execute = "ALTER ACCOUNT SET RESOURCE_MONITOR = ${snowflake_resource_monitor.monitor.name}"
  revert  = "ALTER ACCOUNT UNSET RESOURCE_MONITOR"
}

resource "snowflake_grant_account_role" "admin_accountadmin" {
  role_name = "ACCOUNTADMIN"
  user_name = snowflake_user.admin.name
}
