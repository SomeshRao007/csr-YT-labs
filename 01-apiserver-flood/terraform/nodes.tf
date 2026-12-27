data "aws_ssm_parameter" "ubuntu" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_key_pair" "lab" {
  key_name   = "apiserver-flood"
  public_key = file(var.ssh_public_key_path)
}

locals {
  bootstrap        = "${path.module}/../bootstrap"
  monitor_ip       = cidrhost(aws_subnet.public.cidr_block, 5)
  control_plane_ip = cidrhost(aws_subnet.public.cidr_block, 10)
  worker_ips       = [for n in range(1, var.worker_count + 1) : cidrhost(aws_subnet.public.cidr_block, 10 + n)]

  monitor = {
    role           = "monitor"
    type           = var.monitor_type
    ip             = local.monitor_ip
    security_group = aws_security_group.monitor.id
    script = templatefile("${local.bootstrap}/monitor.sh.tftpl", {
      region               = var.region
      k8s_version          = var.k8s_version
      kubeconfig_parameter = aws_ssm_parameter.monitor_kubeconfig.name
      control_plane_ip     = local.control_plane_ip
      worker_ips           = local.worker_ips
      coredns_ips          = slice(local.worker_ips, 0, 2)
      dashboard            = file("${local.bootstrap}/dashboard.json")
      rules                = file("${local.bootstrap}/rules.yml")
    })
  }

  control_plane = {
    role           = "control-plane"
    type           = var.control_plane_type
    ip             = local.control_plane_ip
    security_group = aws_security_group.control_plane.id
    script = templatefile("${local.bootstrap}/control-plane.sh.tftpl", {
      region                 = var.region
      k8s_version            = var.k8s_version
      apiserver_memory_limit = var.apiserver_memory_limit
      coredns_memory_limit   = var.coredns_memory_limit
      join_parameter         = aws_ssm_parameter.join_command.name
      kubeconfig_parameter   = aws_ssm_parameter.monitor_kubeconfig.name
    })
  }

  workers = {
    for i, ip in local.worker_ips : "worker-${i + 1}" => {
      role           = "worker"
      type           = var.worker_type
      ip             = ip
      security_group = aws_security_group.workers.id
      script = templatefile("${local.bootstrap}/worker.sh.tftpl", {
        region         = var.region
        join_parameter = aws_ssm_parameter.join_command.name
        runs_coredns   = i < 2
      })
    }
  }

  cluster_nodes = {
    for name, node in merge({ control-plane = local.control_plane }, local.workers) : name => merge(node, {
      script = join("\n", [
        templatefile("${local.bootstrap}/common.sh.tftpl", { hostname = name, k8s_version = var.k8s_version }),
        node.script,
      ])
    })
  }
}

resource "aws_instance" "node" {
  for_each = merge({ monitor = local.monitor }, local.cluster_nodes)

  ami                    = data.aws_ssm_parameter.ubuntu.insecure_value
  instance_type          = each.value.type
  key_name               = aws_key_pair.lab.key_name
  subnet_id              = aws_subnet.public.id
  private_ip             = each.value.ip
  vpc_security_group_ids = [each.value.security_group]
  iam_instance_profile   = aws_iam_instance_profile.node[each.value.role].name

  user_data_base64            = base64gzip(each.value.script)
  user_data_replace_on_change = true

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 30
    encrypted   = true
  }

  tags = { Name = each.key }

  lifecycle {
    # A new Ubuntu image must not rebuild a running lab.
    ignore_changes = [ami]
  }

  depends_on = [
    aws_route_table_association.public,
    aws_vpc_security_group_egress_rule.all,
    aws_iam_role_policy.ssm,
  ]
}
