output "control_plane_ip" {
  description = "this points to control_plane/master ip "
  value       = aws_instance.control_plane.public_ip
}
output "worker_public_ips" {
  description = "this points to worker node ip "
  value       = aws_instance.worker[*].public_ip
}
output "ssh_private_key_path" {
  description = "this points to shh private key"
  value       = local_sensitive_file.private_key.filename
}
output "ssh_command_control_plane" {
  description = "this point to ssh control plane"
  value       = ("ssh -i ${local_sensitive_file.private_key.filename} ubuntu@${aws_instance.control_plane.public_ip}")
}

output "ssh_commands_workers" {
  description = "ips of worker nodes"
  value       = [for ip in aws_instance.worker[*].public_ip : "ssh -i ${local_sensitive_file.private_key.filename} ubuntu@${ip}"]
}

output "jenkins_public_ip" {
  description = "public ip of jenkins server"
  value       = aws_instance.jenkins.public_ip
}

output "ssh_command_jenkins" {
  description = "ssh command for jenkins"
  value       = "ssh -i ${local_sensitive_file.private_key.filename} ubuntu@${aws_instance.jenkins.public_ip}"
}