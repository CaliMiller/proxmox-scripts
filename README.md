# proxmox-scripts

Install scripts for Proxmox VE that run on the [community-scripts](https://community-scripts.org/) engine, so they have the same menu: Default Install, Advanced Install, saved defaults and an `update` command inside the container.

These are not official community-scripts. The wizard says so when it starts; choose **Continue**.

## SillyTavern

Run this in a Proxmox node's shell:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/ct/sillytavern.sh)"
```

- **Defaults:** Debian 13, 2 cores, 2 GB RAM, 8 GB disk, port 8000
- **Access:** the container's own network only, with no login. Advanced Install can change the port, allow other addresses and add a login.
- **Settings and chats:** `/opt/sillytavern_data`, which updates leave alone
- **Update:** run `update` inside the container

## After Effects render farm

Send After Effects renders from a Mac to a Windows PC or VM. See [render-farm](render-farm/README.md).

## Layout

| Folder | Contents |
| --- | --- |
| `ct/` | Scripts you run on the Proxmox node |
| `install/` | What runs inside the new container |
| `render-farm/` | After Effects render worker and the Mac script that feeds it |
| `shared/` | Helpers used by every script here |
