import sys
from awsglue.utils import getResolvedOptions
from awsglue.context import GlueContext
from awsglue.job import Job
from pyspark.context import SparkContext
from pyspark.sql import functions as F

args = getResolvedOptions(sys.argv, ["JOB_NAME", "DATABASE", "CLEANED_BUCKET"])
glue = GlueContext(SparkContext())
job = Job(glue)
job.init(args["JOB_NAME"], args)

DB = args["DATABASE"]
OUT = f"s3://{args['CLEANED_BUCKET']}"

def read(table):
    return glue.create_dynamic_frame.from_catalog(
        database=DB, table_name=f"raw_{table}").toDF()

customers, products = read("customers"), read("products")
orders, items = read("orders"), read("order_items")

# ---- clean ----
customers = (customers
    .withColumn("city", F.trim(F.col("city")))
    .withColumn("city", F.when(F.col("city").isNull() | (F.col("city") == ""), "Unknown")
                         .otherwise(F.col("city")))
    .withColumn("signup_date", F.to_date(F.col("signup_date").cast("string")))
    .dropDuplicates(["customer_id"]))

products = products.withColumn("price", F.col("price").cast("double")) \
                   .dropDuplicates(["product_id"])

orders = (orders
    .dropDuplicates(["order_id"])
    .withColumn("order_date", F.to_date(F.col("order_date").cast("string")))
    .withColumn("status", F.lower(F.trim(F.col("status"))))
    .withColumn("total_amount", F.col("total_amount").cast("double"))
    .withColumn("year", F.year("order_date"))
    .withColumn("month", F.month("order_date")))

items = (items
    .withColumn("quantity", F.col("quantity").cast("int"))
    .withColumn("unit_price", F.col("unit_price").cast("double"))
    .filter(F.col("quantity") > 0))

# ---- data quality checks (job fails if any check fails) ----
def check(name, condition):
    if not condition:
        raise Exception(f"DATA QUALITY FAILED: {name}")
    print(f"PASSED: {name}")

check("orders not empty", orders.count() > 0)
check("order_id not null", orders.filter(F.col("order_id").isNull()).count() == 0)
check("order_id unique", orders.count() == orders.select("order_id").distinct().count())
check("no missing city", customers.filter(F.col("city").isNull()).count() == 0)
check("amounts non-negative", orders.filter(F.col("total_amount") < 0).count() == 0)
check("items reference valid orders",
      items.join(orders, "order_id", "left_anti").count() == 0)

# ---- write cleaned Parquet ----
orders.write.mode("overwrite").partitionBy("year", "month").parquet(f"{OUT}/orders/")
customers.write.mode("overwrite").parquet(f"{OUT}/customers/")
products.write.mode("overwrite").parquet(f"{OUT}/products/")
items.write.mode("overwrite").parquet(f"{OUT}/order_items/")

job.commit()