terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
}

provider "aws" {
  region = "us-east-1"
}

data "aws_caller_identity" "me" {}

locals {
  prefix = "retailpulse-${data.aws_caller_identity.me.account_id}"
  layers = ["raw", "cleaned", "curated", "athena-results"]
}

resource "aws_s3_bucket" "lake" {
  for_each      = toset(local.layers)
  bucket        = "${local.prefix}-${each.key}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "lake" {
  for_each                = aws_s3_bucket.lake
  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
resource "aws_glue_catalog_database" "db" {
  name = "retailpulse_db"
}

resource "aws_iam_role" "glue" {
  name = "retailpulse-glue-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "glue.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "glue_service" {
  role       = aws_iam_role.glue.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSGlueServiceRole"
}

resource "aws_iam_role_policy" "glue_s3" {
  name = "retailpulse-glue-s3"
  role = aws_iam_role.glue.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket"]
      Resource = flatten([for b in aws_s3_bucket.lake : [b.arn, "${b.arn}/*"]])
    }]
  })
}

resource "aws_glue_crawler" "raw" {
  name          = "retailpulse-raw-crawler"
  database_name = aws_glue_catalog_database.db.name
  role          = aws_iam_role.glue.arn
  table_prefix  = "raw_"

  dynamic "s3_target" {
    for_each = ["customers", "products", "orders", "order_items"]
    content {
      path = "s3://${aws_s3_bucket.lake["raw"].bucket}/${s3_target.value}/"
    }
  }
}

resource "aws_athena_workgroup" "main" {
  name          = "retailpulse"
  force_destroy = true
  configuration {
    enforce_workgroup_configuration = true
    result_configuration {
      output_location = "s3://${aws_s3_bucket.lake["athena-results"].bucket}/"
    }
  }
}
resource "aws_s3_object" "etl_script" {
  bucket = aws_s3_bucket.lake["cleaned"].id
  key    = "scripts/glue_etl_job.py"
  source = "${path.module}/../batch_pipeline/glue_etl_job.py"
  etag   = filemd5("${path.module}/../batch_pipeline/glue_etl_job.py")
}

resource "aws_glue_job" "clean" {
  name              = "data_cleaning"
  role_arn          = aws_iam_role.glue.arn
  glue_version      = "4.0"
  worker_type       = "G.1X"
  number_of_workers = 2
  timeout           = 10

  command {
    script_location = "s3://${aws_s3_bucket.lake["cleaned"].bucket}/${aws_s3_object.etl_script.key}"
    python_version  = "3"
  }

  default_arguments = {
    "--DATABASE"       = aws_glue_catalog_database.db.name
    "--CLEANED_BUCKET" = aws_s3_bucket.lake["cleaned"].bucket
  }
}

resource "aws_glue_crawler" "cleaned" {
  name          = "retailpulse-cleaned-crawler"
  database_name = aws_glue_catalog_database.db.name
  role          = aws_iam_role.glue.arn
  table_prefix  = "clean_"

  dynamic "s3_target" {
    for_each = ["customers", "products", "orders", "order_items"]
    content {
      path = "s3://${aws_s3_bucket.lake["cleaned"].bucket}/${s3_target.value}/"
    }
  }
}