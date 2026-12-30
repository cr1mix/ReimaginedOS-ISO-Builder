# ReimaginedOS ISO Builder

Builds a ReimaginedOS ISO on your own PC. The app downloads Windows from Microsoft, checks it, and turns it into the edition you pick. No modified Windows files are shared here.

## Editions

| | Balanced | Extreme | Baremetal |
|---|---|---|---|
| ISO size | 5.2 GB | 2.9 GB | 1.9 GB |
| Idle RAM | ~1.5 GB | ~0.9 GB | ~0.9 GB |
| Idle processes | ~66 | ~49 | ~41 |
| Windows Update | Yes | No | No |
| Defender | Yes | No | No |

The ISO size of Balanced is from build 26300.9457, those of Extreme and Baremetal are from build 26300.10251. Idle figures are from build 26300.9457, installed in a virtual machine with 4 GB of RAM.

**Extreme and Baremetal are not for beginners.** They have no Windows Update, no Defender and no recovery partition. Pick them only if you can fix Windows yourself.

### Custom

Start from Balanced or Extreme and choose the apps, settings, wallpaper and account name yourself. With Extreme as the start there are fewer options, because its desktop doesn't use those parts.

Windows then calls itself a Custom ISO. **There is no support for custom ISOs, and I'm not responsible for bugs in them.** The app, the ISO and the first start all say so.

## What you need

- Windows 11 or Windows 10 22H2, 64-bit
- About 45 GB of free space on an NTFS drive, or 70 GB when the files come from the update servers
- 8 GB of RAM. With 10 GB free, the app can use the faster compression
- Administrator permission, only while the image is being built

## How to use it

1. Extract the whole zip.
2. Start `ReimaginedOS ISO Builder.exe`.
3. Pick an edition, or Custom and your options, then a Windows version. The app downloads the file from Microsoft.
4. On **Your PC**, choose what the ISO takes over from this PC: keyboard, region and time zone, network and storage drivers, or your own driver folder. All of it is optional.
5. Press **Build the ISO** and wait 30 to 60 minutes. With less than 10 GB of RAM free it can take up to 90 minutes.
6. Put the ISO on a USB stick with Rufus (untick its Windows customisation options) or Ventoy.
7. After installing, open **Post Install** on the desktop. It lists what is left to do on your PC, such as drivers, the refresh rate and game runtimes. Every step is optional.

## Windows versions

| Choice | Where it comes from |
|---|---|
| 26H2, build 26300.9457 (recommended) | The ISO on Microsoft's download page, checked against its SHA-256 |
| Newest build | The ESD that Microsoft's Media Creation Tool uses, checked against Microsoft's own list |
| 24H2, build 26100.4349 | The Media Creation Tool ESD for 24H2 |
| Windows 10 22H2, build 19045.3803 | The Media Creation Tool ESD for Windows 10. For PCs that can't run Windows 11: Microsoft ended free security updates for Windows 10 in October 2025 |
| My own ISO | An original Microsoft ISO: Windows 11 24H2, 25H2 or 26H2, or Windows 10 22H2. 64-bit, English (United States), with Pro inside. Windows 11 23H2 and older don't work |

I tested this release with 26300.9457 (Balanced) and 26300.10251 (all three editions).

If Microsoft's page no longer offers build 26300.9457, the app gets the same build from Microsoft's update servers instead (UUP). It asks api.uupdump.net for the links, and every file has to match the SHA-256 list in `payload\uup`. This takes longer to download and build.

## If it doesn't build

| What you see | What to do |
|---|---|
| "Windows did not give the ISO a drive letter" | That was version 1.0.0. Get the newest version, it doesn't mount the ISO anymore |
| Your ISO is too old | Use Windows 11 24H2, 25H2 or 26H2, or Windows 10 22H2, or let the app download one. Windows 11 21H2 to 23H2 don't work |
| DISM or another tool is missing | Press **Download and install**. The app gets Microsoft's free tools and installs them for you |
| "robocopy failed (16)" | The build folder has a space in its name. Fixed in 1.0.2, so get the newest version |
| Someone has already changed this ISO | Use an ISO that comes straight from Microsoft, not one made by someone else or by the builder |
| Something on this PC blocked the build | Restart the PC, pause the antivirus and build again |
| The builder's own files are missing or damaged | Extract the whole zip again to a new folder, not inside OneDrive |

## Is my Windows changed?

No. The engine mounts a copy of the image in the work folder and edits only that. Registry changes go into the image's own registry files, which are loaded under `OFFLINE_` names, and the engine stops if a change points anywhere else. The work folder is deleted when the build ends.

## Folders

| Folder | What's in it |
|---|---|
| `engine` | The PowerShell scripts that build the image |
| `payload` | What goes into the image: tools, settings, artwork |
| `sources` | Source code of the ReimaginedOS programs in `payload`, under GPLv3 |
| `licenses` | GPLv3 and the licenses of the parts I didn't write |

## License

There are two, and they cover different things.

**The ISO Builder, the scripts that make the ISO, the ISO settings and the artwork: ReimaginedOS ISO Builder License.** See [LICENSE](LICENSE). In short:

- You may use the app to build ReimaginedOS ISOs, with the options it offers.
- You may not use this code to make your own ISO, with or without changes.
- You may not change the app or customize it with other software.
- An ISO that contains this code may only be built with the ReimaginedOS ISO Builder.

**The programs inside the ISO (ToolBox, shell, apps, first-start setup, splash and warning screens) and the playbook: GPLv3 or later.** Their source is in `sources` and in the [ReimaginedOS repository](https://github.com/cr1mix/ReimaginedOS). You can use, change and share those under the GPL.

Parts made by other people keep their own licenses, listed in [THIRD-PARTY.md](THIRD-PARTY.md).

Made by cr1mix. Not affiliated with Microsoft. You need your own Windows license.
