# 🐳 Docker Network Manager

A lightweight, production-ready Bash utility to manage external Docker bridge networks with automatic IPAM (IP Address Management). It ensures your network configurations are persistent, documented, and free from subnet overlaps.

---

## 🚀 Key Features
- **Smart Subnet Allocation:** Automatically finds the next available `/24` block within your specified range (e.g., `172.30.x.x`).
- **Infrastructure as Code (Lite):** Keep your external network names in a simple text file, automatically sorted by subnet.
- **External-Only Auto-Sync:** Discovers unmanaged external bridge networks while ignoring dynamic networks created by Docker Compose.
- **Live Status Dashboard:** Displays all networks (`EXTERNAL` and `DYNAMIC`), their IP ranges, online/offline state, and attached containers.
- **Safe Operations:**
  - Interactive confirmation for bulk deletions.
  - ShellCheck-validated code (Strict Mode: `set -euo pipefail`).
  - Non-interactive mode support (via `FORCE=true`).

## 🛠 Installation & Setup
1. **Clone the repo** (or add the code to your admin toolbox).
2. **Create the config file:**
   ```bash
   cp docker-network-manager.conf.example docker-network-manager.conf
   # OR
   cat <<EOF> docker-network-manager.conf
   NET_FILE="./dnm-networks.txt"
   LOG_FILE="./dnm-networks.log"
   BASE_NET="172.30"
   START_OCTET=0
   END_OCTET=255
   EOF
   ```
3. **Make the script executable:**
   ```bash
   chmod +x docker-network-manager.sh
   ```

## 📖 Usage Examples
1. **Check live status (networks & containers):**
   ```bash
   ./docker-network-manager.sh info
   ```
   Example:  
   ![Status Preview](assets/status-screen-new.png)

2. **Sync existing external networks:**
   ```bash
   ./docker-network-manager.sh sync
   ```
   *(Adds untracked external bridge networks to `dnm-networks.txt` and sorts them by subnet. Dynamic Compose networks are ignored.)*

3. **Provision networks:**
   - **From file:** Add network names to `dnm-networks.txt` and run:
     ```bash
     ./docker-network-manager.sh create
     ```
   - **Single network:**
     ```bash
     ./docker-network-manager.sh create br-project-alpha
     ```

4. **Decommission networks:**
   - **Remove and cleanup:**
     ```bash
     ./docker-network-manager.sh delete br-project-alpha
     ```
   - **Purge all (from file):**
     ```bash
     ./docker-network-manager.sh delete
     ```

### ⚠️ IMPORTANT
> **Interface Name Limit:** Linux has a **15-character** limit for network interface names. Ensure your Docker network names stay within this limit to maintain consistent bridge naming.

## 🧩 Native OS Integration
Unlike standard Docker networks that create cryptic interface names (e.g., `br-837d9f...`), this manager assigns the actual network name to the Linux bridge interface.

This allows you to:
- Monitor traffic per-network using standard tools (`tcpdump -i br-test1`).
- Create persistent firewall rules (`iptables`/`nftables`) targeting specific bridges.
- Easily identify networks in `ip addr` or `ifconfig` output.

Example:  
![OS Integration Preview](assets/ip-a-test.png)

## 📊 Summary Table of Commands
| Command | Short | Argument | Description |
| :--- | :--- | :--- | :--- |
| `create` | `c` | `[name]` | Provisions external network(s) and updates config file. |
| `delete` | `d` | `[name]` | Removes network(s) from Docker and config file. |
| `sync` | `s` | `-` | Syncs active external Docker networks with config file and sorts by subnet. |
| `status` | `st` | `-` | Displays live table of `EXTERNAL` and `DYNAMIC` networks with attached containers. |
| `info` | `i` | `-` | Displays current configuration summary and usage help. |

## ⚙️ Configuration Variables
| Variable | Default | Description |
| :--- | :--- | :--- |
| `BASE_NET` | `172.30` | The first two octets of your managed pool. |
| `START_OCTET` | `0` | Starting range for the 3rd octet. |
| `END_OCTET` | `255` | Ending range for the 3rd octet. |
| `NET_FILE` | `./dnm-networks.txt` | File where external network names are stored. |
| `LOG_FILE` | `./dnm-networks.log` | File where script operations are logged. |
| `FORCE` | `false` | Env var (`FORCE=true`) to skip confirmation prompts on bulk delete. |

---

### ⚖️ License
MIT [LICENSE](https://github.com/andsyrovatko/s4k-admin-toolbox/blob/main/LICENSE). Free to use and modify.
