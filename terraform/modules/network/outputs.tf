output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.this.id
}

output "public_subnet_ids" {
  description = "PublicサブネットID一覧"
  value       = aws_subnet.public[*].id
}

output "app_subnet_ids" {
  description = "Private AppサブネットID一覧"
  value       = aws_subnet.app[*].id
}

output "db_subnet_ids" {
  description = "Private DBサブネットID一覧"
  value       = aws_subnet.db[*].id
}

output "nat_gateway_public_ips" {
  description = "NAT Gatewayに割り当てられたElastic IP一覧"
  value       = aws_eip.nat[*].public_ip
}

output "s3_endpoint_id" {
  description = "S3 Gateway Endpoint ID"
  value       = aws_vpc_endpoint.s3.id
}
