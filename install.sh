#!/bin/sh
# WRTPanel installer (OpenWrt, opkg). Edit REPO to your GitHub raw URL.
# Usage: sh install.sh https://raw.githubusercontent.com/USER/REPO/main
REPO="${1:-${REPO:-https://raw.githubusercontent.com/YOURUSER/wrtpanel/main}}"
case "$REPO" in *YOURUSER*) echo "Pass your GitHub raw URL: sh install.sh https://raw.githubusercontent.com/USER/REPO/main"; exit 1;; esac
FREE=$(df /overlay 2>/dev/null | awk 'NR==2{print $4}'); [ "${FREE:-99999}" -lt 12000 ] && { echo "Not enough flash space (need ~12MB free on /overlay)"; exit 1; }
ping -c1 -W3 8.8.8.8 >/dev/null 2>&1 || { echo "Router has no internet"; exit 1; }
echo "[1/4] Passwall + dependencies"
opkg update
wget -qO /tmp/passwall.pub https://master.dl.sourceforge.net/project/openwrt-passwall-build/passwall.pub && opkg-key add /tmp/passwall.pub
read release arch <<EOT
$(. /etc/openwrt_release; echo ${DISTRIB_RELEASE%.*} $DISTRIB_ARCH)
EOT
: > /etc/opkg/customfeeds.conf
for f in passwall_luci passwall_packages passwall2; do
  echo "src/gz $f https://master.dl.sourceforge.net/project/openwrt-passwall-build/releases/packages-$release/$arch/$f" >> /etc/opkg/customfeeds.conf
done
opkg update
opkg list-installed | grep -q '^dnsmasq-full ' || { opkg remove dnsmasq; opkg install dnsmasq-full || opkg install dnsmasq; }
for p in luci-app-passwall ipset ipt2socks iptables-mod-tproxy iptables-mod-socket iptables-mod-iprange iptables-mod-conntrack-extra kmod-ipt-nat xray-core; do opkg install $p; done
[ -f /etc/init.d/passwall ] || { echo "Passwall install failed"; exit 1; }
echo "[2/4] Iran direct lists"
cd /usr/share/passwall/rules/ && rm -f direct_ip direct_host
wget -q https://raw.githubusercontent.com/amirhosseinchoghaei/iran-iplist/main/direct_ip
wget -q https://raw.githubusercontent.com/amirhosseinchoghaei/iran-iplist/main/direct_host
G='passwall.@global[0]'
uci set $G.tcp_proxy_mode=proxy; uci set $G.udp_proxy_mode=proxy; uci set $G.remote_dns=8.8.4.4
uci set $G.dns_mode=udp; uci set $G.udp_node=tcp; uci set $G.enabled=0; uci commit passwall
uci set system.@system[0].zonename='Asia/Tehran'; uci set system.@system[0].timezone='<+0330>-3:30'; uci commit system
echo "[3/4] Panel files"
mkdir -p /www/wrtpanel/cgi-bin
wget -qO /www/wrtpanel/index.html $REPO/www/index.html
wget -qO /www/wrtpanel/cgi-bin/api $REPO/www/cgi-bin/api && chmod 755 /www/wrtpanel/cgi-bin/api
wget -qO /usr/bin/wrt-watchdog $REPO/www/bin/wrt-watchdog && chmod 755 /usr/bin/wrt-watchdog
grep -q wrt-watchdog /etc/crontabs/root 2>/dev/null || echo '* * * * * /usr/bin/wrt-watchdog' >> /etc/crontabs/root
/etc/init.d/cron enable; /etc/init.d/cron restart
# limit Go (xray) memory use on 128MB RAM
grep -q GOGC /etc/profile || echo 'export GOGC=20 GOMEMLIMIT=40MiB' >> /etc/profile
# keep a free-RAM reserve and avoid OOM freezes
grep -q min_free_kbytes /etc/sysctl.conf || { echo 'vm.min_free_kbytes=4096' >> /etc/sysctl.conf; echo 'vm.vfs_cache_pressure=200' >> /etc/sysctl.conf; sysctl -p >/dev/null; }
echo "[4/4] Web server (port 8080, LAN only)"
IP=$(uci get network.lan.ipaddr)
uci set uhttpd.wrt=uhttpd
uci set uhttpd.wrt.listen_http="$IP:8080"
uci set uhttpd.wrt.home=/www/wrtpanel
uci set uhttpd.wrt.cgi_prefix=/cgi-bin
uci set uhttpd.wrt.ubus_prefix=/ubus
uci set uhttpd.wrt.script_timeout=60
uci set uhttpd.wrt.max_requests=2
uci set uhttpd.wrt.index_page=index.html
uci commit uhttpd; /etc/init.d/uhttpd restart
echo "Done: http://$IP:8080  (login: root + router password)"
