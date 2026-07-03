# Multi-Tenant Network Isolation using Open vSwitch and Docker

A hands-on networking project simulating multi-tenant network isolation using **Open vSwitch (OVS)**, **Docker containers**, and **Linux network namespaces** on WSL2 Ubuntu — directly mirroring the concepts behind Nutanix AHV and Flow networking in hyperconverged infrastructure.

---

## Project Overview

In real cloud and enterprise environments, multiple customers or departments share the same physical hardware — but must remain completely isolated from each other at the network level. This project simulates exactly that scenario:

- 3 tenant containers (tenantA, tenantB, tenantC) share one virtual switch
- VLAN tagging enforces strict L2 isolation between tenants
- A shared gateway (trunk port) is accessible by all tenants individually
- A Python monitoring script provides a live SDN-style dashboard

---

## Architecture

```
Windows 11 (Host)
└── WSL2 (Ubuntu 24.04)
      ├── Open vSwitch Bridge (br0)
      │     ├── vethA-host  [ACCESS, VLAN 10] ──── tenantA (192.168.10.1)
      │     ├── vethB-host  [ACCESS, VLAN 20] ──── tenantB (192.168.10.2)
      │     ├── vethC-host  [ACCESS, VLAN 30] ──── tenantC (192.168.10.3)
      │     └── vethGW-host [TRUNK, VLANs 10+20+30]
      │                          ├── vethGW-ns.10 (192.168.10.14)
      │                          ├── vethGW-ns.20 (192.168.10.24)
      │                          └── vethGW-ns.30 (192.168.10.34)
      └── Python Monitor (ovs_monitor.py)
```

---

## Proof Matrix

| Test | Direction | Result |
|---|---|---|
| Cross-tenant ping | tenantA → tenantB | ❌ BLOCKED (VLAN isolation) |
| Cross-tenant ping | tenantB → tenantC | ❌ BLOCKED (VLAN isolation) |
| Cross-tenant ping | tenantC → tenantA | ❌ BLOCKED (VLAN isolation) |
| Gateway reachability | tenantA → gateway (.14) | ✅ REACHABLE |
| Gateway reachability | tenantB → gateway (.24) | ✅ REACHABLE |
| Gateway reachability | tenantC → gateway (.34) | ✅ REACHABLE |

---

## Tech Stack

| Technology | Role |
|---|---|
| Open vSwitch (OVS) 3.3.4 | Virtual switch / bridge |
| Docker Engine 29.6.1 | Container runtime for tenant simulation |
| Alpine Linux | Lightweight container image for tenants |
| Linux veth pairs | Virtual ethernet cables wiring containers to OVS |
| Linux network namespaces | Per-container isolated network stacks |
| VLAN 802.1Q tagging | L2 traffic isolation between tenants |
| OVS trunk port | Multi-VLAN access for shared gateway |
| VLAN sub-interfaces | Per-VLAN listener on gateway interface |
| Policy-based routing (ip rule) | Fix for gateway reply path (overlapping subnets) |
| Python 3 + subprocess | OVS monitoring dashboard / SDN script |
| WSL2 (Ubuntu 24.04) | Linux environment on Windows |

---

## Prerequisites

- Windows 10/11 with WSL2 enabled
- Ubuntu 24.04 on WSL2
- Docker Engine (native, not Docker Desktop)
- Open vSwitch

---

## Setup Instructions

### 1. Install dependencies

```bash
sudo apt update
sudo apt install openvswitch-switch -y
sudo apt install tcpdump -y
```

### 2. Install Docker Engine (native)

```bash
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh
```

### 3. Start OVS and verify

```bash
sudo service openvswitch-switch start
sudo ovs-vsctl show
```

### 4. Create the OVS bridge

```bash
sudo ovs-vsctl add-br br0
```

### 5. Create tenant + gateway containers

```bash
docker run -dit --name tenantA --network none alpine sh
docker run -dit --name tenantB --network none alpine sh
docker run -dit --name tenantC --network none alpine sh
docker run -dit --name gateway --network none alpine sh
```

### 6. Wire each container to OVS (repeat per tenant)

