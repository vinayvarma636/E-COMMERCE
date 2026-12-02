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
    enforce_workgroup_configuration = false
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
resource "aws_iam_role" "sfn" {
  name = "retailpulse-sfn-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "states.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "sfn" {
  name = "retailpulse-sfn-policy"
  role = aws_iam_role.sfn.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["glue:StartCrawler", "glue:GetCrawler"]
        Resource = [aws_glue_crawler.raw.arn, aws_glue_crawler.cleaned.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["glue:StartJobRun", "glue:GetJobRun", "glue:GetJobRuns", "glue:BatchStopJobRun"]
        Resource = aws_glue_job.clean.arn
      }
    ]
  })
}

resource "aws_sfn_state_machine" "pipeline" {
  name     = "retailpulse-pipeline"
  role_arn = aws_iam_role.sfn.arn

  definition = jsonencode({
    Comment = "Raw crawler, then cleaning job, then cleaned crawler"
    StartAt = "StartRawCrawler"
    States = {
      StartRawCrawler = {
        Type       = "Task"
        Resource   = "arn:aws:states:::aws-sdk:glue:startCrawler"
        Parameters = { Name = aws_glue_crawler.raw.name }
        ResultPath = null
        Catch      = [{ ErrorEquals = ["States.ALL"], Next = "PipelineFailed" }]
        Next       = "WaitRaw"
      }
      WaitRaw = { Type = "Wait", Seconds = 30, Next = "GetRawCrawler" }
      GetRawCrawler = {
        Type       = "Task"
        Resource   = "arn:aws:states:::aws-sdk:glue:getCrawler"
        Parameters = { Name = aws_glue_crawler.raw.name }
        ResultPath = "$.raw"
        Next       = "IsRawDone"
      }
      IsRawDone = {
        Type    = "Choice"
        Choices = [{ Variable = "$.raw.Crawler.State", StringEquals = "READY", Next = "RunCleaningJob" }]
        Default = "WaitRaw"
      }
      RunCleaningJob = {
        Type       = "Task"
        Resource   = "arn:aws:states:::glue:startJobRun.sync"
        Parameters = { JobName = aws_glue_job.clean.name }
        ResultPath = null
        Catch      = [{ ErrorEquals = ["States.ALL"], Next = "PipelineFailed" }]
        Next       = "StartCleanedCrawler"
      }
      StartCleanedCrawler = {
        Type       = "Task"
        Resource   = "arn:aws:states:::aws-sdk:glue:startCrawler"
        Parameters = { Name = aws_glue_crawler.cleaned.name }
        ResultPath = null
        Catch      = [{ ErrorEquals = ["States.ALL"], Next = "PipelineFailed" }]
        Next       = "WaitCleaned"
      }
      WaitCleaned = { Type = "Wait", Seconds = 30, Next = "GetCleanedCrawler" }
      GetCleanedCrawler = {
        Type       = "Task"
        Resource   = "arn:aws:states:::aws-sdk:glue:getCrawler"
        Parameters = { Name = aws_glue_crawler.cleaned.name }
        ResultPath = "$.cleaned"
        Next       = "IsCleanedDone"
      }
      IsCleanedDone = {
        Type    = "Choice"
        Choices = [{ Variable = "$.cleaned.Crawler.State", StringEquals = "READY", Next = "PipelineSucceeded" }]
        Default = "WaitCleaned"
      }
      PipelineSucceeded = { Type = "Succeed" }
      PipelineFailed    = { Type = "Fail", Error = "PipelineError", Cause = "A pipeline step failed" }
    }
  })
}
resource "aws_sqs_queue" "events_dlq" {
  name                      = "retailpulse-events-dlq"
  message_retention_seconds = 345600
}

resource "aws_sqs_queue" "events" {
  name                       = "retailpulse-events-queue"
  visibility_timeout_seconds = 180
  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.events_dlq.arn
    maxReceiveCount     = 3
  })
}

resource "aws_iam_role" "lambda" {
  name = "retailpulse-lambda-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "lambda_sqs_s3" {
  name = "retailpulse-lambda-sqs-s3"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.events.arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = "${aws_s3_bucket.lake["raw"].arn}/stream/*"
      }
    ]
  })
}

data "archive_file" "processor" {
  type        = "zip"
  source_file = "${path.module}/../streaming_pipeline/lambda_consumer.py"
  output_path = "${path.module}/processor.zip"
}

resource "aws_lambda_function" "processor" {
  function_name    = "retailpulse-stream-processor"
  role             = aws_iam_role.lambda.arn
  handler          = "lambda_consumer.handler"
  runtime          = "python3.12"
  filename         = data.archive_file.processor.output_path
  source_code_hash = data.archive_file.processor.output_base64sha256
  timeout          = 30

  environment {
    variables = {
      BUCKET = aws_s3_bucket.lake["raw"].bucket
    }
  }
}

resource "aws_lambda_event_source_mapping" "sqs" {
  event_source_arn                   = aws_sqs_queue.events.arn
  function_name                      = aws_lambda_function.processor.arn
  batch_size                         = 100
  maximum_batching_window_in_seconds = 10
}