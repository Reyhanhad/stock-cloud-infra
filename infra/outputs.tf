output "instance_id" {
  value = aws_instance.app.id
}

output "aws_region" {
  value = var.aws_region
}

output "deploy_document" {
  value = aws_ssm_document.deploy.name
}

output "github_role_arn" {
  value = try(aws_iam_role.github[0].arn, null)
}
