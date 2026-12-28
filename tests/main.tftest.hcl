# Terraform tests with a mocked AWS provider: no AWS account or credentials needed.
#   terraform init -backend=false && terraform test
# "apply" here only applies to the mock, so computed values (ARNs, IDs) are known and can be
# compared. The archive provider is real: it zips lambda/ locally.

# terraform test also reads your terraform.tfvars, so without this block a filled-in one fails the
# tests of the defaults. null means the default in variables.tf, not a copy of it, so the tests still
# see a change there. tests/test_defaults.py checks that every input is listed.
variables {
  aws_region                = null
  project_name              = null
  lab_role_name             = null
  schedule_rate             = null
  instance_type             = null
  lambda_runtime            = null
  log_retention_days        = null
  your_name                 = null
  api_rate_limit            = null
  greeter_max_concurrency   = null
  api_burst_limit           = null
  schedule_enabled          = null
  schedule_delivery_retries = null
}

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = {
      region = "us-east-1"
    }
  }
  mock_data "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/LabRole"
    }
  }
  mock_data "aws_ami" {
    defaults = {
      id = "ami-0123456789abcdef0"
    }
  }
  # The provider checks ARNs on apply, and the mock's random strings aren't ARNs.
  mock_resource "aws_scheduler_schedule" {
    defaults = {
      arn = "arn:aws:scheduler:us-east-1:123456789012:schedule/default/mock"
    }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:httpapi"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:123456789012:log-group:mock"
    }
  }
  mock_resource "aws_api_gateway_rest_api" {
    defaults = {
      execution_arn = "arn:aws:execute-api:us-east-1:123456789012:restapi"
    }
  }
}

# A different ARN for each function, so a test can tell which one a schedule or permission names.
override_resource {
  target = aws_lambda_function.ec2_stopper
  values = {
    arn = "arn:aws:lambda:us-east-1:123456789012:function:lab10-lambda-ec2-stopper"
  }
}

override_resource {
  target = aws_lambda_function.greeter
  values = {
    arn = "arn:aws:lambda:us-east-1:123456789012:function:lab10-lambda-greeter"
  }
}

run "each_lambda_logs_to_its_own_group_with_retention" {
  command = apply

  assert {
    condition     = aws_cloudwatch_log_group.ec2_stopper.name == "/aws/lambda/${aws_lambda_function.ec2_stopper.function_name}"
    error_message = "The stopper's log group must be the one Lambda writes to, or Lambda makes its own without retention."
  }
  assert {
    condition     = aws_cloudwatch_log_group.greeter.name == "/aws/lambda/${aws_lambda_function.greeter.function_name}"
    error_message = "The greeter's log group must be the one Lambda writes to."
  }
  assert {
    condition     = aws_cloudwatch_log_group.ec2_stopper.retention_in_days == 7 && aws_cloudwatch_log_group.greeter.retention_in_days == 7
    error_message = "Both log groups keep logs for log_retention_days (7 by default)."
  }
}

run "log_retention_days_reaches_both_groups" {
  command = plan

  variables {
    log_retention_days = 30
  }

  assert {
    condition     = aws_cloudwatch_log_group.ec2_stopper.retention_in_days == 30 && aws_cloudwatch_log_group.greeter.retention_in_days == 30
    error_message = "log_retention_days must set both groups' retention."
  }
}

run "the_stopper_targets_only_the_lab_instance" {
  command = apply

  assert {
    condition     = aws_lambda_function.ec2_stopper.environment[0].variables["TARGET_INSTANCE_IDS"] == aws_instance.lab_test.id
    error_message = "The stopper may only stop the lab's own test instance."
  }
}

run "the_schedule_invokes_the_stopper_without_retries" {
  command = apply

  assert {
    condition     = aws_scheduler_schedule.stop_ec2.target[0].arn == aws_lambda_function.ec2_stopper.arn
    error_message = "The schedule must invoke the stopper."
  }
  assert {
    condition     = aws_scheduler_schedule.stop_ec2.target[0].role_arn == data.aws_iam_role.lab_role.arn
    error_message = "Scheduler invokes the stopper as this role, so it must be the lab's role."
  }
  assert {
    condition     = aws_scheduler_schedule.stop_ec2.target[0].retry_policy[0].maximum_retry_attempts == 0
    error_message = "A missed run is not retried; the next one comes in schedule_rate anyway."
  }
  assert {
    condition     = aws_scheduler_schedule.stop_ec2.schedule_expression == "rate(2 minutes)"
    error_message = "The default schedule is rate(2 minutes)."
  }
}

