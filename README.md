<div align="center">
  <img src="banner.png" alt="ReimaginedOS ISO Builder" width="800">

  <p>
    <a href="https://github.com/cr1mix/ReimaginedOS-ISO-Builder/releases">
      <img src="https://img.shields.io/badge/RELEASE-1.0.5-E5484D?style=for-the-badge&logo=windows11&logoColor=white" alt="Release 1.0.5">
    </a>
    <img src="https://img.shields.io/badge/WINDOWS-11%20PRO-0d0d10?style=for-the-badge&logo=windows11&logoColor=white" alt="Windows 11 Pro">
    <img src="https://img.shields.io/badge/ARCH-AMD64-E5484D?style=for-the-badge" alt="Architecture">
    <img src="https://img.shields.io/badge/PRICE-FREE-0d0d10?style=for-the-badge" alt="Free">
    <a href="https://discord.gg/NjkgT7vXBb">
      <img src="https://img.shields.io/badge/Discord-ReimaginedOS-0d0d10?style=for-the-badge&logo=discord&logoColor=white&labelColor=E5484D" alt="Discord">
    </a>
    <a href="https://reimaginedos-iso.pages.dev">
      <img src="https://img.shields.io/badge/Site-reimaginedos--iso.pages.dev-0d0d10?style=for-the-badge&logo=cloudflare&logoColor=E5484D" alt="Site">
    </a>
  </p>
</div>

---

<div align="center">

<table align="center" width="85%">
<tr>
<td width="65%" align="center">

<h2>Windows, reimagined. As an ISO.</h2>

The ISO Builder makes a <strong>ReimaginedOS</strong> ISO on your own PC.

<br>

It downloads Windows from Microsoft, checks it,
and turns it into the edition you pick.
The Windows you're using now isn't changed.

<br>

<strong>Balanced · Extreme · Baremetal · Custom</strong>

</td>
<td width="35%" align="center">

<img src="images/logo.png" width="180" alt="ReimaginedOS">

</td>
</tr>
</table>

</div>

---

## Editions

| | Balanced | Extreme | Baremetal |
|---|:---:|:---:|:---:|
| | <img src="images/balanced.jpg" width="220" alt="Balanced"> | <img src="images/extreme.jpg" width="220" alt="Extreme"> | <img src="images/baremetal.jpg" width="220" alt="Baremetal"> |
| **For** | Almost everyone | Experienced users | Old and weak PCs |
| **ISO size** | 5.2 GB | 2.9 GB | 1.9 GB |
| **Idle RAM** | ~1.5 GB | ~0.9 GB | ~0.9 GB |
| **Idle processes** | ~66 | ~49 | ~41 |
| **Windows Update** | Yes | No | No |
| **Defender** | Yes | No | No |

<sub>The ISO size of Balanced is from build 26300.9457, those of Extreme and Baremetal are from build 26300.10251. Idle figures are from build 26300.9457 in a virtual machine with 4 GB of RAM.</sub>

> [!NOTE]
> **Balanced is the best choice for most people.**

> [!WARNING]
> **Extreme and Baremetal are not for beginners.** They have no Windows Update, no Defender and no recovery partition. Pick them only if you can fix Windows yourself.

---

## Meet the app

<p align="center">
  <img src="images/app-editions.png" width="700" alt="Choosing an edition in the ISO Builder">
</p>

Pick an edition and a Windows version. The app does the rest: download, check, build.

---

## Make it your own

<p align="center">
  <img src="images/app-custom.png" width="700" alt="Choosing options for a Custom ISO">
</p>

**Custom** starts from Balanced or Extreme. You choose the apps, settings, wallpaper and account name.

> [!IMPORTANT]
> A Custom ISO is not an official edition. There is no support for it, and I'm not responsible for bugs in it.

---

## Your PC

Before the build, the app can put a few things from this PC into the ISO. All of it is optional.

- **Keyboard, region and time zone**, so Windows starts with yours
- **Network and storage drivers**, so Wi-Fi works right away and Windows Setup finds a drive that needs an Intel RST or RAID driver
- **Your own driver folder**

---

## After installing

**Post Install** is on the desktop, and on Balanced and Extreme also in the ToolBox. It checks your PC and shows what is still open: missing drivers, the graphics driver, Bluetooth and printing if they are off, the refresh rate, BIOS settings such as XMP, the runtimes games need, activation and a restore point. Skip whatever you don't need.

---

## Before you start

- Windows 11 or Windows 10 22H2, 64-bit
- About 45 GB of free space on an NTFS drive, or 70 GB if the files come from Microsoft's update servers
- 8 GB of RAM. With more than 10 GB free, building is faster
- A USB stick of 8 GB or more, and a backup of the drive you'll install to

---

## Getting started

