---
layout: post
title: "Googlebook OS Apps Lab Architecture"
date: 2026-12-24 00:00 +0800
tags: [android, googlebook, linux, linuxd, lion, wayland, wlroots, gfxstream, mesa, ptrace, selinux, ai-assist]
mermaid: true
unnumbered_sections: true
---

Googlebook OS Apps Lab (`com.google.android.desktop.lion`, internal names `linuxhub`, `linuxd`, and `guestrun`) does not use AVF, `crosvm`, or a guest kernel. Unlike `VmTerminalAppGoogle`, it runs Debian 13 (`trixie/slim`) directly on Android 17 inside `untrusted_app`.

The OS image only preinstalls a 421 KiB updater (`com.google.android.desktop.lion.updater`) under `/product/priv-app/`. When enabled, it fetches `https://www.gstatic.com/android/desktop_lion/manifests/stable/manifest.json` and silently installs the 18.7 MiB runtime APK.

Everything below comes from static inspection of the `ASUS Googlebook 14` (`lapis-user`) December 2026 recovery image (`17068098_CL3B.260622.301.R2`), its updater APK, the downloaded Apps Lab APK, and the guest sources shipped inside `assets/guest-overlay/`.

## Artifacts

| Artifact | Origin / Path | Version / Metadata | SHA-256 |
| --- | --- | --- | --- |
| `recovery.zip` | `dl.google.com/device/recovery/lapis-user/17068098/recovery.zip` | `17068098_CL3B.260622.301.R2`, `arsp-26Q3-desktop-release`, Android 17 (SDK 37 / 37.1) | `05758c150b8b3192abb08cee8251a549c2fa5ecd9dab6e1233fd6462c5f322a4` |
| `android-desktop_signed_recovery_image.bin` | Extracted from `recovery.zip` (17.8 GiB) | Kernel `6.18.21-android17-5-gfd96145aca67-ab16943297`, patch `2026-12-01` | `4ebb1dcd08863e8583458ed86c47f24264b1cf88d22dbdbe898801ce26b942f1` |
| `GooglebookAppLabsUpdater.apk` | `product_a/priv-app/GooglebookAppLabsUpdater/` | `com.google.android.desktop.lion.updater`, `versionCode=1`, 431,461 B, min/target SDK `36` | `1d7f018361561adba4ad1c20facef3a3fb84ec9de1b93b6a41501c3f7e234d92` |
| `stable/manifest.json` | `www.gstatic.com/android/desktop_lion/manifests/stable/manifest.json` | `schema_version=1`, 2 signed candidates | `1fb174b0dd93d49f144c2e1ad72b273f77e75626731296e46c55cf85761bfe54` |
| `GooglebookAppLabs.apk` | `dl.google.com/android/desktop_lion/apk/06249c.../GooglebookAppLabs.apk` | `com.google.android.desktop.lion`, `versionCode=104678375`, `0.1.1046783756`, 19,589,205 B, min/target SDK `36` | `06249c6b4b03c561bc77434d4b6f5e8fb5316cae766dac9dfb4356eea3bd79ae` |
| `assets/bridge/template.apk` | Inside `GooglebookAppLabs.apk` | Template v25 (`com.google.android.linuxhub.bridge.tmpl...`) | `8e0d115b29e78d9d9afc2d49954ac22cc0d16f929782f376cca20179f055fa78` |
| `desktop-services.jar` | `system_a/system/framework/` | System server desktop extensions (6.7 MiB) | `a2ff0d22265ae85962c4bf03263d7e0388bb03ff4fdfb890c970dac7283a9df0` |
| `vendor.google.libraries.desktop.serviceability.jar` | `system_a/system/framework/` | Shared library (47 KiB) | `5e4d4c6336e18a3228b4ac4960ea5ecddcc556865d530db7a7094903f62695ba` |

Updater, Apps Lab, and unpatched `template.apk` share Google key `74:15:D4:B1:7D:A6:7F:20:58:10:EB:28:04:84:AF:F5:56:C8:BD:3D:B2:7C:96:D5:18:6B:23:F6:33:E6:4F:99`. It differs from the platform key (`CN=test`, `06:EA:AB:60:...`) used by `framework-res.apk`, `SettingsGoogle.apk`, and `SystemUITitan.apk`, and from Nexus Launcher (`A8:6B:DB:05:...`).

`stable/manifest.json` lists two `versionCode=104678375` candidates: `7415d4b1...` (matched by `lapis`) and `8101af4e...`. The updater drops any candidate whose signer SHA-256 differs from its own certificate.

## Architecture

Apps Lab splits across three Android packages (privileged updater, `untrusted_app` Hub, and per-app Bridge APKs) plus Debian 13 userspace on the host kernel:

```mermaid
flowchart TB
    subgraph OS["Googlebook OS (Android 17, Linux 6.18.21 Host Kernel)"]
        Settings["Settings -> System -> Googlebook Labs"]
        Updater["GooglebookAppLabsUpdater (/product/priv-app, INSTALL/DELETE_PACKAGES)"]
        DPGS["DesktopPermissionGrantService (desktop-services.jar)"]
        Init["init.common.rc (phantom monitor off, setrlimit nproc 8192)"]
        Kernel["Host Kernel (proc_mem.force_override=ptrace, ia32_emulation=false)"]
        IntelDRM["/dev/dri/renderD128 (Intel, untrusted_app_all rw)"]
    end

    subgraph Hub["com.google.android.desktop.lion (untrusted_app)"]
        UI["LinuxHubActivity / LinuxAppActivity / LinuxDebInstallActivity"]
        HostSvc["LinuxdHostService (FGS specialUse|camera|microphone, liblinuxd_host.so)"]
        GfxSvc["GfxstreamHostService (:gfxstream, liblinuxd_gfxstream.so)"]
        Slots["LinuxSlot0..31Service (:linux_app_0..31)"]
        Providers["LinuxDocumentsProvider / ClipShare / BugReport / Network / ScreenCapture"]
        Factory["Bridge Factory (eea.java + eed.java, AndroidKeyStore EC key)"]
    end

    subgraph Bridge["Per-App Bridge APKs (on-device signed)"]
        BridgeAPK["com.google.android.linuxhub.bridge.APP (Launcher, Window, File/URL)"]
    end

    subgraph Guest["Debian 13 (trixie/slim) Userspace"]
        Guestrun["libguestrun.so + static-PIE libguestrun_loader.so (ptrace / seccomp / Landlock)"]
        Comp["linuxd-compositor (wlroots-0.18 headless + XWayland)"]
        Shim["liblinuxd_sysvipc.so (LD_PRELOAD: SysV IPC, DRM/DRI3, V4L2, USB)"]
        Daemons["D-Bus / PulseAudio / PipeWire / CUPS / xdg-desktop-portal / notifyd / secretd"]
        Apps["Linux Desktop Apps (Discord, Slack, Chrome, GIMP, Blender, foot)"]
    end

    Settings --> Updater
    Updater -->|"Silent install/update (gstatic.com)"| Hub
    DPGS -->|"Pre-grant SYSTEM_ALERT_WINDOW"| Hub
    Factory -->|"Patch template.apk + EC-sign (v2)"| BridgeAPK
    BridgeAPK <-->|"Binder (ILinuxBridgeHost / Client)"| HostSvc
    HostSvc <-->|"ctrl, input, present (AF_UNIX)"| Comp
    HostSvc <-->|"audio_out, audio_in (48 kHz PCM)"| Comp
    Comp <-->|"audio_out / audio_in FIFOs"| Daemons
    HostSvc <-->|"camera, usb (AF_UNIX)"| Shim
    GfxSvc <-->|"gfxstream LXGS RPC + SCM_RIGHTS"| Shim
    HostSvc --> Slots
    Slots --> Guestrun
    Guestrun --> Comp
    Guestrun --> Apps
    Apps --> Shim
    Apps --> Daemons
    Comp --> IntelDRM
    Apps --> IntelDRM
    Guestrun --> Kernel
    Init -.-> Kernel
```

