#!/bin/sh
# Passwall Pro installer / uninstaller (OpenWrt, opkg). Edit REPO to your GitHub raw URL.
# Usage: sh install.sh        -> asks what to do
#        sh install.sh 1      -> install      |  sh install.sh 2 -> remove completely
REPO="https://raw.githubusercontent.com/ArminKz79/passwall-pro/main"

do_install() {
echo "[1/5] Passwall + dependencies"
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
opkg remove dnsmasq; opkg install dnsmasq-full
for p in luci-app-passwall ipset ipt2socks iptables-mod-tproxy iptables-mod-socket iptables-mod-iprange iptables-mod-conntrack-extra kmod-ipt-nat xray-core iw; do opkg install $p; done
[ -f /etc/init.d/passwall ] || { echo "Passwall install failed"; exit 1; }
echo "[2/5] Iran direct lists"
cd /usr/share/passwall/rules/ && rm -f direct_ip direct_host
wget -q https://raw.githubusercontent.com/amirhosseinchoghaei/iran-iplist/main/direct_ip
wget -q https://raw.githubusercontent.com/amirhosseinchoghaei/iran-iplist/main/direct_host
G='passwall.@global[0]'
uci set $G.tcp_proxy_mode=proxy; uci set $G.udp_proxy_mode=proxy; uci set $G.remote_dns=8.8.4.4
uci set $G.dns_mode=udp; uci set $G.udp_node=tcp; uci set $G.enabled=0; uci set $G.localhost_proxy=1; uci commit passwall
uci set system.@system[0].zonename='Asia/Tehran'; uci set system.@system[0].timezone='<+0330>-3:30'; uci commit system
echo "[3/5] Panel files"
mkdir -p /www/wrtpanel/cgi-bin
wget -qO /www/wrtpanel/index.html $REPO/www/index.html
wget -qO /www/wrtpanel/cgi-bin/api $REPO/www/cgi-bin/api && chmod 755 /www/wrtpanel/cgi-bin/api
wget -qO /www/wrtpanel/vazirmatn.woff2 $REPO/www/vazirmatn.woff2
wget -qO /usr/bin/wp-collect $REPO/www/wp-collect && chmod 755 /usr/bin/wp-collect
echo "[4/5] Settings, per-device traffic counters, 1-minute collector (cron, no daemon)"
[ -f /etc/config/passwallpro ] || { touch /etc/config/passwallpro; uci set passwallpro.main=main; uci set passwallpro.main.wd=1; uci set passwallpro.main.ks=0; uci commit passwallpro; }
grep -q nf_conntrack_acct /etc/sysctl.conf || echo "net.netfilter.nf_conntrack_acct=1" >> /etc/sysctl.conf
sysctl -w net.netfilter.nf_conntrack_acct=1 >/dev/null 2>&1
grep -q wp-collect /etc/crontabs/root 2>/dev/null || echo "* * * * * /usr/bin/wp-collect" >> /etc/crontabs/root
/etc/init.d/cron enable; /etc/init.d/cron restart
echo "[5/5] Web server (port 8080, LAN only, max 2 concurrent requests to protect RAM)"
IP=$(uci get network.lan.ipaddr)
uci set uhttpd.wrt=uhttpd
uci set uhttpd.wrt.listen_http="$IP:8080"
uci set uhttpd.wrt.home=/www/wrtpanel
uci set uhttpd.wrt.cgi_prefix=/cgi-bin
uci set uhttpd.wrt.ubus_prefix=/ubus
uci set uhttpd.wrt.script_timeout=60
uci set uhttpd.wrt.max_requests=2
uci commit uhttpd; /etc/init.d/uhttpd restart
echo "Done: http://$IP:8080  (login: root + router password)"
}

do_uninstall() {
echo "[1/4] Stopping collector and web panel"
sed -i '/wp-collect/d' /etc/crontabs/root 2>/dev/null; /etc/init.d/cron restart >/dev/null 2>&1
uci -q delete uhttpd.wrt; uci commit uhttpd; /etc/init.d/uhttpd restart >/dev/null 2>&1
echo "[2/4] Removing settings created by the panel (guest WiFi, blocks, kill switch, subscriptions)"
for s in $(uci -q show firewall | sed -n 's/^firewall\.\(wb_[0-9a-f]*\|wp_ks\|wpg_[a-z]*\)=.*/\1/p'); do uci -q delete firewall.$s; done
for s in $(uci -q show passwall | sed -n "s/^passwall\.\(wd_[0-9a-f]*\|wp_guest\)=acl_rule$/\1/p; s/^passwall\.\([^.=]*\)\.remark='\(WRTPanel\|Passwall Pro\).*/\1/p"); do uci -q delete passwall.$s; done
HAD_GUEST=$(uci -q get wireless.wp_guest)
uci -q delete wireless.wp_guest; uci -q delete network.wpguest; uci -q delete dhcp.wpguest
uci commit firewall; uci commit passwall; uci commit wireless; uci commit network; uci commit dhcp
echo "[3/4] Removing files"
rm -rf /www/wrtpanel /usr/bin/wp-collect /tmp/wp /etc/config/passwallpro
sed -i '/nf_conntrack_acct/d' /etc/sysctl.conf 2>/dev/null
echo "[4/4] Reloading services"
/etc/init.d/firewall reload >/dev/null 2>&1; /etc/init.d/dnsmasq reload >/dev/null 2>&1
[ -n "$HAD_GUEST" ] && { ubus call network reload; wifi reload; } >/dev/null 2>&1
[ -f /etc/init.d/passwall ] && /etc/init.d/passwall restart >/dev/null 2>&1
echo "Passwall Pro removed completely."
echo "Note: Passwall and Xray packages were kept (remove with: opkg remove luci-app-passwall xray-core)."
echo "Note: if you turned IPv6 off from the panel, re-enable it in /etc/config/dhcp and network if needed."
}

CH="$1"
while :; do
  if [ -z "$CH" ]; then
    echo "=============================="
    echo "  Passwall Pro"
    echo "=============================="
    echo "1) Install Passwall Pro"
    echo "2) Remove it completely"
    printf "Choose 1 or 2: "
    { read CH </dev/tty; } 2>/dev/null || read CH
    ASKED=1
  fi
  case "$CH" in
    1) do_install; break;;
    2)
      if [ -n "$ASKED" ]; then
        printf "Everything will be removed. Type y to confirm: "
        { read A </dev/tty; } 2>/dev/null || read A
        case "$A" in y|Y) ;; *) echo "Cancelled."; exit 0;; esac
      fi
      do_uninstall; break;;
    *) echo "Invalid choice."; CH=;;
  esac
done
