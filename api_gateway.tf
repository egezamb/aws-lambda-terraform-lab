resource "aws_apigatewayv2_api" "greeter_http" {
  name          = "${var.project_name}-myFun2-http-api"
  description   = "Lab 10 Exercise 3: HTTP API in front of the greeter Lambda"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = ["*"]
    allow_methods = ["POST", "GET"]
    allow_headers = ["content-type"]
  }
}

resource "aws_apigatewayv2_integration" "greeter_http" {
  api_id                 = aws_apigatewayv2_api.greeter_http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.greeter.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "greeter_http_default" {
  api_id    = aws_apigatewayv2_api.greeter_http.id
  route_key = "POST /greet"
  target    = "integrations/${aws_apigatewayv2_integration.greeter_http.id}"
}

resource "aws_apigatewayv2_stage" "greeter_http_default" {
  api_id      = aws_apigatewayv2_api.greeter_http.id
  name        = "$default"
  auto_deploy = true

  # The API is public and unauthenticated. Without a stage limit only the account-wide default
  # (10,000 requests per second) applies, so a loop or a scraper could invoke the Lambda that often.
  default_route_settings {
    throttling_rate_limit  = var.api_rate_limit
    throttling_burst_limit = var.api_burst_limit
  }

  # One JSON line per request: who called, which route, what it answered. Unlike the REST API,
  # an HTTP API needs no account-level CloudWatch role for this, so it works in the Learner Lab.
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.http_api_access.arn
    format = jsonencode({
      requestId          = "$context.requestId"
      ip                 = "$context.identity.sourceIp"
      requestTime        = "$context.requestTime"
      routeKey           = "$context.routeKey"
      status             = "$context.status"
      responseLength     = "$context.responseLength"
      integrationLatency = "$context.integrationLatency"
      integrationError   = "$context.integrationErrorMessage"
    })
  }
}

resource "aws_cloudwatch_log_group" "http_api_access" {
  name              = "/aws/apigateway/${var.project_name}-myFun2-http-api"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_permission" "allow_http_api" {
  statement_id  = "AllowHttpApiInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.greeter.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.greeter_http.execution_arn}/*/*"
}

resource "aws_api_gateway_rest_api" "greeter_rest" {
  name        = "${var.project_name}-myFun2-rest-api"
  description = "Lab 10 Exercise 3: REST API with GET + query string + mapping template"

  endpoint_configuration {
    types = ["REGIONAL"]
  }
}

resource "aws_api_gateway_resource" "greeter_rest_path" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id
  parent_id   = aws_api_gateway_rest_api.greeter_rest.root_resource_id
  path_part   = "myFun2"
}

resource "aws_api_gateway_method" "greeter_rest_get" {
  rest_api_id   = aws_api_gateway_rest_api.greeter_rest.id
  resource_id   = aws_api_gateway_resource.greeter_rest_path.id
  http_method   = "GET"
  authorization = "NONE"

  # Optional: API Gateway only enforces "required" through a request validator, and the greeter
  # answers "Hello unknown!" without a name.
  request_parameters = {
    "method.request.querystring.name" = false
  }
}

resource "aws_api_gateway_integration" "greeter_rest_get" {
  rest_api_id             = aws_api_gateway_rest_api.greeter_rest.id
  resource_id             = aws_api_gateway_resource.greeter_rest_path.id
  http_method             = aws_api_gateway_method.greeter_rest_get.http_method
  integration_http_method = "POST"
  type                    = "AWS"
  uri                     = aws_lambda_function.greeter.invoke_arn
  passthrough_behavior    = "WHEN_NO_TEMPLATES"

  request_templates = {
    # escapeJavaScript escapes apostrophes as \' which JSON does not support; undo only that escape.
    # https://docs.aws.amazon.com/apigateway/latest/developerguide/api-gateway-mapping-template-reference.html
    "application/json" = <<-VTL
      {"name": "$util.escapeJavaScript($input.params('name')).replaceAll("\\'","'")"}
    VTL
  }
}

resource "aws_api_gateway_method_response" "greeter_rest_get_200" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id
  resource_id = aws_api_gateway_resource.greeter_rest_path.id
  http_method = aws_api_gateway_method.greeter_rest_get.http_method
  status_code = "200"

  response_models = {
    "application/json" = "Empty"
  }
}

resource "aws_api_gateway_integration_response" "greeter_rest_get_200" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id
  resource_id = aws_api_gateway_resource.greeter_rest_path.id
  http_method = aws_api_gateway_method.greeter_rest_get.http_method
  status_code = aws_api_gateway_method_response.greeter_rest_get_200.status_code

  response_templates = {
    "application/json" = "$input.path('$.body')"
  }

  depends_on = [aws_api_gateway_integration.greeter_rest_get]
}

resource "aws_api_gateway_method_response" "greeter_rest_get_500" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id
  resource_id = aws_api_gateway_resource.greeter_rest_path.id
  http_method = aws_api_gateway_method.greeter_rest_get.http_method
  status_code = "500"

  response_models = {
    "application/json" = "Error"
  }
}

# This is not a proxy integration, so without this mapping a crashed or timed-out Lambda is a 200 OK.
# https://docs.aws.amazon.com/apigateway/latest/developerguide/handle-errors-in-lambda-integration.html
resource "aws_api_gateway_integration_response" "greeter_rest_get_500" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id
  resource_id = aws_api_gateway_resource.greeter_rest_path.id
  http_method = aws_api_gateway_method.greeter_rest_get.http_method
  status_code = aws_api_gateway_method_response.greeter_rest_get_500.status_code

  # Matched against the Lambda's errorMessage, which only a failed run has. "." does not match a
  # newline, hence the alternative.
  selection_pattern = "(\\n|.)+"

  # A fixed message: the Lambda's own error and stack trace stay in its log group.
  response_templates = {
    "application/json" = jsonencode({ message = "Internal server error" })
  }

  depends_on = [aws_api_gateway_integration.greeter_rest_get]
}

resource "aws_api_gateway_deployment" "greeter_rest" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id

  triggers = {
    # Include configuration, not just IDs: template edits update integrations in place.
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.greeter_rest_path,
      aws_api_gateway_method.greeter_rest_get,
      aws_api_gateway_integration.greeter_rest_get,
      aws_api_gateway_method_response.greeter_rest_get_200,
      aws_api_gateway_integration_response.greeter_rest_get_200,
      aws_api_gateway_method_response.greeter_rest_get_500,
      aws_api_gateway_integration_response.greeter_rest_get_500,
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_api_gateway_stage" "greeter_rest_default" {
  deployment_id = aws_api_gateway_deployment.greeter_rest.id
  rest_api_id   = aws_api_gateway_rest_api.greeter_rest.id
  stage_name    = "default"
}

# The same limit for every method of the REST API's stage.
resource "aws_api_gateway_method_settings" "greeter_rest_throttle" {
  rest_api_id = aws_api_gateway_rest_api.greeter_rest.id
  stage_name  = aws_api_gateway_stage.greeter_rest_default.stage_name
  method_path = "*/*"

  settings {
    throttling_rate_limit  = var.api_rate_limit
    throttling_burst_limit = var.api_burst_limit
  }
}

resource "aws_lambda_permission" "allow_rest_api" {
  statement_id  = "AllowRestApiInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.greeter.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.greeter_rest.execution_arn}/*/*"
}