*Figure 1: Overall architecture across Googlebook OS, Hub, Bridge APKs, and Debian 13.*

| Component | Package / Binary | Location / Process | Responsibility |
| --- | --- | --- | --- |
| `GooglebookAppLabsUpdater` | `com.google.android.desktop.lion.updater` | `/product/priv-app/` (`priv_app`) | Settings entry (`IA_SETTINGS`), polls `gstatic.com`, checks SHA-256 and signer, silently installs/updates/uninstalls Apps Lab. |
| `LinuxdHostService` | `com.google.android.linuxhub.LinuxdHostService` | Main Hub (`specialUse\|camera\|microphone` FGS) | Native broker (`liblinuxd_host.so`, subtype `linux_container_broker`) serving 6 planes (7 sockets counting audio in and out separately); also owns the optional `DevHudOverlay`. |
| `GfxstreamHostService` | `com.google.android.linuxhub.host.GfxstreamHostService` | `:gfxstream` | Isolated host Vulkan/GLES `gfxstream` renderer (`liblinuxd_gfxstream.so`, 4.1 MiB on `x86_64`, 3.7 MiB on `arm64-v8a`) backed by `AHardwareBuffer`. |
| `LinuxSlot0..31Service` | `com.google.android.linuxhub.slot.LinuxSlot0..31Service` | `:linux_app_0` .. `:linux_app_31` | 32 service slots (`evm.java`) running `linuxd-slot-exec` in separate Android processes for per-app `oom_score_adj` priority and crash isolation. |
| Bridge APK (per app) | `com.google.android.linuxhub.bridge.<app>` | Installed under `/data/app/` | Patched from `assets/bridge/template.apk` and signed on-device; provides launcher icons, separate tasks, and MIME/URL handlers. |
| `guestrun` | `libguestrun.so` + `libguestrun_loader.so` | Spawned child processes | `ptrace(PTRACE_SEIZE)` tracer, `seccomp` filter, optional `Landlock`, and static-PIE ELF loader (7.1 KiB `x86_64`, 6.5 KiB `arm64-v8a`). |
| `linuxd-compositor` | `/usr/local/bin/linuxd-compositor` | Guest Debian 13 (built on-device) | Headless `wlroots-0.18` Wayland compositor with XWayland and per-app quirks (`chrome`, `blender`, `jetbrains`, cursor/IME/scale). |
| `liblinuxd_sysvipc.so` | `usr/lib/<triplet>/liblinuxd_sysvipc.so` | `LD_PRELOAD` in guest | Emulates SysV IPC (`shm*`/`sem*`) and interposes DRM/DRI3 (`renderD129`), V4L2 camera, and USB devices. |

## Enablement and first-run bootstrap

Enablement checks run before the updater fetches Apps Lab and again before first-run provisioning compiles the compositor.

```mermaid
flowchart TB
    subgraph Trigger["Settings & Updater"]
        Settings["Settings -> Googlebook Labs (LabsActivity)"]
        Updater["GooglebookAppLabsUpdater (/product/priv-app, bw.java + rollout_bucket)"]
        CDN["gstatic.com / dl.google.com (stable/manifest.json + APK)"]
    end

    subgraph Install["Install & OS Grant"]
        PI["PackageInstaller (USER_ACTION_NOT_REQUIRED)"]
        DPGS["DesktopPermissionGrantService (pre-grants SYSTEM_ALERT_WINDOW)"]
        Hub["GooglebookAppLabs (dfu.d() checks, esz.java)"]
    end

    subgraph Provision["First-Run Provisioning"]
        GH["GitHub debuerreotype (trixie/slim rootfs.tar.gz)"]
        APT["Debian APT (pipewire, portal, openbox, cups, build deps)"]
        Rootfs["Debian 13 Rootfs (guest-overlay + /usr/local/src/linuxd)"]
        Build["build-native.sh (verify MANIFEST, meson + ninja -> .linuxd-provisioned)"]
    end

    Settings --> Updater
    Updater <-->|"Manifest + SHA-256 / signer check"| CDN
    Updater --> PI
    PI --> Hub
    DPGS -->|"AppOp grant"| Hub
    GH -->|"rootfs.tar.gz"| Hub
    APT --> Rootfs
    Hub -->|"Extract + overlay"| Rootfs
    Rootfs --> Build
```

*Figure 2: Enablement and first-run provisioning across Settings, updater, and Debian 13.*

| Stage | Source / Entry | Details |
| --- | --- | --- |
| Settings entry | `<activity-alias>` `SettingsEntry` -> `LabsActivity` | Registers Settings > System > Googlebook Labs (`com.android.settings.action.IA_SETTINGS`, `group_key=advanced_category`). |
| Managed-account gates | `bw.java` (updater), `dfu.d()` (Apps Lab) | Updater checks `UserManager.hasUserRestriction("no_install_apps")`. Apps Lab also rejects `isManagedProfile()`, `isProfile()`, `no_install_unknown_sources`, `no_install_unknown_sources_globally`, any `DeviceOwner`/`ProfileOwner` admin, and `isOrganizationOwnedDeviceWithManagedProfile()`. |
| Debian 13 rootfs | `debuerreotype/docker-debian-artifacts` (`esz.java`) | Downloads pinned `trixie/slim` tarballs: `amd64` `69faaf49.../rootfs.tar.gz` (29,855,236 B, SHA-256 `6fc242d2...`) and `arm64` `e36653f9.../rootfs.tar.gz` (30,213,496 B, SHA-256 `2b70e040...`). |
| On-device native build | `/usr/local/src/linuxd/` + `build-native.sh` | Ships 129 C/H files (31,563 lines: 24,180 in `guest/compositor/*.c` incl. `quirks/*.c`, 1,120 in `protocol/linuxd_host_proto.h`), verifies `MANIFEST` with `sha256sum --check --strict`, installs `gcc`, `meson`, `ninja-build`, and `libwlroots-0.18-dev`, then builds `linuxd-compositor`, `linuxd-screencast`, and optional `linuxd-x11-xim`. |

## Running glibc binaries in `untrusted_app`

Since Android 10 (API 29), SELinux blocks `untrusted_app` from calling `execve()` on writable files under `app_data_file`. Apps Lab avoids that restriction by putting two executables in `lib/<abi>/` (`extractNativeLibs="true"`), where Android permits execution.

```mermaid
flowchart TB
    subgraph Host["Host untrusted_app Processes"]
        Hub["LinuxdHostService"]
        Slots["LinuxSlot0..31Service (:linux_app_0..31, oom_score_adj)"]
    end

    subgraph Native["nativeLibraryDir (SELinux exec allowed)"]
        Tracer["libguestrun.so (PTRACE_SEIZE, seccomp, Landlock, emulated root)"]
        Loader["libguestrun_loader.so (static-PIE ELF loader, ?Grun)"]
    end

    subgraph AppData["app_data_file (writable, non-exec W^X)"]
        GuestELF["Debian 13 Rootfs ELFs (mapped via mmap/mprotect)"]
        Shim["liblinuxd_sysvipc.so (LD_PRELOAD: SysV IPC, DRM/DRI3, V4L2, USB)"]
    end

    Kernel["Host Android 17 Kernel (proc_mem.force_override=ptrace, SIGSYS -> ENOSYS)"]

    Hub -->|"1. Binder launch"| Slots
    Slots -->|"2. exec tracer"| Tracer
    Tracer -->|"3. Redirect execve"| Loader
    Loader -->|"4. mmap PT_LOAD + PT_INTERP -> jump"| GuestELF
    GuestELF --> Shim
    Tracer <-->|"ptrace / seccomp"| Kernel
    Shim --> Kernel
```