```bash
# Get PID
PID=$(docker inspect -f '{{.State.Pid}}' tenantA)

# Link namespace
sudo mkdir -p /var/run/netns
sudo ln -sfT /proc/$PID/ns/net /var/run/netns/tenantA

# Create and wire veth pair
sudo ip link add vethA-host type veth peer name vethA-ns
sudo ip link set vethA-ns netns $PID
sudo ip link set vethA-host up
sudo ovs-vsctl add-port br0 vethA-host

# Assign IP inside container
sudo ip netns exec tenantA ip link set lo up
sudo ip netns exec tenantA ip link set vethA-ns up
sudo ip netns exec tenantA ip addr add 192.168.10.1/24 dev vethA-ns
```

Repeat for tenantB (192.168.10.2), tenantC (192.168.10.3), gateway (192.168.10.4).

### 7. Apply VLAN tags

```bash
sudo ovs-vsctl set port vethA-host tag=10
sudo ovs-vsctl set port vethB-host tag=20
sudo ovs-vsctl set port vethC-host tag=30
sudo ovs-vsctl set port vethGW-host trunks=10,20,30
```

### 8. Configure gateway VLAN sub-interfaces

```bash
# Remove flat IP
sudo ip netns exec gateway ip addr del 192.168.10.4/24 dev vethGW-ns

# Create sub-interfaces
sudo ip netns exec gateway ip link add link vethGW-ns name vethGW-ns.10 type vlan id 10
sudo ip netns exec gateway ip link add link vethGW-ns name vethGW-ns.20 type vlan id 20
sudo ip netns exec gateway ip link add link vethGW-ns name vethGW-ns.30 type vlan id 30

# Bring up and assign IPs
sudo ip netns exec gateway ip link set vethGW-ns.10 up
sudo ip netns exec gateway ip link set vethGW-ns.20 up
sudo ip netns exec gateway ip link set vethGW-ns.30 up
sudo ip netns exec gateway ip addr add 192.168.10.14/24 dev vethGW-ns.10
sudo ip netns exec gateway ip addr add 192.168.10.24/24 dev vethGW-ns.20
sudo ip netns exec gateway ip addr add 192.168.10.34/24 dev vethGW-ns.30
```

### 9. Fix gateway reply path (policy-based routing)

```bash
sudo ip netns exec gateway ip route add 192.168.10.0/24 dev vethGW-ns.10 src 192.168.10.14 table 10
sudo ip netns exec gateway ip route add 192.168.10.0/24 dev vethGW-ns.20 src 192.168.10.24 table 20
sudo ip netns exec gateway ip route add 192.168.10.0/24 dev vethGW-ns.30 src 192.168.10.34 table 30
sudo ip netns exec gateway ip rule add from 192.168.10.14 table 10
sudo ip netns exec gateway ip rule add from 192.168.10.24 table 20
sudo ip netns exec gateway ip rule add from 192.168.10.34 table 30
```

### 10. Run the monitoring dashboard

```bash
sudo python3 ovs_monitor.py
```

---

## Key Concepts

**VLAN (Virtual LAN):** Tags traffic with a number so a switch treats it as a separate logical network, even on shared hardware.

**Access port:** Switch port locked to exactly one VLAN — used for tenant ports.

**Trunk port:** Switch port carrying multiple VLANs simultaneously — used for the shared gateway.

**veth pair:** A virtual ethernet cable with two ends — one inside a container, one plugged into OVS.

**Policy-based routing:** Routing decisions based on the source IP of a packet, used here to ensure gateway replies go back through the correct VLAN interface.

**SDN (Software Defined Networking):** Controlling network behaviour through software — the Python monitor script demonstrates this principle.

---

## Relevance to Nutanix

Nutanix AHV (their native hypervisor) uses Open vSwitch internally for VM networking. Nutanix Flow (their micro-segmentation product) enforces network policies at the virtual switch level — conceptually identical to the VLAN isolation implemented in this project. This project provides hands-on familiarity with the exact networking layer that Nutanix builds its platform on.

---

## Author

Ankush N R — 3rd Year ISE, NMIT Bengaluru (NCA Certified)
