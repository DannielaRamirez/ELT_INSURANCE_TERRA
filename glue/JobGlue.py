import sys
from awsglue.context import GlueContext
from awsglue.job import Job
from awsglue.transforms import *
from awsglue.utils import getResolvedOptions
from pyspark.context import SparkContext
from pyspark.sql import functions as F
from pyspark.sql.window import Window

# 1. Inicialización de argumentos y contextos de glue / spark
args = getResolvedOptions(
    sys.argv,
    [
        "job_name",
        "catalog_database",
        "catalog_table",
        "validated_s3_path",
        "quarantine_s3_path",
        "primary_keys",  # Ej: "claim_id" o "policy_id,coverage_id"
        "cdc_order_column",  # Ej: "_ab_cdc_lsn" o "_ab_cdc_updated_at"
    ],
)

sc = SparkContext()
glueContext = GlueContext(sc)
spark = glueContext.spark_session
job = Job(glueContext)
job.init(args["JOB_NAME"], args)

# 2. Lectura incremental desde Data Catalog usando Job Bookmark (transformation_ctx)
dynamic_frame = glueContext.create_dynamic_frame.from_catalog(
    database=args["CATALOG_DATABASE"],
    table_name=args["CATALOG_TABLE"],
    transformation_ctx="source_catalog_bookmark",
)

# Validación de archivo / lote vacío
if dynamic_frame.count() == 0:
  print(
      f"No hay nuevos archivos o registros para procesar en {args['CATALOG_TABLE']}."
  )
  job.commit()
  sys.exit(0)

df = dynamic_frame.toDF()

# 3. Validación técnica de archivo / registros corruptos (modo PERMISSIVE -> _corrupt_record)[cite: 11]
if "_corrupt_record" in df.columns:
  corrupt_df = df.filter(F.col("_corrupt_record").isNotNull()).withColumn(
      "quarantine_reason", F.lit("CORRUPT_FILE_OR_MALFORMED_RECORD")
  )
  df = df.filter(F.col("_corrupt_record").isNull()).drop("_corrupt_record")
else:
  corrupt_df = spark.createDataFrame([], df.schema).withColumn(
      "quarantine_reason", F.lit(None).cast("string")
  )

# 4. Validación de nulos críticos en llaves primarias[cite: 11]
pk_columns = [
    col.strip() for col in args["PRIMARY_KEYS"].split(",") if col.strip()
]
null_condition = None
for pk in pk_columns:
  cond = F.col(pk).isNull() | (F.trim(F.col(pk).cast("string")) == "")
  null_condition = cond if null_condition is None else (null_condition | cond)

null_pk_df = df.filter(null_condition).withColumn(
    "quarantine_reason", F.lit("NULL_OR_EMPTY_PRIMARY_KEY")
)
non_null_df = df.filter(~null_condition)

# 5. Deduplicación técnica por ventana CDC (conserva el evento más reciente por llave)[cite: 11]
order_col = args["CDC_ORDER_COLUMN"]
window_spec = Window.partitionBy(*pk_columns).orderBy(
    F.col(order_col).desc_nulls_last()
)

ranked_df = non_null_df.withColumn("_row_num", F.row_number().over(window_spec))

valid_df = ranked_df.filter(F.col("_row_num") == 1).drop("_row_num")
duplicate_df = (
    ranked_df.filter(F.col("_row_num") > 1)
    .drop("_row_num")
    .withColumn("quarantine_reason", F.lit("TECHNICAL_CDC_DUPLICATE"))
)

# 6. Consolidar registros inválidos y enrutar al Bucket Cuarentena[cite: 11]
quarantine_df = (
    corrupt_df.unionByName(null_pk_df, allowMissingColumns=True)
    .unionByName(duplicate_df, allowMissingColumns=True)
    .withColumn("quarantine_timestamp", F.current_timestamp())
)

if quarantine_df.count() > 0:
  (
      quarantine_df.write.mode("append")
      .partitionBy("quarantine_reason")
      .parquet(args["QUARANTINE_S3_PATH"])
  )

# 7. Escribir registros válidos en el Bucket S3 Validado (Parquet optimizado)[cite: 11]
if valid_df.count() > 0:
  valid_df = valid_df.withColumn("glue_processed_at", F.current_timestamp())
  valid_df.write.mode("append").parquet(args["VALIDATED_S3_PATH"])

# 8. Confirmar el estado del Job Bookmark solo si todo finalizó sin errores[cite: 11]
job.commit()