run "lambda_permissions_are_scoped_to_their_source" {
  command = apply

  assert {
    condition = (
      aws_lambda_permission.allow_scheduler.principal == "scheduler.amazonaws.com" &&
      aws_lambda_permission.allow_scheduler.source_arn == aws_scheduler_schedule.stop_ec2.arn
    )
    error_message = "The scheduler.amazonaws.com statement must name this schedule only."
  }
  assert {
    condition     = aws_lambda_permission.allow_http_api.source_arn == "${aws_apigatewayv2_api.greeter_http.execution_arn}/*/*"
    error_message = "Only this HTTP API may invoke the greeter through API Gateway v2."
  }
  assert {
    condition     = aws_lambda_permission.allow_rest_api.source_arn == "${aws_api_gateway_rest_api.greeter_rest.execution_arn}/*/*"
    error_message = "Only this REST API may invoke the greeter through API Gateway v1."
  }
}

run "the_public_function_url_has_both_statements_it_needs" {
  command = plan

  assert {
    condition = (
      aws_lambda_permission.allow_function_url.action == "lambda:InvokeFunctionUrl" &&
      aws_lambda_permission.allow_function_url.function_url_auth_type == "NONE" &&
      aws_lambda_permission.allow_function_url.principal == "*"
    )
    error_message = "The function URL needs lambda:InvokeFunctionUrl for everyone, with auth type NONE."
  }
  assert {
    condition = (
      aws_lambda_permission.allow_function_url_invoke.action == "lambda:InvokeFunction" &&
      aws_lambda_permission.allow_function_url_invoke.invoked_via_function_url &&
      aws_lambda_permission.allow_function_url_invoke.principal == "*"
    )
    error_message = "New function URLs also need lambda:InvokeFunction for everyone, limited to calls through the URL."
  }
}

run "greeter_concurrency_is_reserved_only_when_asked" {
  command = plan

  assert {
    condition     = aws_lambda_function.greeter.reserved_concurrent_executions == -1
    error_message = "By default the greeter reserves no concurrency, so the Learner Lab apply keeps working."
  }
}

run "greeter_max_concurrency_caps_every_entry_point" {
  command = plan

  variables {
    greeter_max_concurrency = 3
  }

  assert {
    condition     = aws_lambda_function.greeter.reserved_concurrent_executions == 3
    error_message = "greeter_max_concurrency must become the greeter's reserved concurrency."
  }
}

run "greeter_max_concurrency_of_zero_is_refused" {
  command = plan

  variables {
    greeter_max_concurrency = 0
  }

  expect_failures = [var.greeter_max_concurrency]
}

run "the_ami_filter_only_matches_the_standard_al2023_image" {
  command = plan

  assert {
    condition = anytrue([
      for f in data.aws_ami.amazon_linux_2023.filter :
      f.name == "name" && contains(f.values, "al2023-ami-2023.*-x86_64")
    ])
    error_message = "The name filter must exclude the minimal and ECS-optimized AL2023 images."
  }
}

run "both_apis_are_throttled" {
  command = plan

  variables {
    api_rate_limit  = 3
    api_burst_limit = 6
  }

  assert {
    condition = (
      aws_apigatewayv2_stage.greeter_http_default.default_route_settings[0].throttling_rate_limit == 3 &&
      aws_apigatewayv2_stage.greeter_http_default.default_route_settings[0].throttling_burst_limit == 6
    )
    error_message = "The HTTP API stage must use api_rate_limit and api_burst_limit."
  }
  assert {
    condition = (
      aws_api_gateway_method_settings.greeter_rest_throttle.method_path == "*/*" &&
      aws_api_gateway_method_settings.greeter_rest_throttle.settings[0].throttling_rate_limit == 3 &&
      aws_api_gateway_method_settings.greeter_rest_throttle.settings[0].throttling_burst_limit == 6
    )
    error_message = "Every method of the REST API stage must use the same limits."
  }
}

run "a_zero_rate_limit_is_refused" {
  command = plan

  variables {
    api_rate_limit = 0
  }

  expect_failures = [var.api_rate_limit]
}

