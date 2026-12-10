FROM ubuntu:24.04

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      iptables conntrack isc-dhcp-server isc-dhcp-client iproute2 iputils-ping \
      net-tools tcpdump dnsutils procps \
 && rm -rf /var/lib/apt/lists/* \
 && touch /var/lib/dhcp/dhcpd.leases

COPY configs/resolv-hook /etc/dhcp/dhclient-enter-hooks.d/resolv-simple

CMD ["sleep", "infinity"]
