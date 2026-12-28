# UPS shutdown

When the power goes out, the cluster shuts itself down safely before the Studio UPS runs dry, and starts again when the power comes back.

1. One node has the UPS's USB cable. It reads the UPS and tells the others.
2. When the power has been out too long, every node on the UPS shuts down its VMs and containers, then itself.
3. The node with the cable waits for the others and powers off last. Then it switches the UPS off, so everything starts again on its own when the power returns.

It uses [Network UPS Tools](https://networkupstools.org/) (NUT), which Proxmox and Synology both understand.

## Before you start

- **USB cable:** plug the UPS into any node that is always on Proxmox. Powerhouse is a poor choice while it sometimes starts Windows. Set up finds the cable by itself.
- **Power on after a power loss:** so the PCs start again when the UPS switches back on, change this once in each PC's BIOS:
  - HP EliteDesk: press F10 at start, then **Advanced > Power-On Options > After Power Loss: Power On**
  - Powerhouse (MSI): press Delete at start, then **Settings > Advanced > Power Management Setup > Restore after AC Power Loss: Power On**
- **NAS:** plug it into the UPS too, if you want it protected.

## Install

Run this in any node's shell:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/CaliMiller/proxmox-scripts/main/tools/ups-shutdown.sh)"
```

The menu has four choices:

| Choice | What it does |
| --- | --- |
| **Set up** | Asks which node has the cable, which nodes are on the UPS, when to shut down, how long each VM may take, whether the NAS listens and whether the UPS switches off at the end. Shows a summary before changing anything. Run it again any time to change something. |
| **Status** | Shows the battery, the minutes left and that every node is listening |
| **Fire drill** | Sends the real "shut down now" signal, but every node only writes down what it would do. Nothing turns off. |
| **Remove** | Stops it on every node and puts the original NUT settings back |

### When to shut down

- **After a set time on battery** (recommended, 3 minutes to start with): short outages don't shut anything down. Status shows how many minutes the battery has left, so you can pick a time well inside that.
- **At a battery percent** you pick
- **Only when the UPS says its battery is low**

The first two also start right away if the UPS reports a low battery first.

## The NAS

Set up's NAS question adds the one login Synology accepts. Then, in DSM:

1. **Control Panel > Hardware & Power > UPS**
2. Tick **Enable UPS support**
3. **UPS type:** Synology UPS server
4. **Network UPS server IP:** the address of the node with the USB cable
5. **Time before the system enters Safe Mode:** Until low battery, so it follows the cluster's signal
6. **Apply**
7. In **Hardware & Power > General**, tick **Restart automatically when power supply issue is fixed**

Status lists the NAS under "Also listening" once it's connected.

## Good to know

- **Logs:** each node writes what it did to `/var/log/rad-ups.log`. Status shows the last few lines.
- **Shutdown order:** each VM or container gets the time you chose, then it's forced off. The node with the cable waits for the others to go quiet (up to twice that time plus 3 minutes), and gives the NAS 90 seconds.
- **Windows on Powerhouse:** while Powerhouse runs Windows instead of Proxmox, it isn't protected. If it has the cable, nothing is.
- **Proxmox firewall:** if it's turned on, allow TCP port 3493 to the node with the cable.
- **Fire drill:** devices other than the nodes, like the NAS, are cut off from the UPS for about a minute, so they don't shut down for real. They reconnect by themselves.
- **Power back mid-shutdown:** the shutdown still finishes. The UPS then switches off and back on, so everything restarts. If the UPS doesn't switch off, the node with the cable restarts by itself after 15 minutes.
