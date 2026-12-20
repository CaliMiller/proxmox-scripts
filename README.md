# proxmox-scripts

Install scripts for Proxmox VE. Run each command in a Proxmox node's shell as root.

| App | What it is | Menu |
| --- | --- | --- |
| [SillyTavern](#sillytavern) | Chat interface for AI models | community-scripts |
| [Lighthouse Beacon](#lighthouse-beacon) | Daily headline videos for digital signage | Step-by-step questions |
| [Fast Dissem](#fast-dissem) | Posts YouTube videos and weather alerts to Bluesky and Mastodon | Step-by-step questions |
| [God's Eye View](#gods-eye-view) | Live 3D globe in the browser | Settings in the command |

Scripts marked **community-scripts** run on the [community-scripts](https://community-scripts.org/) engine, so they have the same menu: Default Install, Advanced Install, saved defaults and an `update` command inside the container. They are not official community-scripts. The wizard says so when it starts; choose **Continue**.

The others live in their apps' own repos and make the container themselves.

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
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/lighthouse-beacon/main/install/proxmox-lxc.sh)"
```

- **Defaults:** Debian 13 (12 on older Proxmox), 2 cores, 2 GB RAM, 8 GB disk, port 8080
- **Access:** no login until you set a password in `/etc/default/lighthouse-beacon`
- **Update**, from the node: `pct exec <CTID> -- bash -c 'cd /root/lighthouse-beacon-src && git pull && bash install/install.sh'`
- **Guide:** [lighthouse-beacon](https://github.com/CaliMiller/lighthouse-beacon#readme)

## Fast Dissem

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/FastDissem/main/deploy/proxmox-lxc.sh)"
```

- **Defaults:** newest Debian your node supports, 1 core, 512 MB RAM, 4 GB disk, port 8787
- **Access:** a password is made for you and shown at the end
- **Update**, from the node: `pct exec <CTID> -- bash /opt/fast_dissem/deploy/install.sh`
- **Guide:** [FastDissem](https://github.com/CaliMiller/FastDissem#readme)

## God's Eye View

An installer for [bilawalsidhu/gods-eye-view](https://github.com/bilawalsidhu/gods-eye-view), kept on my fork.

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/gods-eye-view/proxmox-lxc-installer/scripts/proxmox-lxc.sh)"
```

- **Defaults:** Debian 12, 2 cores, 2 GB RAM, 10 GB disk, port 4173. It shows a summary before changing anything.
- **Change a default** by putting it in front of the command, such as `CTID=210 DISK=20 bash -c ...`
- **Access:** no login, and anyone who can open it can use your API keys. Keep it on your home network.
- **Update**, from the node: `pct exec <CTID> -- /usr/local/bin/gev-update`
- **Guide:** [PROXMOX.md](https://github.com/CaliMiller/gods-eye-view/blob/proxmox-lxc-installer/docs/PROXMOX.md)

## After Effects render farm

Send After Effects renders from a Mac to a Windows PC or VM. See [render-farm](render-farm/README.md).

## Layout

| Folder | Contents |
| --- | --- |
| `ct/` | Scripts you run on the Proxmox node |
| `install/` | What runs inside the new container |
| `render-farm/` | After Effects render worker and the Mac script that feeds it |
| `shared/` | Helpers used by every script here |
