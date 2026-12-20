# After Effects render farm

Collect a project on the Mac, send it, and a Windows PC renders it. The two sides only share a
folder on the NAS.

## Windows (the renderer)

1. Install After Effects, the same version as on the Mac, plus the same fonts and plugins. Open it
   once and sign in.
2. Make a folder on the NAS, such as `render-farm`, and open it in File Explorer so Windows
   remembers the login.
3. Start the worker in PowerShell:

   ```powershell
   powershell -ExecutionPolicy Bypass -File render-worker.ps1 -Root \\NAS\share\render-farm
   ```

Useful options:

| Option | What it does |
| --- | --- |
| `-Once` | Render what's waiting, then exit |
| `-TimeoutMinutes 60` | Give up on a stuck render sooner (the default is 240) |
| `-Mp4Template`, `-MovTemplate` | Output module template for each format |
| `-ShutdownAfterIdleMinutes 10` | Shut Windows down when there's nothing left. Only for a dedicated render VM |

The template names must match After Effects exactly: **Edit > Templates > Output Module**.

## Mac (the sender)

1. In After Effects, save the project, then choose **File > Dependencies > Collect Files**. Set
   **Collect Source Files** to **All**.
2. Connect to the NAS in Finder, then:

   ```bash
   ./send-render.sh "/path/to/Collected Folder" "Comp Name"        # MP4
   ./send-render.sh "/path/to/Collected Folder" "Comp Name" mov    # MOV
   ```

It asks for the render-farm folder the first time, waits for the render, then shows a notification.

Finished videos go to `done/`. Failed jobs go to `failed/` with `render-log.txt`. Both stay there
until you delete them.
