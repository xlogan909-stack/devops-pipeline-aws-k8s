data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }


}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

}

data "http" "my_ip" {
  url = "https://checkip.amazonaws.com"

}

locals {
  my_cidr = var.allowed_ssh_cidr != null ? var.allowed_ssh_cidr : "${chomp(data.http.my_ip.response_body)}/32"
}

resource "aws_security_group" "k8s_cluster" {
  name        = "${var.project_name}-sg"
  description = "Security group for self-hosted kubeadm cluster nodes"

  vpc_id = data.aws_vpc.default.id
  ingress {
    description = "ssh from admin ip only"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [local.my_cidr]

  }
  ingress {
    description = "all traffic between cluster nodes"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    self        = true
  }
  ingress {
    description     = "kube-api access from jenkins"
    from_port       = 6443
    to_port         = 6443
    protocol        = "tcp"
    security_groups = [aws_security_group.jenkins_sg.id]
  }
  ingress {
    description = "NodePort range for services (ingress-nginx, sonarqube, etc.)"
    from_port   = 30000
    to_port     = 32767
    protocol    = "tcp"
    cidr_blocks = [local.my_cidr]
  }
  ingress {
    description     = "sonarqube nodeport access from jenkins"
    from_port       = 30612
    to_port         = 30612
    protocol        = "tcp"
    security_groups = [aws_security_group.jenkins_sg.id]
  }
  ingress {
    description     = "ingress-nginx http nodeport access from jenkins (health check)"
    from_port       = 32641
    to_port         = 32641
    protocol        = "tcp"
    security_groups = [aws_security_group.jenkins_sg.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]

  }
}

resource "tls_private_key" "ssh" {
  algorithm = "RSA"
}

resource "local_sensitive_file" "private_key" {
  content         = tls_private_key.ssh.private_key_pem
  filename        = "${path.module}/generated/${var.project_name}-key.pem"
  file_permission = "0600"

}

resource "aws_key_pair" "generated" {
  key_name   = "${var.project_name}-key"
  public_key = tls_private_key.ssh.public_key_openssh
}

resource "aws_instance" "control_plane" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = data.aws_subnets.default.ids[0]
  vpc_security_group_ids      = [aws_security_group.k8s_cluster.id]
  key_name                    = aws_key_pair.generated.key_name
  associate_public_ip_address = true

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
  }
  tags = {
    Name = "${var.project_name}-control-plane"
    Role = "control-plane"
  }
}

resource "aws_instance" "worker" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = data.aws_subnets.default.ids[0]
  vpc_security_group_ids      = [aws_security_group.k8s_cluster.id]
  key_name                    = aws_key_pair.generated.key_name
  associate_public_ip_address = true
  count                       = var.worker_count

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
  }
  tags = {
    Name = "${var.project_name}-worker-${count.index + 1}"
    Role = "worker"
  }


}

resource "aws_instance" "worker_large" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.large_worker_instance_type
  subnet_id                   = data.aws_subnets.default.ids[0]
  vpc_security_group_ids      = [aws_security_group.k8s_cluster.id]
  key_name                    = aws_key_pair.generated.key_name
  associate_public_ip_address = true

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
  }
  tags = {
    Name = "${var.project_name}-worker-large"
    Role = "worker"
  }
}

