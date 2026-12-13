#!/bin/bash

# Sets up mgmt-lease-watch, a small service that keeps the VM reachable through
# the Endpoint proxy after a live migration. Every cluster node gives the VM a
# different management address, but a move doesn't drop the link, so without this
# the VM keeps its old address until its lease runs out (up to an hour).
#
# The management gateway has the same IP address on every node and a different
# MAC address. Every 10 seconds the service compares that MAC address, and when it
# has changed it renews the lease of the management interface ($1), and only that.
#
# Safe to run again. Prints the reason and returns 1 when it can't be set up.
function install_mgmt_lease_watch() {
  local iface=$1 bin=/usr/local/sbin/mgmt-lease-watch unit=/etc/systemd/system/mgmt-lease-watch.service
  local ssh_ip tmp changed=0

  # SSH comes in through the proxy, so it must have reached this interface.
  ssh_ip=$(echo "$SSH_CONNECTION" | awk '{print $3}')
  if [ -n "$ssh_ip" ] && ! ip -4 -o addr show dev "$iface" | grep -qF " ${ssh_ip}/"; then
    echo "$iface is not the management interface"; return 1
  fi
  sudo -n true 2>/dev/null || { echo "the VM user has no passwordless sudo"; return 1; }
  systemctl is-active --quiet systemd-networkd 2>/dev/null || { echo "systemd-networkd is not running"; return 1; }
  networkctl --help 2>/dev/null | grep -qw reconfigure || { echo "this systemd-networkd can't renew a lease on request"; return 1; }
  sudo -n test -s "/run/systemd/netif/leases/$(cat "/sys/class/net/${iface}/ifindex")" \
    || { echo "systemd-networkd has no DHCP lease on $iface"; return 1; }

  tmp=$(mktemp -d) || { echo "no temporary directory"; return 1; }
  cat > "$tmp/bin" <<'WATCH'
#!/bin/bash
# Renews the management address after a live migration. Installed by the
# edge-cloudinit-utility-vm blueprint. Usage: mgmt-lease-watch <interface>
iface=$1
lease=/run/systemd/netif/leases/$(cat "/sys/class/net/${iface}/ifindex")
# In /run: it moves with the VM, survives a restart of this service, and is gone
# after a reboot, when the VM has a new lease anyway.
state=/run/mgmt-lease-watch.mac
gateway=""

gateway_mac() {
  ip neigh flush to "$gateway" dev "$iface" 2>/dev/null
  # Any packet to the gateway makes the kernel ask for its MAC address again.
  echo > "/dev/udp/${gateway}/9"
  sleep 1
  ip neigh show to "$gateway" dev "$iface" | sed -n 's/.*lladdr \([^ ]*\).*/\1/p'
}

while :; do
  server=$(sed -n 's/^SERVER_ADDRESS=//p' "$lease" 2>/dev/null)
  gateway=${server:-$gateway}
  if [ -n "$gateway" ]; then
    mac=$(gateway_mac 2>/dev/null)
    last=$(cat "$state" 2>/dev/null)
    if [ -n "$mac" ] && [ "$mac" != "$last" ]; then
      if [ -z "$last" ]; then
        echo "watching ${gateway} (${mac}) on ${iface}"
        echo "$mac" > "$state"
      else
        echo "gateway ${gateway} changed from ${last} to ${mac}: this VM has moved, renewing the address of ${iface}"
        networkctl reconfigure "$iface" && echo "$mac" > "$state"
      fi
    fi
  fi
  sleep 9
done
WATCH
  cat > "$tmp/unit" <<UNIT
[Unit]
Description=Renew the management address after a live migration
After=systemd-networkd.service

[Service]
ExecStart=${bin} ${iface}
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
  if ! sudo -n cmp -s "$tmp/bin" "$bin" || ! sudo -n cmp -s "$tmp/unit" "$unit"; then
    changed=1
    if ! { sudo -n install -D -m 755 "$tmp/bin" "$bin" && sudo -n install -D -m 644 "$tmp/unit" "$unit" \
           && sudo -n systemctl daemon-reload; } 2>/dev/null; then
      rm -rf "$tmp"; echo "could not write the service files"; return 1
    fi
  fi
  rm -rf "$tmp"
  sudo -n systemctl enable --quiet mgmt-lease-watch 2>/dev/null
  if [ $changed -eq 1 ] || ! systemctl is-active --quiet mgmt-lease-watch; then
    sudo -n systemctl restart mgmt-lease-watch 2>/dev/null
  fi
  systemctl is-active --quiet mgmt-lease-watch || { echo "the service did not start"; return 1; }
}

