resource "aws_security_group" "monitor" {
  name        = "apiserver-flood-monitor"
  description = "Monitor machine outside the cluster"
  vpc_id      = aws_vpc.lab.id
}

resource "aws_security_group" "control_plane" {
  name        = "apiserver-flood-control-plane"
  description = "Control plane node"
  vpc_id      = aws_vpc.lab.id
}

resource "aws_security_group" "workers" {
  name        = "apiserver-flood-workers"
  description = "Worker nodes"
  vpc_id      = aws_vpc.lab.id
}

locals {
  sg_monitor       = aws_security_group.monitor.id
  sg_control_plane = aws_security_group.control_plane.id
  sg_workers       = aws_security_group.workers.id

  internal_rules = {
    monitor_to_control_plane_ssh           = { from = local.sg_monitor, to = local.sg_control_plane, protocol = "tcp", port = 22 }
    monitor_to_control_plane_node_exporter = { from = local.sg_monitor, to = local.sg_control_plane, protocol = "tcp", port = 9100 }
    monitor_to_control_plane_apiserver     = { from = local.sg_monitor, to = local.sg_control_plane, protocol = "tcp", port = 6443 }
    monitor_to_control_plane_etcd          = { from = local.sg_monitor, to = local.sg_control_plane, protocol = "tcp", port = 2381 }

    monitor_to_workers_ssh           = { from = local.sg_monitor, to = local.sg_workers, protocol = "tcp", port = 22 }
    monitor_to_workers_node_exporter = { from = local.sg_monitor, to = local.sg_workers, protocol = "tcp", port = 9100 }
    monitor_to_workers_coredns       = { from = local.sg_monitor, to = local.sg_workers, protocol = "tcp", port = 9153 }
    monitor_to_workers_demo_app      = { from = local.sg_monitor, to = local.sg_workers, protocol = "tcp", port = 30080 }

    control_plane_to_workers_kubelet = { from = local.sg_control_plane, to = local.sg_workers, protocol = "tcp", port = 10250 }

    control_plane_to_workers_vxlan = { from = local.sg_control_plane, to = local.sg_workers, protocol = "udp", port = 4789 }
    workers_to_control_plane_vxlan = { from = local.sg_workers, to = local.sg_control_plane, protocol = "udp", port = 4789 }
    workers_to_workers_vxlan       = { from = local.sg_workers, to = local.sg_workers, protocol = "udp", port = 4789 }

    control_plane_to_workers_typha = { from = local.sg_control_plane, to = local.sg_workers, protocol = "tcp", port = 5473 }
    workers_to_control_plane_typha = { from = local.sg_workers, to = local.sg_control_plane, protocol = "tcp", port = 5473 }
    workers_to_workers_typha       = { from = local.sg_workers, to = local.sg_workers, protocol = "tcp", port = 5473 }
  }
}

resource "aws_vpc_security_group_ingress_rule" "internal" {
  for_each = local.internal_rules

  description                  = each.key
  security_group_id            = each.value.to
  referenced_security_group_id = each.value.from
  ip_protocol                  = each.value.protocol
  from_port                    = each.value.port
  to_port                      = each.value.port
}

# probes/recover.sh removes this rule. Connections that are already open survive that.
resource "aws_vpc_security_group_ingress_rule" "workers_to_apiserver" {
  description                  = "workers_to_apiserver"
  security_group_id            = local.sg_control_plane
  referenced_security_group_id = local.sg_workers
  ip_protocol                  = "tcp"
  from_port                    = 6443
  to_port                      = 6443
}

resource "aws_vpc_security_group_ingress_rule" "me_to_monitor" {
  for_each = { ssh = 22, grafana = 3000 }

  description       = "me_to_monitor_${each.key}"
  security_group_id = local.sg_monitor
  cidr_ipv4         = "${var.my_ip}/32"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
}

resource "aws_vpc_security_group_egress_rule" "all" {
  for_each = {
    monitor       = local.sg_monitor
    control_plane = local.sg_control_plane
    workers       = local.sg_workers
  }

  description       = "all_outbound"
  security_group_id = each.value
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