1. Download `ReimaginedOS-ISO-Builder-1.0.5.zip` from the [1.0.5 release](https://github.com/cr1mix/ReimaginedOS-ISO-Builder/releases/tag/1.0.5) and extract all of it.
2. Start `ReimaginedOS ISO Builder.exe`.
3. Pick an edition and a Windows version, check the **Your PC** page, then press **Build the ISO**. It takes 30 to 60 minutes, or up to 90 when little memory is free.
4. Put the ISO on a USB stick with [Rufus](https://rufus.ie) (untick its Windows customisation options) or [Ventoy](https://www.ventoy.net).
5. Start the PC from the stick and install.
6. On the new desktop, open **Post Install**. It lists what is left to do on your PC, in the right order.

Something broke on Balanced, Extreme or Baremetal? Tell me on [Discord](https://discord.gg/NjkgT7vXBb).

---

## Windows versions

| Choice | Where it comes from |
|---|---|
| **26H2, build 26300.9457** (recommended) | Microsoft's download page, checked against its SHA-256 |
| **Newest build** | Microsoft's Media Creation Tool files, checked against Microsoft's list |
| **24H2, build 26100.4349** | Microsoft's Media Creation Tool files |
| **Windows 10 22H2, build 19045.3803** | Also a Media Creation Tool file. For PCs that can't run Windows 11: Microsoft ended free security updates for Windows 10 in October 2025 |
| **My own ISO** | An original Microsoft ISO: Windows 11 24H2, 25H2 or 26H2, or Windows 10 22H2. 64-bit, English (United States), with Pro inside. Windows 11 23H2 and older don't work |

If Microsoft takes build 26300.9457 off its download page, the app gets the same build from Microsoft's update servers.

You need your own Windows license to activate it.

---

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

---

## Source

| Folder | What's in it |
|---|---|
| [`src/app`](src/app) | The app |
| [`src/engine`](src/engine) | The scripts that build the image |
| [`src/payload`](src/payload) | What goes into the image |
| [`src/sources`](src/sources) | Source of the shell, apps, first-start setup and splash screens |
| [`src/licenses`](src/licenses) | License texts |

`src/release.ps1` builds the app and makes the release zip. It needs the .NET SDK.

---

## License

There are two, and they cover different things.

| Part | License |
|---|---|
| ISO Builder, the scripts that make the ISO, ISO settings, artwork | [ReimaginedOS ISO Builder License](LICENSE) |
| ToolBox, shell, apps, first-start setup, splash and warning screens, playbook | [GPLv3 or later](src/sources/LICENSE) |

> [!CAUTION]
> **You may not use the ISO Builder's code to make your own ISO.** You may not change the ISO Builder or customize it with other software. An ISO with this code may only be built with the ReimaginedOS ISO Builder.

The GPLv3 parts are open source: you can use, change and share them. Their source is in [`src/sources`](src/sources), in the [ToolBox repository](https://github.com/cr1mix/reimaginedOS_toolbox) and in the [playbook repository](https://github.com/cr1mix/ReimaginedOS).

Parts made by other people keep their own licenses, listed in [THIRD-PARTY.md](THIRD-PARTY.md). Not affiliated with Microsoft.

---

## Links

<p align="center">
  <a href="https://reimaginedos-iso.pages.dev/">
    <img src="https://img.shields.io/badge/Website-222222?style=flat-square&logo=google-chrome&logoColor=white" alt="Website">
  </a>
  <a href="https://github.com/cr1mix/ReimaginedOS">
    <img src="https://img.shields.io/badge/Playbook-E5484D?style=flat-square&logo=github&logoColor=white" alt="ReimaginedOS playbook">
  </a>
  <a href="https://discord.gg/NjkgT7vXBb">
    <img src="https://img.shields.io/badge/Discord-5865F2?style=flat-square&logo=discord&logoColor=white" alt="Discord">
  </a>
  <a href="https://tiktok.com/@cr1mix">
    <img src="https://img.shields.io/badge/TikTok-000000?style=flat-square&logo=tiktok&logoColor=white" alt="TikTok">
  </a>
  <a href="https://github.com/cr1mix">
    <img src="https://img.shields.io/badge/GitHub-cr1mix-181717?style=flat-square&logo=github&logoColor=white" alt="GitHub">
  </a>
</p>

---

<br>

<p align="center">
  <img src="https://avatars.githubusercontent.com/u/220206221?v=4" width="170" height="170" alt="𝕮𝖗1𝖒𝖎𝖝">
</p>

<h2 align="center">𝕮𝖗1𝖒𝖎𝖝</h2>

<p align="center">
  <sub>Creator of ReimaginedOS :3</sub>
</p>

<br>

<p align="center">
  © 2026 𝕮𝖗1𝖒𝖎𝖝 · ReimaginedOS
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Windows%2C-REIMAGINED-E5484D?style=for-the-badge" alt="Windows, Reimagined">
  <br>
  <sub>Windows, <strong>Reimagined</strong>.</sub>
</p>
