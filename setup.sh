#!/bin/bash
# =============================================================================
# Multi-Tenant Network Isolation — Automated Setup Script
# Author: Ankush N R | NMIT Bengaluru | NCA Certified
# =============================================================================
# This script sets up the full multi-tenant network isolation environment
# using Open vSwitch and Docker on WSL2 Ubuntu.
#
# Prerequisites:
#   - WSL2 Ubuntu 24.04
#   - Docker Engine (native, NOT Docker Desktop)
#   - Open vSwitch installed (sudo apt install openvswitch-switch -y)
#
# Usage:
#   chmod +x setup.sh
#   sudo bash setup.sh
# =============================================================================

set -e  # Exit immediately on any error

# ── Colors for output ──────────────────────────────────────────────────────
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

log()   { echo -e "${GREEN}[+]${NC} $1"; }
info()  { echo -e "${BLUE}[*]${NC} $1"; }
warn()  { echo -e "${YELLOW}[!]${NC} $1"; }
error() { echo -e "${RED}[✗]${NC} $1"; exit 1; }

echo ""
echo "============================================================"
echo "   Multi-Tenant Network Isolation — Setup Script"
echo "   Open vSwitch + Docker | WSL2 Ubuntu"
echo "============================================================"
echo ""

# ── Check running as root ──────────────────────────────────────────────────
if [ "$EUID" -ne 0 ]; then
  error "Please run as root: sudo bash setup.sh"
fi

# ── Step 1: Start OVS ─────────────────────────────────────────────────────
info "Starting Open vSwitch..."
service openvswitch-switch start || true
sleep 1
ovs-vsctl show > /dev/null 2>&1 || error "OVS daemon not responding. Is openvswitch-switch installed?"
log "OVS is running (version: $(ovs-vsctl --version | head -1 | awk '{print $4}'))"

# ── Step 2: Start Docker ───────────────────────────────────────────────────
info "Starting Docker daemon..."
service docker start || true
sleep 2
docker info > /dev/null 2>&1 || error "Docker daemon not responding. Is Docker Engine installed?"
log "Docker is running (version: $(docker --version | awk '{print $3}' | tr -d ','))"

# ── Step 3: Clean up any previous run ─────────────────────────────────────
info "Cleaning up any previous setup..."

# Remove containers if they exist
for name in tenantA tenantB tenantC gateway; do
  docker rm -f $name > /dev/null 2>&1 || true
done

# Remove OVS bridge if it exists
ovs-vsctl del-br br0 > /dev/null 2>&1 || true

# Remove old namespace links
for name in tenantA tenantB tenantC gateway; do
  rm -f /var/run/netns/$name
done

# Remove old veth pairs
for veth in vethA-host vethB-host vethC-host vethGW-host; do
  ip link del $veth > /dev/null 2>&1 || true
done

log "Cleanup complete"

# ── Step 4: Create OVS bridge ─────────────────────────────────────────────
info "Creating OVS bridge br0..."
ovs-vsctl add-br br0
log "Bridge br0 created"

# ── Step 5: Create tenant containers ──────────────────────────────────────
info "Creating tenant containers (using Alpine Linux)..."
docker run -dit --name tenantA --network none alpine sh > /dev/null
docker run -dit --name tenantB --network none alpine sh > /dev/null
docker run -dit --name tenantC --network none alpine sh > /dev/null
docker run -dit --name gateway --network none alpine sh > /dev/null
log "4 containers created: tenantA, tenantB, tenantC, gateway"

# ── Step 6: Wire containers to OVS ────────────────────────────────────────
info "Wiring containers to OVS bridge via veth pairs..."

mkdir -p /var/run/netns

wire_container() {
  local NAME=$1
  local VETH_HOST=$2
  local VETH_NS=$3
  local IP=$4

  # Get PID
  PID=$(docker inspect -f '{{.State.Pid}}' $NAME)

  # Link namespace
  ln -sfT /proc/$PID/ns/net /var/run/netns/$NAME

  # Create veth pair
  ip link add $VETH_HOST type veth peer name $VETH_NS

  # Move container-side into namespace
  ip link set $VETH_NS netns $PID

  # Bring up host side
  ip link set $VETH_HOST up

  # Attach host side to OVS
  ovs-vsctl add-port br0 $VETH_HOST

  # Configure container side
  ip netns exec $NAME ip link set lo up
  ip netns exec $NAME ip link set $VETH_NS up
  ip netns exec $NAME ip addr add $IP/24 dev $VETH_NS

  log "  $NAME → $VETH_HOST → br0 (IP: $IP)"
}

wire_container tenantA vethA-host vethA-ns 192.168.10.1
wire_container tenantB vethB-host vethB-ns 192.168.10.2
wire_container tenantC vethC-host vethC-ns 192.168.10.3
wire_container gateway vethGW-host vethGW-ns 192.168.10.4

log "All containers wired to br0"