*Figure 3: SELinux W^X execution flow through libguestrun.so and static-PIE libguestrun_loader.so.*

| Component | Location / Type | Role & Details |
| --- | --- | --- |
| `libguestrun.so` | `nativeLibraryDir` (PIE Bionic binary) | `ptrace(PTRACE_SEIZE)` supervisor with `seccomp`, optional `Landlock` (`landlock_restrict_self`), `process_vm_readv`/`process_vm_writev`, emulated root/setuid (host UID unchanged), `SIGSYS`->`ENOSYS` translation, and `GUESTRUN_LATE_BINDS_SOCK` dynamic binds. |
| `libguestrun_loader.so` | `nativeLibraryDir` (static-PIE, 7.1 KiB `x86_64`, 6.5 KiB `arm64-v8a`) | Zero dynamic deps, magic `?Grun`. Intercepted guest `execve`/`execveat` redirects here to `mmap`/`mprotect` `PT_LOAD` and `PT_INTERP`, build `auxv`, apply `seccomp`, and jump to entry. Children bypassing `guestrun` are killed. |
| `liblinuxd_sysvipc.so` | Prebuilt `LD_PRELOAD` (`x86_64-linux-gnu`, `aarch64-linux-gnu`) | Emulates SysV IPC (`shmget`/`shmat`/`shmctl`/`shmdt`, `semget`/`semop`/`semtimedop`/`semctl`) and hooks DRM/DRI3 (`drmGetDevice*`, `xcb_dri3_buffer_from_pixmap*`), V4L2 camera, and USB ioctls. |
| `LinuxSlot0..31Service` | `:linux_app_0..31` (`linuxd-slot-exec`) | Alternative launch path to `LINUXD_HOST_CTRL_EXEC_COMMAND`. Checks `callerUid == myUid()`, polls `/proc/self/oom_score_adj` for LMKD priority, isolates crashes, and triggers `DeathRecipient` (`SIGTERM`, then `SIGKILL`) on unbind. |

## Host protocol and core subsystems

Host-guest IPC uses `AF_UNIX` `SOCK_STREAM` sockets at `/run/linuxd-host`, authenticated via `SO_PEERCRED` (`peer_uid == self_uid`) with native-endian headers (`LINUXD_HOST_PROTO_VERSION = 1`). `LinuxdHostService` serves 6 planes (7 sockets); `GfxstreamHostService` serves `gfxstream`.

```mermaid
flowchart TB
    subgraph Guest["Guest Process Space (Debian 13)"]
        Comp["linuxd-compositor + linuxd_audio_fwd.c"]
        Shim["liblinuxd_sysvipc.so (116 KiB, LD_PRELOAD)"]
        Shm["/dev/shm/linuxd_shm_* and linuxd_sem_* (local SysV IPC)"]
        Shim -->|"shm* / sem* (in-guest, no socket)"| Shm
    end

    subgraph Transport["Shared Transport (/run/linuxd-host, AF_UNIX SOCK_STREAM + SO_PEERCRED)"]
        CtrlIn["ctrl (LXCW: windows, IME, clipboard, exec) + input (LXNP 36 B)"]
        Pres["present (LXDB 28 B + SCM_RIGHTS: AHB dma-buf / MEMFD + fences)"]
        Aud["audio_out / audio_in (raw s16le 48 kHz stereo PCM)"]
        CamUsb["camera (LCAM 20 B + YUYV/NV12/I420) + usb (LUSB/UBLK + SCM_RIGHTS fds)"]
        GfxSock["gfxstream (LXGS 64 B / 32 B RPC <=16 MiB + SCM_RIGHTS dma-buf / fences)"]
    end

    subgraph Host["Android Host Native Libraries (untrusted_app)"]
        HostLib["liblinuxd_host.so (200 KiB, main Hub JNI: LinuxdHostService + GuestPtyNative)"]
        GfxLib["liblinuxd_gfxstream.so (4.1 MiB x86_64 / 3.7 MiB arm64, :gfxstream JNI)"]
        AndroidAPIs["SurfaceFlinger (ASurfaceControl), AAudio, Camera2, UsbManager, Host PTY"]
        HostVK["Host Vulkan (VkEmulation / CompositorVk) + AHardwareBuffer"]
    end

    Comp <--> CtrlIn
    Comp <--> Pres
    Comp <--> Aud
    Shim <-->|"virtual /dev/video0 & USB + camera-modes / dev-list"| CamUsb
    Shim <-->|"virtual /dev/dri/renderD129 (DRM/DRI3)"| GfxSock
    CtrlIn <--> HostLib
    Pres <--> HostLib
    Aud <--> HostLib
    CamUsb <--> HostLib
    GfxSock <--> GfxLib
    HostLib <-->|"JNI + NDK"| AndroidAPIs
    GfxLib <-->|"Vulkan / AHardwareBuffer"| HostVK
```

*Figure 4: Data transport and payloads across liblinuxd_sysvipc.so, liblinuxd_host.so, and liblinuxd_gfxstream.so.*

| Library | Location / Size | Transport & Transferred Data |
| --- | --- | --- |
| `liblinuxd_sysvipc.so` | Guest `LD_PRELOAD` (116 KiB `x86_64` / `aarch64`) | Local `/dev/shm/linuxd_{shm,sem}_*` files for SysV IPC; reads `camera-modes` and `dev-list`; opens `camera`, `usb`, and `gfxstream` `AF_UNIX` sockets with `SCM_RIGHTS` fd passing. |
| `liblinuxd_host.so` | Main Hub JNI (200 KiB `x86_64` / `arm64-v8a`) | Serves 6 planes (7 sockets: `ctrl`, `input`, `present`, `audio_out`, `audio_in`, `camera`, `usb`) for `LinuxdHostService` and manages local host PTYs for `GuestPtyNative`. |
| `liblinuxd_gfxstream.so` | `:gfxstream` JNI (4.1 MiB `x86_64` / 3.7 MiB `arm64-v8a`) | `nativeStartGfxstreamFromFd` serves `LXGS` 14-opcode Vulkan command streams (up to 16 MiB) and exchanges host `AHardwareBuffer` dma-buf and `sync_file` fence fds over `SCM_RIGHTS`. |

