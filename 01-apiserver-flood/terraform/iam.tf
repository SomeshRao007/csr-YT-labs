# value_wo keeps the real values, written later by the control plane, out of the Terraform state.
resource "aws_ssm_parameter" "join_command" {
  name             = "/apiserver-flood/join-command"
  type             = "SecureString"
  value_wo         = "pending"
  value_wo_version = 1
}

resource "aws_ssm_parameter" "monitor_kubeconfig" {
  name             = "/apiserver-flood/monitor-kubeconfig"
  type             = "SecureString"
  tier             = "Advanced"
  value_wo         = "pending"
  value_wo_version = 1
}

locals {
  ssm_access = {
    control-plane = {
      action     = "ssm:PutParameter"
      parameters = [aws_ssm_parameter.join_command.arn, aws_ssm_parameter.monitor_kubeconfig.arn]
    }
    worker = {
      action     = "ssm:GetParameter"
      parameters = [aws_ssm_parameter.join_command.arn]
    }
    monitor = {
      action     = "ssm:GetParameter"
      parameters = [aws_ssm_parameter.monitor_kubeconfig.arn]
    }
  }
}

resource "aws_iam_role" "node" {
  for_each = local.ssm_access

  name = "apiserver-flood-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "ssm" {
  for_each = local.ssm_access

  name = "ssm-parameters"
  role = aws_iam_role.node[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = each.value.action
      Resource = each.value.parameters
    }]
  })
}

resource "aws_iam_instance_profile" "node" {
  for_each = local.ssm_access

  name = "apiserver-flood-${each.key}"
  role = aws_iam_role.node[each.key].name
}