run "http_api_stage_writes_access_logs_with_retention" {
  command = apply

  assert {
    condition     = one(aws_apigatewayv2_stage.greeter_http_default.access_log_settings[*].destination_arn) == aws_cloudwatch_log_group.http_api_access.arn
    error_message = "The public HTTP API stage must send access logs to its own log group, or there is no record of who called it."
  }
  assert {
    condition     = aws_cloudwatch_log_group.http_api_access.retention_in_days == 7
    error_message = "The access log group keeps logs for log_retention_days, like the Lambda groups."
  }
  assert {
    condition     = alltrue([for k in ["requestId", "ip", "routeKey", "status"] : contains(keys(jsondecode(one(aws_apigatewayv2_stage.greeter_http_default.access_log_settings[*].format))), k)])
    error_message = "Each access log line is JSON with at least the request ID, caller IP, route and status."
  }
}

run "the_access_log_group_is_an_output" {
  command = apply

  assert {
    condition     = output.http_api_access_log_group == aws_cloudwatch_log_group.http_api_access.name
    error_message = "The access log group's name is an output, so `aws logs tail` knows where to look."
  }
}

run "a_schedule_scheduler_cannot_parse_is_refused" {
  command = plan

  # The provider accepts any string here; EventBridge Scheduler would only reject it at apply.
  variables {
    schedule_rate = "every 2 minutes"
  }

  expect_failures = [var.schedule_rate]
}

run "cron_and_one_time_schedules_are_accepted" {
  command = plan

  variables {
    schedule_rate = "cron(0 18 * * ? *)"
  }

  assert {
    condition     = aws_scheduler_schedule.stop_ec2.schedule_expression == "cron(0 18 * * ? *)"
    error_message = "A cron expression must reach the schedule unchanged."
  }
}

run "a_non_python_runtime_is_refused" {
  command = plan

  # Both functions are Python files. The provider accepts nodejs20.x, and the functions would
  # then fail on every invocation.
  variables {
    lambda_runtime = "nodejs20.x"
  }

  expect_failures = [var.lambda_runtime]
}

run "a_newer_python_runtime_reaches_both_functions" {
  command = plan

  variables {
    lambda_runtime = "python3.13"
  }

  assert {
    condition     = aws_lambda_function.ec2_stopper.runtime == "python3.13" && aws_lambda_function.greeter.runtime == "python3.13"
    error_message = "lambda_runtime must set both functions' runtime."
  }
}

run "schedule_can_be_paused" {
  command = plan
  variables { schedule_enabled = false }
  assert {
    condition     = aws_scheduler_schedule.stop_ec2.state == "DISABLED"
    error_message = "schedule_can_be_paused failed."
  }
}

run "schedule_delivery_retries_are_configurable" {
  command = plan
  variables { schedule_delivery_retries = 2 }
  assert {
    condition     = aws_scheduler_schedule.stop_ec2.target[0].retry_policy[0].maximum_retry_attempts == 2
    error_message = "schedule_delivery_retries_are_configurable failed."
  }
}

run "fractional_schedule_retries" {
  command = plan
  variables {
    schedule_delivery_retries = 1.5
  }
  expect_failures = [var.schedule_delivery_retries]
}

run "unsupported_log_retention" {
  command = plan
  variables {
    log_retention_days = 2
  }
  expect_failures = [var.log_retention_days]
}

run "fractional_log_retention" {
  command = plan
  variables {
    log_retention_days = 1.5
  }
  expect_failures = [var.log_retention_days]
}

run "long_project_name" {
  command = plan
  variables {
    project_name = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  }
  expect_failures = [var.project_name]
}

run "project_name_with_spaces" {
  command = plan
  variables {
    project_name = "my lab"
  }
  expect_failures = [var.project_name]
}

run "rest_mapping_escapes_query_names" {
  command = plan

  assert {
    condition     = strcontains(aws_api_gateway_integration.greeter_rest_get.request_templates["application/json"], "$util.escapeJavaScript") && !strcontains(aws_api_gateway_integration.greeter_rest_get.request_templates["application/json"], "body")
    error_message = "rest_mapping_escapes_query_names failed."
  }
}

run "the_stopper_targets_the_providers_region" {
  command = plan

  assert {
    condition     = aws_lambda_function.ec2_stopper.environment[0].variables["TARGET_REGION"] == "us-east-1"
    error_message = "TARGET_REGION must be the provider's region."
  }
}

