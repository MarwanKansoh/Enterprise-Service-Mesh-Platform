terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

variable "regions" {
  default = ["us-west-2", "us-east-1", "eu-west-1"]
}

variable "cluster_name" {
  default = "mesh-cluster"
}

locals {
  common_tags = {
    Environment = "production"
    Project     = "enterprise-mesh"
    ManagedBy   = "terraform"
  }
}

module "eks_clusters" {
  for_each = toset(var.regions)
  source   = "./modules/eks"
  
  region       = each.value
  cluster_name = "${var.cluster_name}-${each.value}"
  
  vpc_cidr = {
    "us-west-2" = "10.0.0.0/16"
    "us-east-1" = "10.1.0.0/16"
    "eu-west-1" = "10.2.0.0/16"
  }[each.value]
  
  tags = local.common_tags
}

# Cross-region VPC peering for mesh federation
resource "aws_vpc_peering_connection" "cross_region" {
  for_each = {
    for pair in [
      ["us-west-2", "us-east-1"],
      ["us-west-2", "eu-west-1"],
      ["us-east-1", "eu-west-1"]
    ] : "${pair[0]}-${pair[1]}" => pair
  }
  
  vpc_id      = module.eks_clusters[each.value[0]].vpc_id
  peer_vpc_id = module.eks_clusters[each.value[1]].vpc_id
  peer_region = each.value[1]
  
  tags = merge(local.common_tags, {
    Name = "mesh-peering-${each.key}"
  })
}

# Route53 private hosted zone for service discovery
resource "aws_route53_zone" "mesh_internal" {
  name = "mesh.internal"
  
  dynamic "vpc" {
    for_each = var.regions
    content {
      vpc_id     = module.eks_clusters[vpc.value].vpc_id
      vpc_region = vpc.value
    }
  }
  
  tags = local.common_tags
}

output "cluster_endpoints" {
  value = {
    for region, cluster in module.eks_clusters : region => cluster.endpoint
  }
}