# Wait up to $2 seconds for an IP on interface $1; prints IP or empty string
function wait_for_ip() {
  local iface=$1
  local timeout=$2
  local ip=""
  until [ $timeout -le 0 ] || [ -n "$ip" ]; do
    ip=$(ip -4 a s "$iface" | awk '/inet/ {print $2}' | cut -d'/' -f1)
    [ -n "$ip" ] && break
    sleep 10
    timeout=$((timeout - 10))
  done
  echo "$ip"
}

# Waits up to $1 seconds until cloud-init has finished; prints "yes" or "no".
# keep_mgmt_nic.py restarts the VM after the install, which must not interrupt it.
function wait_for_cloud_init() {
  local timeout=$1
  command -v cloud-init >/dev/null 2>&1 || { echo yes; return; }
  while cloud-init status 2>/dev/null | grep -qE '^status: (running|not run|not started)'; do
    [ "$timeout" -le 0 ] && { echo no; return; }
    sleep 10
    timeout=$((timeout - 10))
  done
  echo yes
}

# Discover all enp*s0 interfaces in numeric order
mapfile -t ALL_IFACES < <(ls /sys/class/net/ | grep -E '^enp[0-9]+s0$' | sort -t 'p' -k2 -n)

PRIMARY_IFACE="${ALL_IFACES[0]}"                                       # enp1s0
MGMT_IFACE="${ALL_IFACES[-1]}"                                         # last = tap/mgmt
ADDITIONAL_IFACES=("${ALL_IFACES[@]:1:${#ALL_IFACES[@]}-2}")          # everything in between

# --- Primary NIC ---
VM_IP=$(wait_for_ip "$PRIMARY_IFACE" 30)
if [ -z "$VM_IP" ]; then
  ctx logger error "Timeout waiting for IP on primary interface ${PRIMARY_IFACE}."
  exit 1
fi
ctx logger info "Primary (${PRIMARY_IFACE}) IP: ${VM_IP}"

# --- Additional NICs ---
ADDITIONAL_ENTRIES=()
for iface in "${ADDITIONAL_IFACES[@]}"; do
  ip=$(ip -4 a s "$iface" | awk '/inet/ {print $2}' | cut -d'/' -f1)
  [ -z "$ip" ] && ip="N/A"
  ADDITIONAL_ENTRIES+=("${iface}:${ip}")
done

# A JSON list of "<iface>:<ip>", or "N/A" without additional NICs.
if [ ${#ADDITIONAL_ENTRIES[@]} -eq 0 ]; then
  ADD_NICS='"N/A"'
else
  RESULT=$(printf '"%s",' "${ADDITIONAL_ENTRIES[@]}")
  ADD_NICS="[${RESULT%,}]"
fi

# --- Management / Tap interface ---
TAP_IP="N/A"
if [ "$MGMT_IFACE" != "$PRIMARY_IFACE" ]; then
  TAP_IP=$(ip -4 a s "$MGMT_IFACE" | awk '/inet/ {print $2}' | cut -d'/' -f1)
  [ -z "$TAP_IP" ] && TAP_IP="N/A"
  ctx logger info "Tap interface (${MGMT_IFACE}) IP: ${TAP_IP}"

  # Never fails the operation: without the service the VM works the same until it moves.
  if REASON=$(install_mgmt_lease_watch "$MGMT_IFACE"); then
    ctx logger info "mgmt-lease-watch is running: the VM renews its management address after a move to another node"
  else
    ctx logger warning "mgmt-lease-watch is not set up (${REASON}). After a move to another cluster node, this VM may be out of reach through the proxy for up to an hour."
  fi
fi

CLOUD_INIT_FINISHED=$(wait_for_cloud_init 900)
ctx instance runtime-properties cloud_init_finished "$CLOUD_INIT_FINISHED"

# One top-level property holding the whole dict (ctx reads an argument that
# starts with @ as JSON). Nested writes (capabilities.vm_public_ip) are not
# saved when this runs as a deployment-update operation, so the IPs would go
# stale after an update.
ctx instance runtime-properties capabilities "@{\"vm_public_ip\": \"${VM_IP}\", \"vm_add_nics_ips\": ${ADD_NICS}, \"tap_ip\": \"${TAP_IP}\"}"
