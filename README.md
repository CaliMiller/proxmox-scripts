# proxmox-scripts

Install scripts for Proxmox VE that run on the [community-scripts](https://community-scripts.org/) engine, so they have the same menu: Default Install, Advanced Install, saved defaults and an `update` command inside the container.

These are not official community-scripts. The wizard says so when it starts; choose **Continue**.

| App | What it is |
| --- | --- |
| [SillyTavern](#sillytavern) | Chat interface for AI models |
| [Lighthouse Beacon](#lighthouse-beacon) | Daily headline videos for digital signage |
| [Fast Dissem](#fast-dissem) | Posts YouTube videos and weather alerts to Bluesky and Mastodon |
| [God's Eye View](#gods-eye-view) | Live 3D globe in the browser |

**To install,** run an app's command in a Proxmox node's shell as root. **To update,** run `update` inside its container.

### Containers made by an older installer

Lighthouse Beacon, Fast Dissem and God's Eye View containers made before these scripts can switch over without reinstalling. Back up the container first, then run the app's command **inside the container** once:

```bash
pct enter <CTID>
apt update && apt install -y curl
# now paste the app's command from below
```

It updates the app, keeps its settings and data, and adds the `update` command for next time. Debian 12 containers are fine.

### If you changed an app's code

Updates keep your edits when they can, and stop without changing anything when they can't. To drop your edits and update anyway, run `var_discard_local=yes update`. A copy is saved in `/root` first.

## SillyTavern

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/ct/sillytavern.sh)"
```

- **Defaults:** Debian 13, 2 cores, 2 GB RAM, 8 GB disk, port 8000
- **Access:** the container's own network only, with no login. Advanced Install can change the port, allow other addresses and add a login.
- **Settings and chats:** `/opt/sillytavern_data`, which updates leave alone
- **Update:** run `update` inside the container

## Lighthouse Beacon

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/ct/lighthousebeacon.sh)"
```

- **Defaults:** Debian 13, 2 cores, 2 GB RAM, 8 GB disk, port 8080
- **Access:** no login. Advanced Install can change the port and set a password.
- **Settings and data:** `/var/lib/lighthouse-beacon`, which updates leave alone
- **Guide:** [lighthouse-beacon](https://github.com/CaliMiller/lighthouse-beacon#readme)

## Fast Dissem

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/ct/fastdissem.sh)"
```

- **Defaults:** Debian 13, 1 core, 512 MB RAM, 4 GB disk, port 8787
- **Access:** a password is made for you and shown at the end
- **Advanced Install** can change the port or choose the beta version. Updates stay on the version you chose.
- **Settings and history:** `/opt/fast_dissem/data`, which updates leave alone
- **Guide:** [FastDissem](https://github.com/CaliMiller/FastDissem#readme)

## God's Eye View

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/ct/godseyeview.sh)"
```

- **Defaults:** Debian 13, 2 cores, 2 GB RAM, 10 GB disk, port 4173
- **Access:** no login, and anyone who can open it can use your API keys. Keep it on your home network.
- **Advanced Install** can change the port, add host names and choose which of your devices may change the API keys
- **API keys:** `/opt/gods-eye-view/.env`, which updates leave alone
- **App:** [bilawalsidhu/gods-eye-view](https://github.com/bilawalsidhu/gods-eye-view)

## NAS backup

Automatic backups of the whole cluster to a NAS. Run it on one node:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/tools/nas-backup.sh)"
```

- **Set up** asks where, when, how many to keep and what to skip, then makes Proxmox backup jobs for every VM and container, including ones added later. It also saves each node's own settings.
- **Nodes take turns:** each one starts an hour after the one before it, or a gap you choose. After adding a node to the cluster, run Set up again.
- **Run** starts a full backup. **Status** shows the age of every backup. **Remove** stops the schedule and keeps the files.
- **Node settings** are saved in `host-backups/` on the NAS. They contain keys and passwords, so keep that share private.
- **Needs** the NAS added under Datacenter > Storage first

## UPS shutdown

Shuts the cluster down safely when the power goes out, and starts it again when the power returns. Run it on one node:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/tools/ups-shutdown.sh)"
```

- **Set up** finds the node with the UPS's USB cable, then asks which nodes are on the UPS, when to shut down and whether the NAS listens too
- **Order:** every node shuts down its VMs and containers, then itself. The node with the cable goes last and switches the UPS off.
- **Fire drill** practices a power cut without turning anything off. **Status** shows the battery and that every node is listening.
- **Guide:** [tools/ups-shutdown.md](tools/ups-shutdown.md), including the NAS and BIOS settings

## After Effects render farm

Send After Effects renders from a Mac to a Windows PC or VM. See [render-farm](render-farm/README.md).

## Layout

| Folder | Contents |
| --- | --- |
| `ct/` | Scripts you run on the Proxmox node |
| `install/` | What runs inside the new container |
| `render-farm/` | After Effects render worker and the Mac script that feeds it |
| `tools/` | Maintenance scripts you run on a Proxmox node |
| `shared/` | Helpers used by every script here |
