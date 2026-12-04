#!/bin/bash
# Runs once on each app VM at first boot (Oracle Linux 9).
dnf install -y nginx mysql
echo "<h1>App tier OK</h1><p>Served by $(hostname)</p>" > /usr/share/nginx/html/index.html
systemctl enable --now nginx
# Oracle Linux ships with firewalld on - open HTTP or the LB health check fails
firewall-cmd --permanent --add-service=http
firewall-cmd --reload
