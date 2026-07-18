#!/usr/bin/env python3
"""
Homelab CLI - Baby Step 1
Gerencia o Proxmox via API (funciona de qualquer lugar via Cloudflare Tunnel).

Uso:
    export PVE_URL="https://proxmox.shadowops.com.br"
    export PVE_TOKEN="renato@keycloak!cursor-agent=SEU-SECRET"

    python3 proxmox.py status              # visão geral do node
    python3 proxmox.py list                # lista VMs e containers
    python3 proxmox.py start 100           # inicia VM/container
    python3 proxmox.py stop 100            # para VM/container
    python3 proxmox.py restart 100         # reinicia VM/container
    python3 proxmox.py snapshot 100 nome   # cria snapshot
"""

import json
import os
import ssl
import sys
import time
import urllib.request

PVE_URL = os.environ.get("PVE_URL", "").rstrip("/")
PVE_TOKEN = os.environ.get("PVE_TOKEN", "")
NODE = os.environ.get("PVE_NODE", "proxmox")

if not PVE_URL or not PVE_TOKEN:
    sys.exit("Erro: defina as variáveis PVE_URL e PVE_TOKEN (veja o cabeçalho do script)")

# O certificado do Proxmox é self-signed; o tunnel do Cloudflare já dá TLS válido,
# mas mantemos verificação desligada para funcionar também via IP local.
_ctx = ssl.create_default_context()
_ctx.check_hostname = False
_ctx.verify_mode = ssl.CERT_NONE


def api(method: str, path: str, data: dict | None = None) -> dict:
    url = f"{PVE_URL}/api2/json{path}"
    body = None
    if data is not None:
        body = "&".join(f"{k}={v}" for k, v in data.items()).encode()
    req = urllib.request.Request(url, data=body, method=method)
    req.add_header("Authorization", f"PVEAPIToken={PVE_TOKEN}")
    # O WAF do Cloudflare bloqueia o User-Agent padrão do Python (Python-urllib)
    req.add_header("User-Agent", "homelab-cli/1.0")
    with urllib.request.urlopen(req, context=_ctx, timeout=30) as resp:
        return json.loads(resp.read())["data"]


def find_vm(vmid: int) -> dict:
    for vm in api("GET", "/cluster/resources?type=vm"):
        if vm["vmid"] == vmid:
            return vm
    sys.exit(f"VM/container {vmid} não encontrado")


def wait_task(upid: str) -> None:
    upid_enc = urllib.request.quote(upid)
    while True:
        st = api("GET", f"/nodes/{NODE}/tasks/{upid_enc}/status")
        if st["status"] == "stopped":
            ok = st.get("exitstatus") == "OK"
            print("OK" if ok else f"FALHOU: {st.get('exitstatus')}")
            return
        time.sleep(1)


def gb(n: int) -> str:
    return f"{n / 1e9:.1f}GB"


def cmd_status() -> None:
    st = api("GET", f"/nodes/{NODE}/status")
    mem, cpu = st["memory"], st["cpuinfo"]
    print(f"Node:   {NODE} (PVE {api('GET', '/version')['version']})")
    print(f"CPU:    {st['cpu'] * 100:.1f}% de {cpu['cpus']} cores")
    print(f"RAM:    {gb(mem['used'])} / {gb(mem['total'])}")
    print(f"Uptime: {st['uptime'] / 3600:.1f}h  Load: {' '.join(st['loadavg'])}")


def cmd_list() -> None:
    vms = sorted(api("GET", "/cluster/resources?type=vm"), key=lambda v: v["vmid"])
    print(f"{'VMID':<6}{'NOME':<16}{'TIPO':<6}{'STATUS':<10}{'RAM':<16}{'CPU'}")
    for v in vms:
        ram = f"{gb(v['mem'])}/{gb(v['maxmem'])}" if v["status"] == "running" else "-"
        cpu = f"{v['cpu'] * 100:.1f}%" if v["status"] == "running" else "-"
        icon = "🟢" if v["status"] == "running" else "🔴"
        print(f"{v['vmid']:<6}{v['name']:<16}{v['type']:<6}{icon} {v['status']:<8}{ram:<16}{cpu}")


def cmd_power(action: str, vmid: int) -> None:
    vm = find_vm(vmid)
    kind = vm["type"]  # 'lxc' ou 'qemu'
    endpoint = {"start": "start", "stop": "shutdown", "restart": "reboot"}[action]
    print(f"{action} {kind} {vmid} ({vm['name']})... ", end="", flush=True)
    upid = api("POST", f"/nodes/{NODE}/{kind}/{vmid}/status/{endpoint}")
    wait_task(upid)


def cmd_snapshot(vmid: int, name: str) -> None:
    vm = find_vm(vmid)
    print(f"snapshot '{name}' de {vm['name']} ({vmid})... ", end="", flush=True)
    upid = api("POST", f"/nodes/{NODE}/{vm['type']}/{vmid}/snapshot", {"snapname": name})
    wait_task(upid)


def main() -> None:
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    cmd = args[0]
    if cmd == "status":
        cmd_status()
    elif cmd == "list":
        cmd_list()
    elif cmd in ("start", "stop", "restart"):
        cmd_power(cmd, int(args[1]))
    elif cmd == "snapshot":
        name = args[2] if len(args) > 2 else f"snap-{time.strftime('%Y%m%d-%H%M%S')}"
        cmd_snapshot(int(args[1]), name)
    else:
        sys.exit(f"Comando desconhecido: {cmd}\n{__doc__}")


if __name__ == "__main__":
    main()
