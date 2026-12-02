# RetailPulse

**A batch and streaming data platform on AWS, built end to end and deployed with Terraform.**

`AWS S3` `AWS Glue` `Amazon Athena` `AWS Step Functions` `Amazon SQS` `AWS Lambda` `Terraform` `PySpark` `Python` `Streamlit`

RetailPulse takes e-commerce orders and live shop events, cleans and validates them, organises them into a data lake, and serves analytics through SQL and a dashboard. I built it as a hands-on data engineering project while working toward a data engineering career.

## What it shows

- A **batch pipeline**: CSV files, then a Spark cleaning job with data quality checks, then partitioned Parquet.
- A **streaming pipeline**: events through a queue, validated by a Lambda function, landed in S3 and queried in SQL.
- A **star schema** (one fact table, three dimensions) and a **dashboard** on top of it.
- **Orchestration** with Step Functions and **infrastructure as code** with Terraform.

## Architecture

```
BATCH
generate_batch.py --> S3 raw (CSV) --> Glue job "data_cleaning" --> S3 cleaned (Parquet)
                          |              dedupe, fix types,               |
                    Glue crawler         6 quality checks          Glue crawler
                          |                                               |
                          +----------------> Glue Data Catalog <----------+
                                                    |
                                                 Athena (SQL)
                                                    |
                          S3 curated: daily_revenue, top_products, customer_summary,
                                      star schema (fact_order_items + 3 dimensions)
                                                    |
                                          Streamlit dashboard

STREAMING
producer.py --> SQS queue --> Lambda (validate) --> S3 raw stream/orders/ --> Athena
                   |                |
         dead-letter queue    bad events -> S3 stream/errors/

Step Functions runs: raw crawler -> cleaning job -> cleaned crawler
```

## Screenshots

Save your images in `docs/screenshots/` with these names and they will appear here.

| Pipeline | Image |
|---|---|
| Step Functions run, all steps green | ![Step Functions](docs/screenshots/step-functions-graph.png) |
| Glue job succeeded | ![Glue job](docs/screenshots/glue-job-succeeded.png) |
| S3 data lake layers | ![S3 layers](docs/screenshots/s3-layers.png) |
| Athena query results | ![Athena](docs/screenshots/athena-results.png) |
| Streaming: SQS and Lambda | ![Streaming](docs/screenshots/streaming-sqs-lambda.png) |
| Dashboard | ![Dashboard](docs/screenshots/dashboard.png) |

## Numbers

| Measure | Value |
|---|---|
| Customers, products | 5,000 and 200 |
| Orders processed | about 100,000, with duplicates removed by the cleaning job |
| Order items | about 250,000 |
| Streaming events accepted | 582 of 600 sent (the rest were deliberately invalid and rejected) |
| Average streaming latency | 10.01 seconds, mostly the Lambda's 10 second batching window |
| Total AWS cost | [fill in from your AWS Billing page] |

## Run it yourself

You need an AWS account, AWS CLI v2, Terraform, Python 3.11 or newer and Git.

```
# 1. Connect the CLI
aws configure

# 2. Create all AWS resources
cd terraform
terraform init
terraform apply

# 3. Generate data and upload it to the raw bucket
cd ..
python data_generator/generate_batch.py
aws s3 cp data/orders.csv s3://retailpulse-<ACCOUNT_ID>-raw/orders/orders.csv
# repeat for customers, products and order_items

# 4. Run the batch pipeline (or start the state machine in the console)
aws stepfunctions start-execution --state-machine-arn <STATE_MACHINE_ARN>

# 5. Send streaming events
pip install boto3
python streaming_pipeline/producer.py

# 6. Open the dashboard
pip install streamlit pandas
streamlit run dashboard/app.py
```

Athena steps (curated tables, star schema, the streaming events table) are run in the Athena console with the workgroup `retailpulse` and the database `retailpulse_db`.

To remove everything: `terraform destroy`.

## Project structure

```
data_generator/     creates the four CSV files, with planted data problems
batch_pipeline/     PySpark cleaning job and quality checks
streaming_pipeline/ producer and Lambda function
dashboard/          Streamlit app that queries Athena
terraform/          every AWS resource as code
docs/               architecture diagrams and screenshots
```

## Challenges and what I learned

| Challenge | What happened | What I did |
|---|---|---|
| Free plan limits | Kinesis and Firehose were blocked (`SubscriptionRequiredException`) | Rebuilt the stream with SQS and Lambda, which follows the same pattern |
| A job that succeeded but did nothing | The Glue script file was empty (0 bytes), so the run finished in seconds | Checked the file size in S3, fixed the script, re-ran and verified Parquet output |
| Athena table creation failed | The workgroup enforced one output location | Turned off the enforcement in Terraform |
| Renaming the project | S3 bucket names cannot be changed | Let Terraform replace the buckets and re-uploaded the data |
| A date column error | Athena could not save a timestamp column to Parquet | Cast it to a plain date |

## Skills demonstrated

Data lake design (raw, cleaned, curated layers), ETL with PySpark on AWS Glue, data quality validation, partitioned Parquet, SQL on S3 with Athena, dimensional modelling (star schema), event-driven processing with SQS and Lambda, workflow orchestration with Step Functions, least-privilege IAM, infrastructure as code with Terraform, cost control with budgets and short, capped jobs.

## Cost control

Serverless services only, so nothing bills while idle. Small datasets, Glue runs capped at 2 workers and 10 minutes, an AWS Budget with email alerts, and `terraform destroy` to clean up.

## Next steps

- Replace SQS with Kinesis Data Streams and Firehose with Parquet output
- Load the star schema into Redshift Serverless
- Add dbt for warehouse transformations and tests
- Add GitHub Actions for linting and `terraform validate`

## About

Built by Vinay, computer science student and AWS Certified Cloud Practitioner. Connect with me on [LinkedIn](https://www.linkedin.com/) or find more projects on [GitHub](https://github.com/).
