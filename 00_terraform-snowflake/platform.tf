# Scripts 03 a 09. Agregar este archivo DESPUES de aplicar main.tf (scripts 01 y 02).

# Mismo usuario, activando el rol owner (lo hereda via SYSADMIN)
provider "snowflake" {
  alias             = "owner"
  organization_name = local.org
  account_name      = local.account
  user              = local.user
  role              = "${local.prefix}_OWNER_ROLE"
  authenticator     = "SNOWFLAKE_JWT"
  private_key       = local.key
}

locals {
  db_name = upper("${var.env}_${var.project}_db")
  is_dev  = var.env != "pro"
  loader    = snowflake_account_role.functional["LOADER"].name
  transform = snowflake_account_role.functional["TRANSFORM"].name
  analytics = snowflake_account_role.functional["ANALYTICS"].name
  all_roles = toset(["LOADER", "TRANSFORM", "ANALYTICS"])
}

# ---------- 03: integracion S3 (solo pro, ACCOUNTADMIN) ----------
resource "snowflake_storage_integration_aws" "s3" {
  count                     = local.is_dev ? 0 : 1
  name                      = "${local.prefix}_S3_STORAGE_INTEGRATION"
  enabled                   = true
  storage_provider          = "S3"
  storage_aws_role_arn      = "arn:aws:iam::503461439732:role/snowflake-insurance-stage-role"
  storage_allowed_locations = ["s3://insurance-db-stage-s3/"]
}

resource "snowflake_grant_privileges_to_account_role" "integration" {
  count             = local.is_dev ? 0 : 1
  account_role_name = snowflake_account_role.owner.name
  privileges        = ["USAGE"]
  on_account_object {
    object_type = "INTEGRATION"
    object_name = snowflake_storage_integration_aws.s3[0].name
  }
}

# ---------- 04: warehouse, base de datos y esquemas (owner) ----------
resource "snowflake_warehouse" "wh" {
  provider            = snowflake.owner
  name                = upper("${var.env}_${var.project}_wh")
  warehouse_size      = "XSMALL"
  auto_suspend        = 60
  auto_resume         = "true"
  initially_suspended = true
  depends_on = [
    snowflake_grant_privileges_to_account_role.owner,
    snowflake_grant_account_role.owner_to_sysadmin,
  ]
}

resource "snowflake_database" "db" {
  provider = snowflake.owner
  name     = local.db_name
  depends_on = [
    snowflake_grant_privileges_to_account_role.owner,
    snowflake_grant_account_role.owner_to_sysadmin,
  ]
}

resource "snowflake_schema" "s" {
  provider = snowflake.owner
  for_each = toset(["BRONZE", "SILVER", "GOLD", "SCHEMACHANGE"])
  database = snowflake_database.db.name
  name     = each.key
}

# ---------- 05: permisos sobre objetos (owner) ----------
resource "snowflake_grant_privileges_to_account_role" "db_usage" {
  provider          = snowflake.owner
  for_each          = local.all_roles
  account_role_name = snowflake_account_role.functional[each.key].name
  privileges        = ["USAGE"]
  on_account_object {
    object_type = "DATABASE"
    object_name = snowflake_database.db.name
  }
  depends_on = [snowflake_grant_ownership.functional]
}

resource "snowflake_grant_privileges_to_account_role" "wh_usage" {
  provider          = snowflake.owner
  for_each          = local.all_roles
  account_role_name = snowflake_account_role.functional[each.key].name
  privileges        = ["USAGE"]
  on_account_object {
    object_type = "WAREHOUSE"
    object_name = snowflake_warehouse.wh.name
  }
  depends_on = [snowflake_grant_ownership.functional]
}

resource "snowflake_grant_privileges_to_account_role" "schema" {
  provider = snowflake.owner
  for_each = {
    loader_bronze    = { role = local.loader, schema = "BRONZE", privs = ["USAGE"] }
    transform_bronze = { role = local.transform, schema = "BRONZE", privs = ["USAGE"] }
    transform_silver = { role = local.transform, schema = "SILVER", privs = ["USAGE", "CREATE TABLE", "CREATE VIEW"] }
    transform_gold   = { role = local.transform, schema = "GOLD", privs = ["USAGE", "CREATE TABLE", "CREATE VIEW"] }
    analytics_gold   = { role = local.analytics, schema = "GOLD", privs = ["USAGE"] }
  }
  account_role_name = each.value.role
  privileges        = each.value.privs
  on_schema {
    schema_name = snowflake_schema.s[each.value.schema].fully_qualified_name
  }
  depends_on = [snowflake_grant_ownership.functional]
}

