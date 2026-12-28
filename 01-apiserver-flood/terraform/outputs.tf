output "monitor_ssh" {
  value = "ssh -i ${trimsuffix(var.ssh_public_key_path, ".pub")} ubuntu@${aws_instance.node["monitor"].public_ip}"
}

# -i does not reach the jump host, so load the key first: ssh-add ~/.ssh/apiserver-flood
output "control_plane_ssh" {
  value = "ssh -J ubuntu@${aws_instance.node["monitor"].public_ip} ubuntu@${local.control_plane_ip}"
}

output "grafana_url" {
  value = "http://${aws_instance.node["monitor"].public_ip}:3000"
}