# ── Step 7: Apply VLAN tags ────────────────────────────────────────────────
info "Applying VLAN tags for tenant isolation..."
ovs-vsctl set port vethA-host tag=10
ovs-vsctl set port vethB-host tag=20
ovs-vsctl set port vethC-host tag=30
ovs-vsctl set port vethGW-host trunks=10,20,30
log "VLAN tags applied: tenantA=10, tenantB=20, tenantC=30, gateway=trunk(10,20,30)"

# ── Step 8: Configure gateway VLAN sub-interfaces ─────────────────────────
info "Configuring gateway VLAN sub-interfaces..."

# Remove flat IP
ip netns exec gateway ip addr del 192.168.10.4/24 dev vethGW-ns 2>/dev/null || true

# Create VLAN sub-interfaces
ip netns exec gateway ip link add link vethGW-ns name vethGW-ns.10 type vlan id 10
ip netns exec gateway ip link add link vethGW-ns name vethGW-ns.20 type vlan id 20
ip netns exec gateway ip link add link vethGW-ns name vethGW-ns.30 type vlan id 30

# Bring up sub-interfaces
ip netns exec gateway ip link set vethGW-ns.10 up
ip netns exec gateway ip link set vethGW-ns.20 up
ip netns exec gateway ip link set vethGW-ns.30 up

# Assign IPs (last octet hints at VLAN number)
ip netns exec gateway ip addr add 192.168.10.14/24 dev vethGW-ns.10
ip netns exec gateway ip addr add 192.168.10.24/24 dev vethGW-ns.20
ip netns exec gateway ip addr add 192.168.10.34/24 dev vethGW-ns.30

log "Gateway sub-interfaces: .10→192.168.10.14, .20→192.168.10.24, .30→192.168.10.34"

# ── Step 9: Fix gateway reply path (policy-based routing) ─────────────────
info "Configuring policy-based routing on gateway..."

# Create per-VLAN routing tables
ip netns exec gateway ip route add 192.168.10.0/24 dev vethGW-ns.10 src 192.168.10.14 table 10
ip netns exec gateway ip route add 192.168.10.0/24 dev vethGW-ns.20 src 192.168.10.24 table 20
ip netns exec gateway ip route add 192.168.10.0/24 dev vethGW-ns.30 src 192.168.10.34 table 30

# Add source-IP based routing rules
ip netns exec gateway ip rule add from 192.168.10.14 table 10
ip netns exec gateway ip rule add from 192.168.10.24 table 20
ip netns exec gateway ip rule add from 192.168.10.34 table 30

log "Policy-based routing configured"

# ── Step 10: Verify setup ──────────────────────────────────────────────────
echo ""
echo "============================================================"
echo "   VERIFICATION — Running Proof Matrix Tests"
echo "============================================================"
echo ""

PASS=0
FAIL=0

run_test() {
  local DESC=$1
  local NS=$2
  local TARGET=$3
  local EXPECT_FAIL=$4  # 1 = expect failure (isolation), 0 = expect success

  RESULT=$(ip netns exec $NS ping -c 1 -W 1 $TARGET 2>/dev/null)

  if echo "$RESULT" | grep -q "100% packet loss"; then
    if [ "$EXPECT_FAIL" = "1" ]; then
      echo -e "  ${GREEN}❌ ISOLATED (correct)${NC}  $DESC"
      PASS=$((PASS + 1))
    else
      echo -e "  ${RED}✗  UNREACHABLE (unexpected)${NC}  $DESC"
      FAIL=$((FAIL + 1))
    fi
  else
    if [ "$EXPECT_FAIL" = "0" ]; then
      echo -e "  ${GREEN}✅ REACHABLE (correct)${NC}   $DESC"
      PASS=$((PASS + 1))
    else
      echo -e "  ${RED}✗  NOT ISOLATED (unexpected)${NC}  $DESC"
      FAIL=$((FAIL + 1))
    fi
  fi
}

echo "  [Isolation Tests — should be BLOCKED]"
run_test "tenantA → tenantB" tenantA 192.168.10.2 1
run_test "tenantB → tenantC" tenantB 192.168.10.3 1
run_test "tenantC → tenantA" tenantC 192.168.10.1 1

echo ""
echo "  [Gateway Tests — should be REACHABLE]"
run_test "tenantA → gateway" tenantA 192.168.10.14 0
run_test "tenantB → gateway" tenantB 192.168.10.24 0
run_test "tenantC → gateway" tenantC 192.168.10.34 0

echo ""
echo "============================================================"
echo "  Results: $PASS/6 passed"
if [ "$FAIL" -eq 0 ]; then
  echo -e "  ${GREEN}All tests passed — setup complete!${NC}"
else
  echo -e "  ${RED}$FAIL test(s) failed — check configuration${NC}"
fi
echo "============================================================"
echo ""
echo "  OVS Bridge State:"
ovs-vsctl show
echo ""
echo "  To run the monitoring dashboard:"
echo "  sudo python3 ovs_monitor.py"
echo ""
