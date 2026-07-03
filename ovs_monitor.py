import subprocess
import json
import os
from datetime import datetime

def run_cmd(cmd):
    result = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    return result.stdout.strip()

def get_bridge_info():
    output = run_cmd("sudo ovs-vsctl show")
    return output

def get_ports():
    output = run_cmd("sudo ovs-vsctl list-ports br0")
    return output.strip().split('\n') if output else []

def get_port_vlan(port):
    tag = run_cmd(f"sudo ovs-vsctl get port {port} tag")
    trunks = run_cmd(f"sudo ovs-vsctl get port {port} trunks")
    return tag, trunks

def get_port_stats(port):
    rx = run_cmd(f"sudo ovs-vsctl get interface {port} statistics:rx_packets")
    tx = run_cmd(f"sudo ovs-vsctl get interface {port} statistics:tx_packets")
    return rx if rx else "0", tx if tx else "0"

def get_fdb():
    output = run_cmd("sudo ovs-appctl fdb/show br0")
    return output

def print_dashboard():
    os.system('clear')
    print("=" * 60)
    print("   OVS MULTI-TENANT NETWORK MONITOR")
    print(f"   {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    print("=" * 60)

    print("\n[BRIDGE: br0]")
    ports = get_ports()

    print(f"\n{'PORT':<20} {'VLAN/TRUNK':<20} {'RX PKTS':<12} {'TX PKTS':<12}")
    print("-" * 64)

    for port in ports:
        tag, trunks = get_port_vlan(port)
        rx, tx = get_port_stats(port)

        if tag and tag != '[]':
            vlan_info = f"ACCESS  VLAN {tag}"
        elif trunks and trunks != '[]':
            vlan_info = f"TRUNK   {trunks}"
        else:
            vlan_info = "UNTAGGED"

        print(f"{port:<20} {vlan_info:<20} {rx:<12} {tx:<12}")

    print("\n[MAC FORWARDING TABLE]")
    print("-" * 64)
    print(get_fdb())

    print("\n[TENANT ISOLATION STATUS]")
    print("-" * 64)
    tenants = {
        "tenantA": ("192.168.10.1", "192.168.10.2", "VLAN 10"),
        "tenantB": ("192.168.10.2", "192.168.10.3", "VLAN 20"),
        "tenantC": ("192.168.10.3", "192.168.10.1", "VLAN 30"),
    }
    for name, (src, dst, vlan) in tenants.items():
        result = run_cmd(
            f"sudo ip netns exec {name} ping -c 1 -W 1 {dst}"
        )
        status = "❌ ISOLATED (correct)" if "100% packet loss" in result else "⚠️  REACHABLE (check config)"
        print(f"  {name} ({vlan}) → cross-tenant ping: {status}")

    print("\n[GATEWAY REACHABILITY]")
    print("-" * 64)
    gw_tests = {
        "tenantA": ("192.168.10.14", "VLAN 10"),
        "tenantB": ("192.168.10.24", "VLAN 20"),
        "tenantC": ("192.168.10.34", "VLAN 30"),
    }
    for name, (gw_ip, vlan) in gw_tests.items():
        result = run_cmd(
            f"sudo ip netns exec {name} ping -c 1 -W 1 {gw_ip}"
        )
        status = "✅ REACHABLE (correct)" if "0% packet loss" in result else "❌ UNREACHABLE (check config)"
        print(f"  {name} ({vlan}) → gateway: {status}")

    print("\n" + "=" * 60)
    print("Press Ctrl+C to exit")
    print("=" * 60)

if __name__ == "__main__":
    try:
        while True:
            print_dashboard()
            import time
            time.sleep(10)
    except KeyboardInterrupt:
        print("\nMonitor stopped.")
