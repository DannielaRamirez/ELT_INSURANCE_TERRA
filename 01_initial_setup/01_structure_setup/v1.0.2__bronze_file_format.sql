-- v1.0.2__bronze_file_format.sql
-- Parquet file format used by 0.2__load_bronze.py (COPY INTO).
-- Same file in every environment: the connection sets the database.
CREATE FILE FORMAT IF NOT EXISTS bronze.parquet_ff
  TYPE = PARQUET
  USE_LOGICAL_TYPE = TRUE
  COMMENT = 'Parquet from the data lake: honors logical types (dates, timestamps, decimals)';