resource "snowflake_grant_privileges_to_account_role" "all_objects" {
  provider = snowflake.owner
  for_each = {
    loader_tables    = { role = local.loader, schema = "BRONZE", type = "TABLES", privs = ["INSERT", "SELECT", "TRUNCATE"] }
    transform_tables = { role = local.transform, schema = "BRONZE", type = "TABLES", privs = ["SELECT"] }
    analytics_tables = { role = local.analytics, schema = "GOLD", type = "TABLES", privs = ["SELECT"] }
    analytics_views  = { role = local.analytics, schema = "GOLD", type = "VIEWS", privs = ["SELECT"] }
  }
  account_role_name = each.value.role
  privileges        = each.value.privs
  on_schema_object {
    all {
      object_type_plural = each.value.type
      in_schema          = snowflake_schema.s[each.value.schema].fully_qualified_name
    }
  }
  depends_on = [snowflake_grant_ownership.functional]
}

# ---------- 06: stage interno (dev) ----------
resource "snowflake_stage_internal" "bronze" {
  provider = snowflake.owner
  count    = local.is_dev ? 1 : 0
  database = snowflake_database.db.name
  schema   = snowflake_schema.s["BRONZE"].name
  name     = "${local.prefix}_BRONZE_INTERNAL_STAGE"
  file_format {
    parquet {}
  }
}

# ---------- 07: stage externo (pro) ----------
resource "snowflake_stage_external_s3" "bronze" {
  provider            = snowflake.owner
  count               = local.is_dev ? 0 : 1
  database            = snowflake_database.db.name
  schema              = snowflake_schema.s["BRONZE"].name
  name                = "${local.prefix}_BRONZE_EXTERNAL_STAGE"
  url                 = "s3://insurance-db-stage-s3/"
  storage_integration = snowflake_storage_integration_aws.s3[0].name
  file_format {
    parquet {}
  }
  depends_on = [snowflake_grant_privileges_to_account_role.integration]
}

# Permisos del loader sobre el stage (06 y 07)
resource "snowflake_grant_privileges_to_account_role" "stage" {
  provider          = snowflake.owner
  account_role_name = local.loader
  privileges        = local.is_dev ? ["READ", "WRITE"] : ["USAGE"]
  on_schema_object {
    object_type = "STAGE"
    object_name = local.is_dev ? snowflake_stage_internal.bronze[0].fully_qualified_name : snowflake_stage_external_s3.bronze[0].fully_qualified_name
  }
  depends_on = [snowflake_grant_ownership.functional]
}

# ---------- 08: rol loader al usuario loader (owner) ----------
resource "snowflake_grant_account_role" "loader_user" {
  provider   = snowflake.owner
  role_name  = local.loader
  user_name  = snowflake_service_user.svc["LOADER"].name
  depends_on = [snowflake_grant_ownership.functional]
}

# ---------- 09: future grants (SECURITYADMIN) ----------
resource "snowflake_grant_privileges_to_account_role" "future" {
  provider = snowflake.securityadmin
  for_each = {
    loader_tables    = { role = local.loader, schema = "BRONZE", type = "TABLES", privs = ["INSERT", "SELECT", "TRUNCATE"] }
    loader_formats   = { role = local.loader, schema = "BRONZE", type = "FILE FORMATS", privs = ["USAGE"] }
    transform_tables = { role = local.transform, schema = "BRONZE", type = "TABLES", privs = ["SELECT"] }
    analytics_tables = { role = local.analytics, schema = "GOLD", type = "TABLES", privs = ["SELECT"] }
    analytics_views  = { role = local.analytics, schema = "GOLD", type = "VIEWS", privs = ["SELECT"] }
  }
  account_role_name = each.value.role
  privileges        = each.value.privs
  on_schema_object {
    future {
      object_type_plural = each.value.type
      in_schema          = snowflake_schema.s[each.value.schema].fully_qualified_name
    }
  }
}

resource "snowflake_grant_privileges_to_account_role" "all_formats" {
  provider          = snowflake.securityadmin
  account_role_name = local.loader
  privileges        = ["USAGE"]
  on_schema_object {
    all {
      object_type_plural = "FILE FORMATS"
      in_schema          = snowflake_schema.s["BRONZE"].fully_qualified_name
    }
  }
}
