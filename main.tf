provider "aws" {
  region = "us-east-1"
}

data "aws_subnets" "vpc_subnets" {
  filter {
    name   = "vpc-id"
    values = ["vpc-0b4e3ec247ede4cc9"]
  }
}

data "aws_ami" "amazon_linux" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --- Security Groups independientes ---
resource "aws_security_group" "mi_sg_elb_v_1" {
  name        = "mi-security-group-terraform-elb-v_1"
  description = "Security group para ALB HTTP 80"
  vpc_id      = "vpc-0b4e3ec247ede4cc9"

  tags = {
    Name = "mi-sg-elb-terraform-v_1"
  }
}

resource "aws_security_group" "mi_sg_ec2_v_1" {
  name        = "mi-security-group-terraform-ec2-v_1"
  description = "Security group para instancias EC2"
  vpc_id      = "vpc-0b4e3ec247ede4cc9"

  tags = {
    Name = "mi-sg-ec2-terraform-v_1"
  }
}

# --- Reglas SG ELB ---
resource "aws_vpc_security_group_ingress_rule" "entrada_http_elb" {
  security_group_id = aws_security_group.mi_sg_elb_v_1.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "salida_elb_a_ec2" {
  security_group_id            = aws_security_group.mi_sg_elb_v_1.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.mi_sg_ec2_v_1.id
}

# --- Reglas SG EC2 ---
resource "aws_vpc_security_group_ingress_rule" "entrada_http_desde_elb" {
  security_group_id            = aws_security_group.mi_sg_ec2_v_1.id
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.mi_sg_elb_v_1.id
}

resource "aws_vpc_security_group_ingress_rule" "entrada_ssh_ec2" {
  security_group_id = aws_security_group.mi_sg_ec2_v_1.id
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "salida_internet_ec2" {
  security_group_id = aws_security_group.mi_sg_ec2_v_1.id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- ALB, Target Group y Listener ---
resource "aws_lb" "mi_alb" {
  name               = "mi-alb-terraform-v-1"
  internal           = false
  load_balancer_type = "application"
  ip_address_type    = "ipv4"
  security_groups    = [aws_security_group.mi_sg_elb_v_1.id]
  subnets            = slice(data.aws_subnets.vpc_subnets.ids, 0, 3)

  tags = {
    Name = "mi-alb-balanceador"
  }
}

resource "aws_lb_target_group" "mi_target_group" {
  name                          = "mi-target-group-terraform-v-1"
  port                          = 80
  protocol                      = "HTTP"
  protocol_version              = "HTTP1"
  target_type                   = "instance"
  vpc_id                        = "vpc-0b4e3ec247ede4cc9"
  load_balancing_algorithm_type = "round_robin"

  health_check {
    enabled             = true
    protocol            = "HTTP"
    port                = "80"
    path                = "/health.html"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 2
    matcher             = "200"
  }

  tags = {
    Name = "mi-target-group-terraform-v-1"
  }
}

resource "aws_lb_listener" "mi_listener" {
  load_balancer_arn = aws_lb.mi_alb.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.mi_target_group.arn
  }
}

# --- Tres instancias EC2 en un único recurso ---
resource "aws_instance" "web" {
  count                  = 3
  ami                    = data.aws_ami.amazon_linux.id
  instance_type          = "t2.medium"
  subnet_id              = data.aws_subnets.vpc_subnets.ids[count.index]
  vpc_security_group_ids = [aws_security_group.mi_sg_ec2_v_1.id]

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -e
    dnf update -y
    dnf install -y httpd git

    rm -rf /tmp/aplicacion /var/www/html/*
    git clone https://github.com/edison-89/app-web-cloud.git /tmp/aplicacion
    cp -r /tmp/aplicacion/. /var/www/html/

    echo "OK" > /var/www/html/health.html
    chmod -R 755 /var/www/html

    systemctl enable --now httpd
    systemctl restart httpd
  EOF
  )

  tags = {
    Name = "EC2-${count.index + 1}"
  }

  depends_on = [aws_lb_listener.mi_listener]
}

resource "aws_lb_target_group_attachment" "web" {
  count            = length(aws_instance.web)
  target_group_arn = aws_lb_target_group.mi_target_group.arn
  target_id        = aws_instance.web[count.index].id
  port             = 80
}

output "dns_balanceador" {
  description = "URL base del balanceador para probar en el navegador"
  value       = "http://${aws_lb.mi_alb.dns_name}/"
}

output "health_check_url" {
  description = "URL del health check"
  value       = "http://${aws_lb.mi_alb.dns_name}/health.html"
}