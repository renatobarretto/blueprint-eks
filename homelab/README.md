# Homelab CLI

Baby Step 1: CLI simples para gerenciar o Proxmox via API, de qualquer lugar (via Cloudflare Tunnel).

## Configuração

```bash
export PVE_URL="https://proxmox.shadowops.com.br"
export PVE_TOKEN="renato@keycloak!cursor-agent=SEU-SECRET"
```

> O secret do token NUNCA deve ser commitado. Use variáveis de ambiente ou o Vault (LXC 102).

## Comandos

```bash
python3 proxmox.py status              # visão geral do node (CPU, RAM, uptime)
python3 proxmox.py list                # lista VMs e containers com recursos
python3 proxmox.py start 100           # inicia VM/container
python3 proxmox.py stop 100            # para (shutdown gracioso)
python3 proxmox.py restart 100         # reinicia
python3 proxmox.py snapshot 100 nome   # cria snapshot (nome opcional)
```

Sem dependências externas — só Python 3.10+ (stdlib pura).

## Próximos baby steps

1. ~~CLI básico~~ ✅
2. MCP Server (expor essas ferramentas para agentes de IA)
3. Expor ArgoCD/Grafana via tunnel (MCP GitOps + Observability)
4. Coordinator Agent no Cloudflare Workers