| Plane | Env Var | Magic | Guest Peer | Key Payload / Behavior |
| --- | --- | --- | --- | --- |
| Control | `LINUXD_HOST_CTRL` | `0x4C584357` (`LXCW`) | `linuxd-compositor` | Window lifecycle, focus, resize, display scale/DPI/refresh (`320..16384 px`, `0.5x..4.0x`, `24..360 Hz`), `EXEC_COMMAND` (16 KiB), `CLIPBOARD_SET` (64 KiB inline + provider), IME state, cursor images (256x256), caption insets, Dev HUD telemetry. |
| Input | `LINUXD_HOST_INPUT` | `0x4C584E50` (`LXNP`) | `linuxd-compositor` | 36-byte `linuxd_host_input_msg`: keys, pointer motion/buttons, scroll axes, touch events, and touchpad pinch gestures. |
| Present | `LINUXD_HOST_SINK` | `0x4C584442` (`LXDB`) | `linuxd-compositor` | 3-slot `AHardwareBuffer` swapchain or 1 persistent `MEMFD` (`RGBA8888` + 64-byte `LXTR` trailer) with fence fds over `SCM_RIGHTS`. |
| Audio Out / In | `LINUXD_HOST_AUDIO_OUT` / `_IN` | Raw PCM | `linuxd_audio_fwd.c` | Unframed `s16le` 48 kHz stereo PCM (4 B/frame) between PulseAudio FIFOs and Android `AAudio`. |
| Camera | `LINUXD_HOST_CAMERA` | `0x4D41434C` (`LCAM`) | `liblinuxd_sysvipc.so` | 20-byte mode request (`YUYV` / `NV12` / `I420`, up to `1920x1080`) followed by raw ~30 fps frames from `Camera2`. |
| USB | `LINUXD_HOST_USB` | `0x4253554C` (`LUSB`) / `0x4B4C4255` (`UBLK`) | `liblinuxd_sysvipc.so` | Raw `usbfs` (`/dev/bus/usb/BBB/DDD`, dup'd kernel fd via `SCM_RIGHTS`), USB-serial PTYs (`/dev/ttyACM*`/`/dev/ttyUSB*`), and USB Mass Storage block RPC (up to 1 MiB/chunk, 4 disks / 128 partitions). |
| Gfxstream | `LINUXD_HOST_GFXSTREAM` | `0x5347584C` (`LXGS`) | `liblinuxd_sysvipc.so` | 14 virtio-gpu-style opcodes (`PING`, `CONTEXT_INIT`, `RESOURCE_CREATE_BLOB`, `EXPORT_BLOB`, `EXECBUFFER`, etc.) with `SCM_RIGHTS` dma-buf/memfd and `sync_file` fences (up to 16 MiB). |

### GPU hardware acceleration

`linuxd_gpu_probe_and_configure()` (`linuxd_gpu_setup.c`) reads `/sys/class/drm/renderD128/device/{uevent,vendor,device,of_node/compatible}` (or `drmGetVersion()`), calls `linuxd_classify_gpu_backend()` with any `LINUXD_GPU_BACKEND` override, and checks `libvulkan_gfxstream.so` plus a 5,000 ms `LINUXD_GFXSTREAM_OP_PING`.

```mermaid
flowchart TB
    Probe["linuxd_gpu_probe_and_configure() (sysfs renderD128 + LINUXD_GFXSTREAM_OP_PING)"]
    Probe -->|"Intel 0x8086 on lapis"| Intel["Direct DRM: WLR_RENDERER=gles2, /dev/dri/renderD128"]
    Probe -->|"arm64 / non-Intel + ping OK"| Gfx["Gfxstream: virtual /dev/dri/renderD129 (major 226, minor 129)"]
    Probe -->|"probe fails or forced SW"| Sw["Software fallback: WLR_RENDERER=pixman + llvmpipe"]

    Intel --> I_Mesa["Debian trixie-backports Mesa (Pin-Priority 600, other ICDs moved to icd.d.unused)"]
    I_Mesa --> I_Krn["Host kernel xe / DRM driver (vendor_sepolicy.cil gpu_device_202604)"]

    Gfx --> A_Mesa["Mesa 26.3.0+lion1 (/opt/mesa-26.3: Zink UBO patch + libvulkan_gfxstream.so)"]
    A_Mesa --> A_Shim["liblinuxd_sysvipc.so + /run/xdg/gfxstream_vk_icd.json"]
    A_Shim -->|"AF_UNIX /run/linuxd-host/gfxstream (LXGS 64 B req / 32 B resp + SCM_RIGHTS)"| A_Host["GfxstreamHostService (:gfxstream, liblinuxd_gfxstream.so)"]
    A_Host --> A_VK["Host Vulkan (VkEmulation / CompositorVk) + AHardwareBuffer"]
```

*Figure 5: GPU probe and routing across Intel DRM, ARM64 gfxstream, and software fallback.*

| Backend | Trigger / Target | Configuration |
| --- | --- | --- |
| Direct DRM | Intel `0x8086` on `lapis` | `vendor_sepolicy.cil` grants `untrusted_app_all` `/dev/dri/renderD128`. Pins `src:mesa` from `trixie-backports` (`Pin-Priority: 600`), sets `INTEL_FORCE_PROBE` when needed, and moves `intel_hasvk`, `gfxstream_vk`, `virtio`, `radeon`, and `lvp` ICDs to `/usr/share/vulkan/icd.d.unused/`. |
| Gfxstream | `arm64` with `libvulkan_gfxstream.so` and no `/var/lib/linuxd/mesa-prefix.off` | `esz.java` runs `mesa-prefix.sh` (`nice`/`ionice`) to download Mesa 26.3.0, apply `0001-zink-hoist-constant-ubo-loads.patch`, and install `26.3.0+lion1` into `/opt/mesa-26.3`, fixing Mesa 25.0.7 `dma-buf` WSI and Zink/Qualcomm shader and UBO-in-branch bugs. |
| Software fallback | Probe fails or forced SW | Uses `WLR_RENDERER=pixman` with `llvmpipe`. |

### Buffer sharing

After `WINDOW_CREATE` on Control, `linuxd-compositor` opens one `AF_UNIX` connection per toplevel on `LINUXD_HOST_SINK`. The Hub pairs connections with windows in arrival order (no window ID on the wire).

```mermaid
flowchart TB
    Comp["linuxd-compositor (linuxd_host_sink.c)"]
    Sock["/run/linuxd-host/present (LXDB + SCM_RIGHTS)"]
    Hub["LinuxdHostService (liblinuxd_host.so)"]

    subgraph Fast["Preferred Path: Zero Readback"]
        AHB["3-slot AHardwareBuffer Swapchain (direct GL framebuffer on dma-buf)"]
        TX["ASurfaceControl / ASurfaceTransaction_setBufferWithRelease"]
    end

    subgraph Fallback["Fallback Path: UNUSABLE or DISABLE_SWAPCHAIN"]
        MEMFD["Single Persistent MEMFD + 64 B LXTR Trailer (damaged-box glReadPixels, 3-phase rw-lock)"]
        ANW["ANativeWindow_lock copy + unlockAndPost"]
    end

    SF["SurfaceFlinger"]

    Comp <--> Sock
    Sock <--> Hub
    Comp -->|"render to slot fd"| AHB
    AHB --> TX
    TX --> SF
    SF -.->|"release fence"| AHB
    Comp -->|"write under LXTR"| MEMFD
    MEMFD --> ANW
    ANW --> SF
```

*Figure 6: Dual-path frame transport using AHardwareBuffer swapchain or MEMFD with LXTR lock.*

```mermaid
sequenceDiagram
    participant Comp as linuxd-compositor (linuxd_host_sink.c)
    participant Hub as LinuxdHostService (liblinuxd_host.so)
    participant SF as SurfaceFlinger (ASurfaceControl / ANativeWindow)

    Comp->>Hub: Connect /run/linuxd-host/present (paired in order with WINDOW_CREATE)
    Hub->>Hub: Allocate 3 gralloc AHardwareBuffers (kind=ahb-swapchain)
    Hub->>Comp: LXDB meta (28 B, SWAPCHAIN 0x100, count=3) + 3 dma-buf fds (SCM_RIGHTS)
    alt GL framebuffer probe succeeds on all 3 slots
        loop Each frame
            Comp->>Comp: linuxd_host_sink_acquire_slot() + wait release fence
            Comp->>Comp: Render straight into slot fd (direct_host_dmabuf=true)
            Comp->>Hub: linuxd_sink_frame ('F') + slot + optional acquire sync_file fd
            Hub->>SF: ASurfaceTransaction_setBufferWithRelease + apply
            SF-->>Hub: Release slot + release fence fd
            Hub->>Comp: linuxd_sink_release ('R') + slot + optional release fence fd
        end
    else Any slot fails framebuffer import
        Comp->>Hub: linuxd_sink_release (LINUXD_SINK_REL_FLAG_UNUSABLE)
        Hub->>Hub: memfd_create (stride*height aligned to 64 B + 64 B LXTR trailer)
        Hub->>Comp: LXDB meta (count=1, MEMFD) + 1 memfd (SCM_RIGHTS)
        loop Each frame
            Comp->>Comp: linuxd_gl_target_read_into (damaged box only) under LXTR write lock
            Comp->>Hub: LINUXD_SINK_ACK (1 byte)
            Hub->>SF: ANativeWindow_lock, copy under LXTR read lock, unlockAndPost
        end
    end
```

*Figure 7: Present-plane handshake, swapchain frame loop, and MEMFD fallback sequence.*

| Mode | Allocation & Transport | Sync & Readback |
| --- | --- | --- |
| 3-slot AHB swapchain (preferred) | `LINUXD_SINK_SWAPCHAIN_SLOTS = 3`; `linuxd_gl_target_reset()` wraps each dma-buf fd as a GL framebuffer (no readback). | `ASurfaceControl_createFromWindow` and `ASurfaceTransaction_setBufferWithRelease` recycle each slot with its release fence after `SurfaceFlinger` finishes. |
| `MEMFD` fallback | Triggered by `LINUXD_SINK_REL_FLAG_UNUSABLE` or `LINUXD_DISABLE_SWAPCHAIN`; one `memfd_create` buffer plus 64-byte `LXTR` trailer at `(stride_bytes * height + 63) & ~63`. | Atomic `lock_state` (bit 31 writer, bits 0..30 readers); `linuxd_gl_target_read_into()` copies only the damaged `box`. |

- `LXTR` waits in three phases: 1,024 spins (`pause`/`yield`), 16 `sched_yield()` calls, then 250 us `nanosleep()` retries to a 100 ms force-take deadline. On `aarch64`, `yield` is a 1-cycle NOP, breaking pure spin locks.
- Full-frame `glReadPixels` on a 1382x819 Intel Chromebook window took 13.1 ms versus 1.6 ms to submit the GPU pass (89% of frame time), per `linuxd_gl_present.h`.

### Input

Input uses a dedicated `AF_UNIX` socket (`LINUXD_HOST_INPUT`, magic `LXNP`, 36-byte `linuxd_host_input_msg`) so events never queue behind lifecycle messages. The UI thread sends with a 50 ms timeout; the compositor injects into `wl_seat` without `/dev/uinput`.

```mermaid
flowchart TB
    Android["Android Window (KeyEvent / MotionEvent / Touchpad / IME)"]
    Android -->|"Input plane: LXNP 36 B (50 ms timeout)"| Disp["linuxd_input_dispatch.c"]
    Android -->|"Control plane: IME_COMMIT / PREEDIT / DELETE"| ImeCtrl["linuxd_x11_ime.c / text-input-v3"]

    Disp --> Seat["wl_seat (no /dev/uinput)"]
    Seat --> Kbd["KEY (evdev KEY_*, xkb +8 offset)"]
    Seat --> Ptr["PTR_MOTION, PTR_BUTTON (TAP holds release <=80 ms), PTR_AXIS (DEFER_FRAME, discrete x120, fixed256)"]
    Seat --> Touch["TOUCH_{DOWN,UP,MOTION,CANCEL,FRAME}"]
    Seat --> Pinch["PINCH_{BEGIN,UPDATE,END} (zwp_pointer_gestures_v1, 16.16 scale)"]
    Seat --> Rel["pointer-constraints-unstable-v1 + wlr_relative_pointer_manager_v1 + wl_data_device (DnD)"]

    ImeCtrl -->|"preferred"| TI["Native Wayland zwp_text_input_v3"]
    ImeCtrl -->|"if LINUXD_X11_IME=1"| XSock["$XDG_RUNTIME_DIR/x11-ime.sock"]
    XSock --> XHelp["linuxd-x11-ibus / linuxd-x11-xim (libxcb-imdkit1)"]
```

*Figure 8: Input event dispatch over LXNP and Wayland/X11 IME routing over Control.*

| Detail | Behavior |
| --- | --- |
| Focus ack | On keyboard focus gain, the compositor writes `LINUXD_HOST_INPUT_READY` (1 byte) back on the socket. The Hub drains it and treats Control `WINDOW_ACTIVATED` as authoritative. |
| Tap hold (`BTN_TAP`) | Bit 16 (`LINUXD_HOST_INPUT_BTN_TAP`) marks synthesized zero-duration taps (tap-to-click, two-finger tap, touch-to-pointer for Xwayland). Release waits up to 80 ms so popup grabs register the press; physical releases pass immediately. |
| IME routing | `IME_STATE`, `IME_COMMIT`, `IME_PREEDIT`, and `IME_DELETE` travel on Control. Native `zwp_text_input_v3` has priority; when `LINUXD_X11_IME=1`, `$XDG_RUNTIME_DIR/x11-ime.sock` proxies to `linuxd-x11-ibus`/`linuxd-x11-xim` (`libxcb-imdkit1`), with stub `/usr/local/lib/linuxd/x11-ime/bin/ibus-daemon` (`exit 0`). |

### Audio

`linuxd-pulse-start` runs one session PulseAudio daemon (`--disallow-exit --exit-idle-time=-1 -n -F /etc/pulse/linuxd.pa`) at `/run/xdg/pulse/native` (`auth-anonymous=1`). Slot processes (`LINUXD_SLOT` set) wait for that socket instead of starting or deleting it.

```mermaid
flowchart TB
    subgraph Play["Playback path"]
        AppsP["Guest Linux Apps"] -->|"pulse/native"| PAP["PulseAudio (linuxd_sink)"]
        PAP -->|"s16le 48 kHz 2ch"| OutFifo["audio_out.fifo"]
        OutFifo --> FwdOut["linuxd_audio_fwd.c"]
        FwdOut -->|"LINUXD_HOST_AUDIO_OUT"| AAOut["AAudio playback (gain + xruns)"]
    end

    subgraph Cap["Capture path"]
        AAIn["AAudio mic (20 ms, 1 kHz fallback)"] -->|"LINUXD_HOST_AUDIO_IN"| FwdIn["linuxd_audio_fwd.c"]
        FwdIn --> InFifo["audio_in.fifo"]
        InFifo -->|"s16le 48 kHz 2ch"| PAC["PulseAudio (linuxd_source)"]
        PAC -->|"pulse/native"| AppsC["Guest Linux Apps"]
    end
```

*Figure 9: Playback and capture 48 kHz PCM paths between PulseAudio FIFOs and AAudio.*

- Both FIFOs carry unframed interleaved `s16le` 48 kHz stereo PCM (4 B/frame), with `use_system_clock_for_timing=yes` on `module-pipe-sink`.
- `module-suspend-on-idle timeout=1` suspends sink and source after one second of silence so the Android microphone stays closed when idle.
- Playback uses `AAudio` (`AAudioStreamBuilder_setDataCallback`, `nativeSetAudioGain`, auto-reopen on error). If `AAudio` capture fails to open or start, the host emits a synthetic 1 kHz test tone.

### Camera

At session start, `euu.java` queries `CameraManager` and writes supported sizes to `/run/linuxd-host/camera-modes`. `liblinuxd_sysvipc.so` exposes `/dev/video0` (`Android LinuxHub Camera`, `platform:linuxd-camera-0`) by intercepting `open`, `ioctl`, and `mmap`.

```mermaid
flowchart TB
    subgraph Guest["Guest (Debian 13)"]
        App["Guest App"]
        Shim["liblinuxd_sysvipc.so (virtual /dev/video0 V4L2 shim)"]
    end

    subgraph IPC["Shared /run/linuxd-host"]
        Modes["camera-modes (supported sizes file)"]
        CamSock["camera socket (LCAM v1 20 B req, 300 ms -> 640x480 YUYV default)"]
    end

    subgraph Host["Host (GooglebookAppLabs)"]
        Probe["euu.java (CameraManager probe)"]
        Cam2["Camera2 (open on STREAMON, close on disconnect -> clears indicator)"]
        Native["liblinuxd_host.so (nativePushCameraFrame, ~30 fps)"]
    end

    App -->|"open / ioctl / STREAMON / STREAMOFF"| Shim
    Probe -->|"session start"| Modes
    Modes -->|"read sizes"| Shim
    Shim <--> CamSock
    CamSock <--> Native
    Cam2 --> Native
```

*Figure 10: Virtual V4L2 camera path from /dev/video0 to Android Camera2.*

The shim connects to `/run/linuxd-host/camera` only while streaming, requesting even `160..1920` x `120..1080` in `YUYV` (`0x56595559`), `NV12` (`0x3231564e`), or `I420` (`0x32315559`). On disconnect, the Hub immediately closes `CameraCaptureSession` and `ImageReader`.

## Per-app Bridge APKs and window lifecycle

Each installed Linux app can get a generated Bridge APK for its own launcher icon, recents entry, and file or URL handlers.

```mermaid
flowchart TB
    subgraph Build["Build & Install (on-device)"]
        Tmpl["assets/bridge/template.apk (v25)"]
        Patch["eea.java (placeholders + 432x432 icon)"]
        Sign["eed.java (Scheme v2 EC secp256r1, AndroidKeyStore)"]
        PM["PackageInstaller (REQUEST_INSTALL / silent update)"]
        Pkg["com.google.android.linuxhub.bridge.APP"]
        Tmpl --> Patch
        Patch --> Sign
        Sign --> PM
        PM --> Pkg
    end

    subgraph Runtime["Runtime Window Bridge"]
        Act["BridgeLauncherActivity / BridgeWindowActivity (SurfaceView, intoExisting)"]
        Host["LinuxdHostService (dlq.aa, linuxd_windows BAL fallback)"]
        Comp["linuxd-compositor (wlroots-0.18)"]
        App["Guest Linux App (Wayland / X11)"]
        Act <-->|"1. Tap icon / Surface tx 4"| Host
        Host <-->|"2. CTRL: EXEC_COMMAND or SlotManager"| Comp
        Comp <-->|"3. xdg_toplevel -> CTRL: window created -> launch BridgeWindowActivity"| App
    end

    Pkg -.-> Act
```

*Figure 11: On-device Bridge APK build and runtime Binder window path.*

| Step / Aspect | Implementation |
| --- | --- |
| Template patching (`eea.java`) | Copies `assets/bridge/template.apk` (v25), replaces fixed-length placeholders (`com.google.android.linuxhub.bridge.tmpl` + 60 `x`s, `BRIDGELABEL`, `BRIDGEAPPIDS`, `BRIDGELAUNCH`, `BRIDGEHUBCERT`, 8 URL schemes, 32 MIME types, 8 extensions), composites a 432x432 badged adaptive icon, and strips v1 signature files (`META-INF/MANIFEST.MF`, `.SF`, `.RSA`, `.EC`). |
| On-device signing (`eed.java`) | Writes an APK Signature Scheme v2 block (`0x7109871a`, `SHA256withECDSA` `0x0201`) using a device-local EC (`secp256r1`) key in `AndroidKeyStore` (`linuxhub_bridge_signer`). |
| Window task (`BridgeWindowActivity`) | Uses `documentLaunchMode="intoExisting"` (Hub fallback `LinuxAppActivity` uses `"always"`), sends its `SurfaceView` `Surface` over Binder (`ILinuxBridgeHost` tx 4), and sets `setTitle()` / `setTaskDescription()`. |
| BAL fallback and static aliases | `dlq.aa` launches `BRIDGE_WINDOW` and falls back to a `linuxd_windows` notification (`LH_BAL_BLOCKED`) if blocked. The manifest also pre-declares `<activity-alias>` entries (`TerminalAppActivity`, `AudacityAppActivity`, `Cat_claudeActivity`, `Cat_chatgptActivity`, `Cat_cursorActivity`, `Cat_antigravity2Activity`, `Cat_opencodeActivity`, `Cat_codexActivity`, `Cat_grokActivity`, `Cat_gemini_cliActivity`, etc.). |

## APT and system updates

Updates happen at four separate layers: guest packages, the Apps Lab APK, major Debian releases, and host Googlebook OS.

```mermaid
flowchart TB
    subgraph GuestLayer["Layer 1: Guest APT / Recipes"]
        Apt["/usr/local/bin/apt + linuxd-check-updates"]
        Deb["Debian 13 Rootfs + /opt/linuxd-apps"]
        Apt --> Deb
    end

    subgraph AppLayer["Layer 2: Apps Lab APK"]
        Upd["GooglebookAppLabsUpdater (GateJobService / UpdateJobService)"]
        CDN["gstatic.com / dl.google.com"]
        APK["GooglebookAppLabs.apk"]
        Sync["Next-start sync (guest-overlay, build-native.sh, Bridge APKs, arm64 Mesa)"]
        CDN --> Upd
        Upd --> APK
        APK --> Sync
    end

    subgraph MajorLayer["Layer 3: Major Debian Upgrade"]
        Mig["emf.java (Backup -> Reset Linux -> Restore)"]
        Fresh["Fresh Debian 13 Rootfs"]
        Mig --> Fresh
    end

    subgraph OSLayer["Layer 4: Host OS OTA"]
        UE["Android Virtual A/B update_engine"]
        Parts["Kernel, SELinux, desktop-services.jar, updater (/data intact)"]
        UE --> Parts
    end
```

*Figure 12: Four independent update layers for guest APT, APK updater, Debian, and OS OTA.*

| Layer | Driver | Mechanism |
| --- | --- | --- |
| Guest `apt` and recipes | `emx.java` -> `linuxd-check-updates` (`guestrun -0`) | Runs `apt-get update` (with `linuxd_apt_repo_repair_sig_failures`), compares `dpkg-query` vs `apt-cache policy` (`APT` TSV) and `/opt/linuxd-apps/*/.linuxd-installed` vs `/var/lib/linuxd/recipes/*.meta` (`RECIPE` TSV). Upgrades run `apt-get install --only-upgrade -y`. |
| Apps Lab APK | `GooglebookAppLabsUpdater` | Polls `gstatic.com`, checks `rollout_bucket`, SHA-256, and signer cert, then installs silently with `INSTALL_PACKAGES`. |
| Major Debian release | `emf.java` (`onboard_debian_too_old_body`) | No in-place `dist-upgrade`. Uses Backup (files, settings, app list), Reset Linux (re-bootstrap Debian 13), and Restore. |
| Host Googlebook OS | Android Virtual A/B `update_engine` | Updates kernel, SELinux policy, `desktop-services.jar`, and updater independently while keeping `/data` and the guest rootfs intact. |

### Guest APT wrapper

```mermaid
flowchart TB
    Call["User / Hub calls /usr/local/bin/{apt,apt-get,dpkg,apt-cache}"]
    Call -->|"read-only (search, -l)"| Direct["Run /usr/bin tool as guest user"]
    Call -->|"mutating (update, install, upgrade, remove, -i, --configure)"| Sudo["/usr/local/bin/sudo (GUESTRUN_SETUID)"]
    Sudo --> Env["/usr/bin/env restores LD_PRELOAD=liblinuxd_sysvipc.so + LINUXD_HOST_* after env_reset"]
    Env --> Lock["linuxd_pkg_acquire_lock + linuxd_reconcile_apt_sources"]
    Lock --> Real["Real apt-get / dpkg (-o DPkg::Lock::Timeout=120) + rootless configs"]
    Real --> Post["APT Post-Invoke: linuxd-appinfo-export (DEP-11 128x128 icons)"]
    Post --> Comp["Install companions.d deps (e.g. qtwayland5) + sync URL scheme wrappers"]
```

*Figure 13: Guest apt wrapper routing mutating commands through sudo while preserving LD_PRELOAD.*

| Guest APT config | Role |
| --- | --- |
| `99linuxd-rootless` (`apt.conf.d` and `dpkg.cfg.d`) | Sets `APT::Sandbox::User "root"` (skips `_apt` drop that failed under `proot`), disables `term.log`, and adds `--force-not-root`, `--force-bad-path`, `--force-confdef`, and `--force-confold`. |
| `/usr/sbin/policy-rc.d` | Exits `101` so maintainer scripts never start init services. |
| `/etc/apt/apt.conf.d/60linuxd-appstream-icons` | Fetches only 128x128 `DEP-11-icons-large` and hooks `APT::Update::Post-Invoke-Success` to `/usr/local/bin/linuxd-appinfo-export` (replaces `appstreamcli`). |

### Apps Lab APK self-update

```mermaid
sequenceDiagram
    participant OS as Boot / Package Event
    participant Upd as GooglebookAppLabsUpdater
    participant CDN as gstatic.com / dl.google.com
    participant Hub as GooglebookAppLabs (next start)

    OS->>Upd: GateReceiver (BOOT_COMPLETED, MY_PACKAGE_REPLACED)
    Upd->>Upd: Schedule GateJobService (job 1279393793 30s backoff + periodic 1279393794 1d/6h flex)
    Hub->>Upd: Optional action.CHECK (job 1279393795)
    Upd->>CDN: GET /android/desktop_lion/manifests/stable/manifest.json
    CDN-->>Upd: Newer matching-signer candidate in rollout_bucket
    Upd->>Upd: bo.b() enables UpdateRequestReceiver (updater.permission.UPDATE)
    Hub->>Upd: User confirms -> send action.INSTALL_UPDATE
    Upd->>CDN: UpdateJobService (job 1279393796) downloads APK, verifies SHA-256 + signer
    Upd->>Hub: Silent PackageInstaller commit (INSTALL_PACKAGES, or action.UPDATE_FAILED)
    Hub->>Hub: Sync assets/guest-overlay/ via /var/lib/linuxd/guest-overlay.list
    Hub->>Hub: Compare MANIFEST vs native-build.manifest -> run build-native.sh
    Hub->>Hub: LinuxBridgeUpdater (eei.java) updates Bridge APKs if TEMPLATE_VERSION bumped
    Hub->>Hub: Check /opt/mesa-26.3/.linuxd-mesa-version on arm64
```

*Figure 14: Updater polling, silent APK install, and next-start sync sequence.*

## Other system bridges and catalog

| Subsystem | Android Host Component | Guest Component | Notes |
| --- | --- | --- | --- |
| Files | `LinuxDocumentsProvider` (`authority=com.google.android.desktop.lion.linuxfiles`), `MANAGE_EXTERNAL_STORAGE` | Bind mounts, `GUESTRUN_LATE_BINDS`, `linuxd-portal` | Exposes `"linux"` and `"linux-system"` roots in Files; mirrors `Documents`, `Downloads`, `Pictures`; `LinuxOpenWithActivity` caps writeback watches at 64. |
| Screen Share | `LinuxScreenCaptureService` (`MediaProjection`) | `linuxd-screencast` (PipeWire) | Connects `xdg-desktop-portal` screencast to Android `MediaProjection`. |
| USB | `UsbTakeoverActivity`, USB server | `usb-block-udev`, `liblinuxd_sysvipc.so` | Raw `usbfs` fds, serial PTYs, and `UBLK` block RPC (4 disks / 128 partitions). |
| Printing | `LinuxPrintActivity` | `linuxd-cupsd`, `cups-client`, `cups-bsd` | Forwards guest CUPS print jobs to Android printing. |
| Notifications & Secrets | `LinuxNotificationClickActivity` / `Receiver` | `linuxd-notifyd`, `linuxd-secretd` | Implements `org.freedesktop.Notifications` and `org.freedesktop.secrets`. |
| URLs, Browser & OAuth | `LinuxUrlHandlerActivity`, `LinuxBrowserActivity`, `LinuxCustomTabsService` | `linuxd-open-url`, `xdg-open`, `gio` | Routes `http`/`https`, `vscode://`, `antigravity://`, and OAuth callbacks (`oauth-success`, `auth-success`). |
| Catalog & `.deb` | `LinuxHubActivity`, `LinuxDebInstallActivity` | `catalog-recipes` (47 external recipes), `linuxd-fetch-install`, `flatpak` wrapper | Handles Debian `apt`, external `.deb`, signed third-party `debrepo` APT sources (Chrome, VS Code, Claude Desktop, Cursor, Signal, Element, Brave, Edge, Spotify, Mozilla, NodeSource, Antigravity), GitHub `AppImage`s (Joplin, Logseq, Cura, OrcaSlicer), and `flatpak`. |

## Permissions and OS customizations

The updater is a privileged system app; the Apps Lab runtime is an ordinary `untrusted_app` with seven OS-level hooks or environment settings around it.

| Property | `GooglebookAppLabsUpdater` | `GooglebookAppLabs` | Per-App Bridge APKs |
| --- | --- | --- | --- |
| Partition | `/product/priv-app/` (privileged) | `/data/app/` (downloaded by updater) | `/data/app/` (generated on-device) |
| Signer | Dedicated Google key (`7415d4b1...`) | Dedicated Google key (`7415d4b1...`) | Device-local `AndroidKeyStore` EC key |
| Platform-signed? | No | No | No |
| SELinux domain | `priv_app` | `untrusted_app` | `untrusted_app` |
| Privileged permissions | `INSTALL_PACKAGES`, `DELETE_PACKAGES` | None | None |
| AppOp / special permissions | None | `SYSTEM_ALERT_WINDOW` (pre-granted by OS), `MANAGE_EXTERNAL_STORAGE`, `REQUEST_INSTALL_PACKAGES`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | None |
| Other notable permissions | `HIDE_OVERLAY_WINDOWS` | `UPDATE_PACKAGES_WITHOUT_USER_ACTION`, `REQUEST_DELETE_PACKAGES`, `FOREGROUND_SERVICE_*`, `updater.permission.UPDATE` | `REQUEST_DELETE_PACKAGES` |
| Runtime permissions | None | `CAMERA`, `RECORD_AUDIO`, `POST_NOTIFICATIONS` | `POST_NOTIFICATIONS` |
| OS install gates (`required=true`) | `com.google.desktop.gms`, `vendor.google.libraries.desktop.serviceability` | `com.google.desktop.gms`, `vendor.google.libraries.desktop.serviceability` | `com.google.desktop.gms`, `vendor.google.libraries.desktop.serviceability` |

Verified OS customizations in `lapis-user`:

| File / Component | Customization | Effect |
| --- | --- | --- |
| `product_a/etc/permissions/desktop-applabs-updater-privapp-permissions.xml` | Allowlists `INSTALL_PACKAGES` and `DELETE_PACKAGES` for `com.google.android.desktop.lion.updater`. | Enables silent install/update/uninstall of Apps Lab. |
| `product_a/etc/sysconfig/preinstalled-packages.xml` | Restricts updater to `user-type="FULL"`. | Keeps it out of managed and restricted profiles. |
| `DesktopPermissionGrantService.java` (`desktop-services.jar`) | Hardcodes `LION_PACKAGE` and `LION_UPDATER_PACKAGE` in `PREGRANTED_PACKAGE_APP_OPS` after signer check against updater. | Pre-grants `SYSTEM_ALERT_WINDOW` to lift BAL restrictions so Linux windows open directly (not `LH_BAL_BLOCKED`); also used by `DevHudOverlay`. |
| `features.xml` + `vendor.google.libraries.desktop.serviceability.xml` | Declares `com.google.desktop.gms` and `vendor.google.libraries.desktop.serviceability`. | All three APKs mark both `required=true`. Apps Lab never calls `vendor.google.*`, so they act as OS install gates. |
| `vendor_a/etc/selinux/vendor_sepolicy.cil` | Grants `untrusted_app_all` `ioctl`/`read`/`write`/`getattr`/`map`/`open` on `gpu_device_202604` (`/dev/dri/renderD128`) and read on `sysfs_gpu_202604`. | Allows direct Intel Mesa DRM access on `lapis`. |
| `vendor_a/etc/init/init.common.rc` | Notes Phantom Process Monitor is disabled (`common.mk`) and sets `setrlimit nproc 8192 8192` on `early-init`. | Comment cites "a Linux app run by Googlebook App Labs". |
| `vendor_boot_a` cmdline | Sets `proc_mem.force_override=ptrace`, `ia32_emulation=false`, and `vsyscall=none`. | 64-bit-only `x86_64` host kernel with ptrace memory override. |

### Apps Lab vs. `VmTerminalAppGoogle`

| Dimension | Apps Lab (`com.google.android.desktop.lion`) | Linux Terminal (`com.android.virtualization.terminal`) |
| --- | --- | --- |
| Preinstalled? | Only 421 KiB updater; APK fetched from `gstatic.com` | Yes, inside `com.google.android.virt.apex` (`VmTerminalAppGoogle.apk`) |
| Execution model | `guestrun` (`ptrace` + `seccomp` + `Landlock` + static-PIE loader) on host kernel | AVF `crosvm` + guest Linux kernel + `pKVM` (`kvm-intel.pkvm=1`) |
| SELinux domain | `untrusted_app` | Dedicated `vmlauncher_app`, `crosvm_vu_fs`, `crosvm_vu_snd` |
| Default permissions / overlays | `DesktopPermissionGrantService` grants `SYSTEM_ALERT_WINDOW` | `TerminalAppDesktopOverlay.apk` + `default-permissions-com.android.virtualization.terminal.xml` |
| Docker / KVM | No (no guest kernel) | Yes (full VM isolation) |

## What carries over to stock Android

Apps Lab runs inside `untrusted_app` with standard Vulkan/`AHardwareBuffer`, a static-PIE loader in `nativeLibraryDir`, and `AF_UNIX` planes. An open-source port needs no root or custom ROM on Android 14-17 tablets or DeX.

| Area | Stock Android adjustment |
| --- | --- |
| GPU backend | `untrusted_app` cannot open `/dev/dri/*` on stock devices, so make `:gpu` Vulkan `gfxstream`/Venus primary with `llvmpipe`/`pixman` fallback. |
| First-run build | Ship prebuilt compositor, the `LD_PRELOAD` shim, and patched Mesa instead of compiling on-device. |
| Phantom process limit | Pair `:slot_0..N` isolation with a guided `disable_phantom_process_monitor` toggle (matching Apps Lab's `hub_phantom_card_title` banner) and optional Shizuku/Wireless ADB. |
| Windowing / Bridge APKs | Default to `documentLaunchMode="always"`, `setLaunchBounds()`, dynamic `TaskDescription`, and `ShortcutManager` to avoid install prompts and Play Store `REQUEST_INSTALL_PACKAGES` limits; keep Bridge APKs for sideload/F-Droid builds. |
| Memory access | Fall back from `process_vm_readv`/`process_vm_writev` to `PTRACE_PEEKDATA`/`PTRACE_POKEDATA` when `proc_mem.force_override=ptrace` is absent. |

## Limits of static analysis

- No runtime capture on Googlebook hardware: frame latency, active `Landlock` ABI on `6.18.21-android17-5`, and `proc_mem.force_override=ptrace` usage were not tested dynamically.
- The role of the second manifest signer (`8101af4e...`) cannot be determined from `lapis` alone.
- Parts of both APKs are R8-obfuscated (`defpackage/*`), though components, native binaries, protocol headers, scripts, and guest C sources are intact.
- `catalog-recipes` contains 47 external (`deb`, `debrepo`, `appimage`) recipes; additional Debian-native `apt` and Flatpak UI entries were not enumerated.

## Is Apps Lab secure enough?

It is practical for trusted consumer desktop apps on a personal device, but not strong enough for untrusted code or managed devices (which `bw.java` and `dfu.d()` block).

| Dimension | What holds | Gap |
| --- | --- | --- |
| Outer sandbox | Every guest process stays inside one `untrusted_app` UID under Android SELinux and platform seccomp; fake root adds zero host capabilities. | Shared host kernel (`6.18.21`) handles guest syscalls directly; `vendor_boot_a` sets `proc_mem.force_override=ptrace`, and `lapis` opens `/dev/dri/renderD128` (`gpu_device_202604`) to `untrusted_app_all`. |
| Per-app confinement | `libguestrun_loader.so` kills children that bypass `guestrun`; `LINUXD_APP_SANDBOX=1` (`linuxd-sandbox-init`) applies Landlock (checking ABI >= 6 in `efc.java`). | `ptrace` path rewriting is weaker than kernel namespaces or a hypervisor (for example, user-space TOCTOU races), so confinement leans on SELinux and Landlock. |
| Permission blast radius | `ia32_emulation=false`, `vsyscall=none`, and `setrlimit nproc 8192 8192` reduce x86 syscall and fork-bomb exposure. | All guest apps share one Android UID. Any app reaching `/run/linuxd-host/*` passes `SO_PEERCRED` (`peer_uid == self_uid`) and shares `MANAGE_EXTERNAL_STORAGE`, `CAMERA`, `RECORD_AUDIO`, `SYSTEM_ALERT_WINDOW`, clipboard, and `linuxd-secretd`. |
| Software supply chain | `build-native.sh` checks `/usr/local/src/linuxd/MANIFEST` with SHA-256 before compiling guest daemons. | Debian APT, third-party `debrepo` sources, GitHub `AppImage`s, and on-device builds all run inside the same shared UID. |

## Why not use AVF and pKVM?

Googlebook OS already ships AVF, `crosvm`, and `pKVM` (`kvm-intel.pkvm=1`) on the same image for `VmTerminalAppGoogle`. Apps Lab skips AVF for five practical trade-offs:

| Factor | Trade-off against AVF / pKVM |
| --- | --- |
| Memory and startup | An AVF VM reserves guest RAM and boots a second kernel and init. Running on the host kernel gives fast launch, shared page cache, and native LMKD priority via `LinuxSlot0..31Service` (`oom_score_adj`). |
| GPU and display | Under pKVM, guest memory is unshared by default, complicating `virtio-gpu` and zero-copy swapchains. On the host kernel, `lapis` opens Intel `/dev/dri/renderD128` directly with 3-slot `AHardwareBuffer` swapchains, and `arm64` passes dma-buf and `sync_file` fds over `SCM_RIGHTS`. |
| Host integration | VMs add NAT networking (breaking `localhost` OAuth and VPN routing), `virtio-fs` overhead, and complex USB/camera passthrough. Host-kernel guests share Android's network stack, direct folder binds, dup'd `usbfs` fds, and local `AF_UNIX` sockets. |
| Update cadence | `VmTerminalAppGoogle` is coupled to `com.google.android.virt.apex`, `vmlauncher_app` SELinux policy, and OS/Mainline updates. Apps Lab updates out-of-band from `gstatic.com` via the 421 KiB updater for fast compositor, quirk, Mesa, and recipe fixes. |
| Product split | `VmTerminalAppGoogle` covers developer workloads needing a real Linux kernel, Docker, or VM isolation; Apps Lab targets consumer GUI apps where speed, RAM efficiency, and window integration matter most. |
