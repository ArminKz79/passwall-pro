# WRTPanel
Lightweight Persian panel for OpenWrt + Passwall (uhttpd + shell CGI + one HTML file). Tested target: GL-AR300M16 (128MB RAM).

1. Upload this repo to GitHub (public).
2. On the router (SSH, internet required, ~12MB free flash):
   `wget -O /tmp/install.sh https://raw.githubusercontent.com/USER/REPO/main/install.sh && sh /tmp/install.sh https://raw.githubusercontent.com/USER/REPO/main`
3. Open `http://<router-ip>:8080`, login as root.
