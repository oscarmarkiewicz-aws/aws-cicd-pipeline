output "alb_dns_name" {
  description = "Public DNS name of the ALB"
  value       = aws_lb.this.dns_name
}

output "ecr_repository_name" {
  description = "ECR repository for the API image"
  value       = aws_ecr_repository.this.name
}

output "cluster_name" {
  description = "ECS cluster"
  value       = aws_ecs_cluster.this.name
}

output "service_name" {
  description = "ECS service"
  value       = aws_ecs_service.this.name
}

output "task_family" {
  description = "Task definition family, rendered and deployed by the pipeline"
  value       = aws_ecs_task_definition.this.family
}

output "container_name" {
  description = "Container name in the task definition"
  value       = local.container_name
}