run "the_sample_commands_survive_quotes_and_spaces_in_a_name" {
  command = apply

  variables {
    your_name = "O'Reilly Jr"
  }

  assert {
    condition     = output.sample_curl_function_url == "curl -H 'content-type: application/json' -d '{\"name\":\"O'\\''Reilly Jr\"}' ${aws_lambda_function_url.greeter.function_url}"
    error_message = "The Function URL command must send valid JSON when pasted into a shell."
  }
  assert {
    condition     = output.sample_curl_http_api == "curl -H 'content-type: application/json' -d '{\"name\":\"O'\\''Reilly Jr\"}' ${aws_apigatewayv2_api.greeter_http.api_endpoint}/greet"
    error_message = "The HTTP API command must send valid JSON when pasted into a shell."
  }
  assert {
    condition     = output.sample_curl_rest_api == "curl '${aws_api_gateway_stage.greeter_rest_default.invoke_url}/myFun2?name=O%27Reilly%20Jr'"
    error_message = "The REST API command must URL-encode the name."
  }
}

run "the_endpoint_outputs_match_the_routes" {
  command = apply

  assert {
    condition     = aws_apigatewayv2_route.greeter_http_default.route_key == "POST /greet"
    error_message = "The HTTP API must route POST /greet, which the README and the sample command use."
  }
  assert {
    condition     = output.greeter_http_api_endpoint == "${aws_apigatewayv2_api.greeter_http.api_endpoint}/greet"
    error_message = "The HTTP API output must end in the route's path."
  }
  assert {
    condition     = output.greeter_rest_api_endpoint == "${aws_api_gateway_stage.greeter_rest_default.invoke_url}/${aws_api_gateway_resource.greeter_rest_path.path_part}"
    error_message = "The REST API output must end in the resource's path."
  }
}

run "the_rest_api_returns_only_the_greeting" {
  command = plan

  # The greeter answers {statusCode, headers, body}; a non-proxy integration would return all of it.
  assert {
    condition     = aws_api_gateway_integration_response.greeter_rest_get_200.response_templates["application/json"] == "$input.path('$.body')"
    error_message = "The REST API must return the greeter's body, not its whole response object."
  }
}

run "a_failed_greeter_is_a_500_on_the_rest_api" {
  command = plan

  assert {
    condition = (
      aws_api_gateway_method_response.greeter_rest_get_500.status_code == "500" &&
      aws_api_gateway_integration_response.greeter_rest_get_500.status_code == "500"
    )
    error_message = "The REST method must declare and map a 500 response."
  }
  assert {
    condition     = aws_api_gateway_integration_response.greeter_rest_get_500.selection_pattern == "(\\n|.)+"
    error_message = "Every Lambda error message must select the 500 response, also one with a newline."
  }
  assert {
    condition     = jsondecode(aws_api_gateway_integration_response.greeter_rest_get_500.response_templates["application/json"]) == { message = "Internal server error" }
    error_message = "The 500 body must be a fixed message, not the Lambda's error or stack trace."
  }
  assert {
    condition     = aws_api_gateway_integration_response.greeter_rest_get_200.selection_pattern == null
    error_message = "200 must stay the default response, for runs without an error."
  }
}

run "every_rest_api_change_makes_a_new_deployment" {
  command = apply

  # A REST API change is only live after a new deployment, which the trigger forces. If a resource
  # is missing from the trigger, a change to it never reaches the stage.
  assert {
    condition = aws_api_gateway_deployment.greeter_rest.triggers["redeployment"] == sha1(jsonencode([
      aws_api_gateway_resource.greeter_rest_path,
      aws_api_gateway_method.greeter_rest_get,
      aws_api_gateway_integration.greeter_rest_get,
      aws_api_gateway_method_response.greeter_rest_get_200,
      aws_api_gateway_integration_response.greeter_rest_get_200,
      aws_api_gateway_method_response.greeter_rest_get_500,
      aws_api_gateway_integration_response.greeter_rest_get_500,
    ]))
    error_message = "The deployment trigger must cover the method, the integration and both responses."
  }
}

run "the_rest_api_does_not_claim_to_require_a_name" {
  command = plan

  assert {
    condition     = aws_api_gateway_method.greeter_rest_get.request_parameters["method.request.querystring.name"] == false
    error_message = "Without a request validator, API Gateway does not enforce a required parameter."
  }
}

run "the_zips_do_not_depend_on_the_umask" {
  command = plan

  assert {
    condition     = data.archive_file.ec2_stopper_zip.output_file_mode == "0644" && data.archive_file.greeter_zip.output_file_mode == "0644"
    error_message = "Both zips must store mode 0644, whatever mode the checked-out file has."
  }
}
