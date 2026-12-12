---
layout: post
title: "Android Emulator 37.4 Graphics Architecture Changes on macOS (Late 2026)"
date: 2026-12-12 00:00 +0800
tags: [android, emulator, macos, vulkan, mesa, gfxstream, kosmickrisp, angle, ai-assist]
mermaid: true
unnumbered_sections: true
---

Between August and November 2026, the Android Emulator replaced its macOS host graphics backends. This post compares `Emulator 37.4.3` Canary (December 8, 2026 snapshot) against `Emulator 37.1.x` from mid-2026. `gfxstream` itself stays in place.

`Emulator 37.1.x` used MoltenVK for hardware Vulkan and SwiftShader for software Vulkan. Images needing GLES 3.1 fell back to CPU SwANGLE because macOS OpenGL stopped at 4.1. On Apple Silicon Macs running macOS 26 with Metal 4, `37.4.3` defaults to **KosmicKrisp** (`kk`, Mesa's Vulkan-over-Metal driver). It runs GLES 3.1 through **ANGLE on Vulkan** and uses **Mesa Lavapipe** for software rendering.

## Before vs. now: the macOS graphics stack

Inside the Android guest VM, the GPU stack stays the same. Guest Vulkan still uses **Mesa's `gfxstream` Vulkan ICD** (`vulkan.ranchu.so`) on Mesa's `vk_instance`/`vk_device` runtime. Android builds it from `external/mesa3d/src/gfxstream/guest/vulkan/Android.bp` into `/vendor/lib[64]/hw/vulkan.ranchu.so`. Legacy GLES/EGL encoders (`libEGL_emulation`, `libGLESv1_CM_emulation`, and `libGLESv2_emulation`) remain in `hardware/google/gfxstream/guest/`. Only the macOS host backend and memory-emulation glue changed:

```mermaid
flowchart TB
    subgraph before["Before (Emulator 37.1.x, mid-2026)"]
        direction TB
        B_App["Apps / SurfaceFlinger / Guest ANGLE"]
        B_VK["vulkan.ranchu.so<br/>(Mesa gfxstream VK ICD)"]
        B_Enc["ResourceTracker + 2-pass VkEncoder<br/>(CommandBufferStagingStream)"]
        B_GLES["libGLESv2_emulation<br/>(hardware/google/gfxstream/guest)"]
        B_Trans["HostConnection / VirtGpu<br/>(virtio-gpu + ASG ring)"]
        B_Host["gfxstream host<br/>(VkDecoder + GLES Translator)"]
        B_HostVK["Non-Mesa Host VK:<br/>MoltenVK (portability_subset)<br/>or SwiftShader VK (SW)"]
        B_HostGL["macOS OpenGL 4.1 (max GLES 3.0)<br/>or CPU SwANGLE (API 35+ GLES 3.1)"]
        B_Out["Apple Metal / CPU"]

        B_App -->|"VK"| B_VK --> B_Enc --> B_Trans
        B_App -->|"legacy GLES"| B_GLES --> B_Trans
        B_Trans --> B_Host
        B_Host --> B_HostVK --> B_Out
        B_Host --> B_HostGL --> B_Out
    end

    subgraph now["Emulator 37.4.3 (Dec 2026, macOS 26 / Metal 4 Apple Silicon)"]
        direction TB
        N_App["Apps / SurfaceFlinger (skiavk or Graphite) / Guest ANGLE"]
        N_VK["vulkan.ranchu.so<br/>(Mesa gfxstream VK ICD)"]
        N_Enc["ResourceTracker + 2-pass VkEncoder<br/>(CommandBufferStagingStream)"]
        N_GLES["libGLESv2_emulation<br/>(hardware/google/gfxstream/guest)"]
        N_Trans["HostConnection / VirtGpu<br/>(virtio-gpu + ASG ring)"]
        N_Host["gfxstream host<br/>(VkDecoder + __APPLE__ synthetic<br/>DEVICE_LOCAL + 16 KB blobs)"]
        N_ANGLE["Host ANGLE on Vulkan<br/>(API 35+ GLES 3.1)"]
        N_KK["VulkanDispatch (libvulkan.dylib)<br/>-> Mesa KosmicKrisp (Metal 4)<br/>or Mesa Lavapipe (CPU)"]
        N_Pres["ExternalMemory::Mode::Metal<br/>(MTLHeap ColorBuffer -> Window / Stream)"]

        N_App -->|"VK"| N_VK --> N_Enc --> N_Trans
        N_App -->|"legacy GLES"| N_GLES --> N_Trans
        N_Trans --> N_Host
        N_Host --> N_ANGLE --> N_KK
        N_Host --> N_KK --> N_Pres
    end
```

| Layer | Before (`Emulator 37.1.x`, mid-2026) | Now (`Emulator 37.4.3`, Dec 2026) |
| --- | --- | --- |
| **Guest VM stack** | Mesa `vulkan.ranchu.so` (`ResourceTracker`, `VkEncoder`), `libGLESv2_emulation`, `HostConnection`/`VirtGpu` | Same guest stack |
| **Mesa's role** | Guest Vulkan ICD only (`vulkan.ranchu.so`) | Guest Vulkan ICD plus both host ICDs (KosmicKrisp and Lavapipe) |
| **Hardware Vulkan** | MoltenVK (`VK_KHR_portability_subset`, single-queue `MVK_CONFIG_*` flags) | Mesa **KosmicKrisp** on Metal 4 Apple Silicon (MoltenVK kept only as non-Metal-4 `-gpu host` fallback) |
| **Software Vulkan** | SwiftShader Vulkan (`vk_swiftshader`) | Mesa **Lavapipe** (`libvulkan_lvp`; SwiftShader Vulkan removed) |
| **Host GLES ≤ 3.0** | Deprecated macOS OpenGL 4.1 (`CGL`) | Deprecated macOS OpenGL 4.1 (or Guest ANGLE over Vulkan) |
| **Host GLES 3.1 (API 35+)** | CPU **SwANGLE** (`swangle`) fallback in `-gpu auto` | Hardware **ANGLE on Vulkan** (`ANGLE_DEFAULT_PLATFORM=vulkan`) → KosmicKrisp → Metal 4 |
| **`gfxstream` host memory** | Relied on MoltenVK's `DEVICE_LOCAL`-only type; 4 KB blob rounding | Synthetic guest `DEVICE_LOCAL` type + 16 KB alignment + Apple `shm_open` fixes |

### How the Android guest reaches the macOS host

Each guest Vulkan frame crosses the VM boundary in five stages:

1. **Loader discovery and Mesa dispatch:** With `ro.hardware.vulkan=ranchu`, Android opens `/vendor/lib64/hw/vulkan.ranchu.so`. Calls route through Mesa's generated device dispatch tables in `gfxstream_vk_device.cpp` and `gfxstream_vk_cmd.cpp`.
2. **Guest state tracking (`ResourceTracker`):** `external/mesa3d/src/gfxstream/guest/vulkan_enc/ResourceTracker.cpp` reads host capabilities (`mCaps.vulkanCapset`, including `deferredMapping` and `noRenderControlEnc`). It handles `vkAllocateMemory`, `vkMapMemory`, and `AHardwareBuffer` (`gralloc` / `minigbm`) imports. Each submission also gets a monotonic `nextSeqno()` and a per-thread `VkEncoder`.
3. **Two-pass encoding and local batching (`VkEncoder`):** `VkEncoder` walks variable-length `pNext` chains twice because packet sizes vary. `VulkanCountingStream` measures packet bytes, and `VulkanStreamGuest` writes payloads from a scratch `BumpPool`. Draw calls (`vkCmd*`) record into `CommandBufferStagingStream` with an 8-byte host-read header and flush on `vkQueueSubmit`.
4. **VM transport (`HostConnection` / `VirtGpu`):** `ro.boot.hardware.gltransport` picks `virtio-gpu-asg`, `virtio-gpu-pipe`, `asg`, or `pipe`. Commands move over the **AddressSpaceGraphics (ASG)** shared-memory ring and **`virtio-gpu`** (`execBuffer` and `RESOURCE_CREATE_BLOB`). Host-visible `VkDeviceMemory` maps into the guest over `virtio-gpu` or `goldfish_address_space` for direct `mmap`.
5. **macOS host decoding and presentation:** `RenderThread` passes the stream to `VkDecoder`, which unboxes handles in `vk_decoder_global_state.cpp`. Next, `vk_emulated_physical_device_memory.cpp` applies `__APPLE__` `DEVICE_LOCAL` and 16 KB rules before calling `VulkanDispatch` → `libvulkan.dylib` → **KosmicKrisp** → **Metal 4**. Swapchain `AHardwareBuffer` images point to host `ColorBuffer` objects (`ExternalMemory::Mode::Metal` `MTLHeap`), avoiding CPU readback in SurfaceFlinger and `RanchuHWC`.

When `GuestAngle` is on, Guest ANGLE translates GLES to Vulkan inside Android and calls `vulkan.ranchu.so`. When `GuestAngle` is off, GLES goes through `libGLESv2_emulation` to **Host ANGLE on Vulkan** on macOS.

## Why swap out MoltenVK and OpenGL 4.1

### Why a drop-in KosmicKrisp swap failed on `37.1.x`

Pointing `Emulator 37.1.x` at `libkosmickrisp_icd.json` fails and leaves GLES 3.1 on the CPU:

- **Unified memory vs. tiled images:** KosmicKrisp exposes one `DEVICE_LOCAL | HOST_VISIBLE` memory type, and Metal asserts (`kk_image_plane_bind`) when tiled images bind to host-pointer blobs.
- **16 KB alignment and `shm_open` restarts:** Old `gfxstream` rounded blobs to 4 KB instead of 16 KB and leaked `shm_open` names after crashes.
- **CPU GLES 3.1 fallback:** Swapping the ICD left API 35+ GLES 3.1 on CPU SwANGLE until `emugl_config.cpp` wired Host ANGLE to KosmicKrisp.
- **Metal 4 gating and guest shims:** `hasMetal4()` must route older Macs to Lavapipe or MoltenVK, while `gfxstream` keeps legacy `VK_MVK_moltenvk` and topology-restart workarounds.

### What the new stack gains

- **Hardware GLES 3.1:** API 35+ images run on KosmicKrisp and Metal 4 instead of CPU SwANGLE or OpenGL 4.1.
- **Full Vulkan queues and descriptors:** Emulator Vulkan runs without MoltenVK's single-queue (`MVK_CONFIG_VK_SEMAPHORE_SUPPORT_STYLE=0`) or argument-buffer limits.
- **One Mesa upstream:** Guest `vulkan.ranchu.so` plus host KosmicKrisp and Lavapipe come from Mesa, replacing SwiftShader Vulkan, `moltenvk.py`, and `lavapipe.py`.
- **Upstream macOS CI:** `google/gfxstream` builds and runs Metal-backed host Vulkan tests directly on macOS.

## Host Vulkan: KosmicKrisp and Lavapipe

Apple ships only Metal on macOS. Previously, `external/qemu` built MoltenVK and SwiftShader Vulkan from in-tree scripts (`moltenvk.py` and `lavapipe.py`). In October 2026, the emulator dropped both build scripts and SwiftShader Vulkan, switching to prebuilt Mesa ICDs for hardware and software Vulkan.

### Metal 4 gating and ICD selection

Driver selection starts in `external/qemu/android/emu/feature/src/android/opengl/macTouchOpenGL.m` with `hasMetal4Native()` (exposed as `android::opengl::hasMetal4()`). It checks and caches two conditions: the host is macOS 26.0.0 or newer (`isOperatingSystemAtLeastVersion`), and `MTLCreateSystemDefaultDevice()` supports `MTLGPUFamilyMetal4`.

From there, `emuglConfig_init()` and `emuglConfig_setupEnv()` in `external/qemu/android/android-ui/modules/aemu-gl-init/src/android/opengl/emugl_config.cpp` choose the ICD:

```mermaid
flowchart TD
    Start["-gpu mode on macOS"] --> Arch{"Apple Silicon?<br/>(__arm64__)"}
    Arch -->|No: Intel Mac| ForceLvp["Force Mesa software Vulkan (lavapipe)"]
    Arch -->|Yes| Mode{"Requested GPU mode"}
    Mode -->|"auto"| CheckM4{"Windowed and<br/>hasMetal4()?"}
    CheckM4 -->|"Yes (+ sufficient driver)"| KK["Mesa KosmicKrisp<br/>(ANDROID_EMU_VK_ICD=kosmickrisp)"]
    CheckM4 -->|No| Lvp["Mesa Lavapipe<br/>(ANDROID_EMU_VK_ICD=lavapipe,<br/>unless XR keeps host)"]
    Mode -->|"host"| HostM4{"hasMetal4()?"}
    HostM4 -->|Yes| KK
    HostM4 -->|No| MVK["Non-Mesa fallback:<br/>ANDROID_EMU_VK_ICD=moltenvk"]
    Mode -->|"swangle / swiftshader / lavapipe"| Lvp
    KK -.->|"override via ANDROID_EMU_VK_SELECT_ICD"| Custom["Custom ICD string"]
```

On `-gpu host` or a windowed Metal 4 `-gpu auto` launch, `emuglConfig_setupEnv()` sets `ANDROID_EMU_VK_ICD=kosmickrisp` unless `ANDROID_EMU_VK_SELECT_ICD` overrides it. Software modes (`swangle`, `swiftshader`), `-no-window`, non-Metal-4 `-gpu auto` outside XR, and all Intel Macs set `ANDROID_EMU_VK_ICD=lavapipe`.

### How gfxstream loads and runs KosmicKrisp

In `hardware/google/gfxstream/host/vulkan/vulkan_dispatch.cpp`, the loader searches `lib64/vulkan/` for `libvulkan.dylib` (or uses `ANDROID_EMU_VK_LOADER_PATH`) and populates `VulkanDispatch` via `vkGetInstanceProcAddr`.

- **`kosmickrisp`:** `vulkan_dispatch.cpp` points the loader at `libkosmickrisp_icd.json` (`libvulkan_kosmickrisp.dylib`) and sets `MESA_KK_DEBUG=1` when `ANDROID_EMUGL_VERBOSE=1`. It omits all `MVK_CONFIG_*` environment variables.
- **`moltenvk`:** When forcing `-gpu host` without Metal 4, `vk_common_operations.cpp` sets `useMoltenVK` (`mInstanceSupportsMoltenVK`) and enables `VK_KHR_portability_subset`, `VK_EXT_metal_objects`, and `VK_KHR_portability_enumeration`. `vulkan_dispatch.cpp` also applies single-queue and `MVK_CONFIG_USE_MTLHEAP=1` env overrides.
- **`lavapipe`:** `vulkan_dispatch.cpp` points the loader at `lvp_icd.json` (`libvulkan_lvp.dylib`). Because Lavapipe lacks `R4G4B4A4_UNORM`, `vk_common_operations.cpp` substitutes `B4G4R4A4_UNORM`.

After creating the host device, `VkDecoder` (`hardware/google/gfxstream/host/vulkan/vk_decoder.cpp`) decodes guest commands. It unboxes handles in `vk_decoder_global_state.cpp` and dispatches through `VulkanDispatch` to `libvulkan_kosmickrisp.dylib` → Metal 4.

### External memory and macOS compatibility shims

- **`VK_MVK_moltenvk` shim for `AHardwareBuffer`:** `VkEmulation::getMtlResourceFromVkDeviceMemory()` exports `MTLHeap`/`MTLResource` handles through `VK_EXT_external_memory_metal` (`vkGetMemoryMetalHandleEXT`). Older guest images check for `VK_MVK_moltenvk` before using `AHardwareBuffer` external memory, so `vk_decoder_global_state.cpp` advertises it whenever `ExternalMemory::Mode::Metal` is active.
- **Stripping primitive restart:** On `__APPLE__`, `vk_decoder_global_state.cpp` strips `VK_EXT_primitive_topology_list_restart` and clears list/patch restart bits to prevent GPU stalls on KosmicKrisp.

## GLES 3.1 with ANGLE on Vulkan

macOS desktop OpenGL stops at 4.1, which lacks compute shaders for GLES 3.1. Previously, API 35+ (and API 37+) images needing GLES 3.1 without `GuestAngle` fell back to CPU `swangle` under `-gpu auto`.

Starting in November 2026, `emuglConfig_init()` checks if `vulkan_mode_selected` is `"host"` when `gles_mode_selected` resolves to `"host"` on macOS. For API 35+ AVDs without `GuestAngle`, `emuglConfig_init()` selects `"angle"`. Then `emuglConfig_setupEnv()` sets `ANGLE_DEFAULT_PLATFORM=vulkan` and `ANDROID_EGL_ON_EGL=1`. Guest GLES 3.1 calls decode through `gfxstream` into Host ANGLE on Vulkan, running on KosmicKrisp and Metal 4. Non-Metal-4 hosts still fall back to `swangle`.

```mermaid
flowchart TB
    subgraph before_gl["Before (API 35+ without GuestAngle)"]
        direction TB
        B_App["Guest GLES 3.1 App"]
        B_Dec["gfxstream GLES Decoder<br/>(macOS GL 4.1 lacks compute)"]
        B_SwA["Host SwANGLE<br/>(ANGLE_DEFAULT_PLATFORM=swiftshader)"]
        B_CPU["CPU SwiftShader"]
        B_App --> B_Dec --> B_SwA --> B_CPU
    end

    subgraph now_angle["Emulator 37.4.3: ANGLE on Vulkan (Metal 4)"]
        direction TB
        N_App["Guest GLES 3.1 App"]
        N_Dec["gfxstream GLES Decoder"]
        N_Ang["Host ANGLE<br/>(ANGLE_DEFAULT_PLATFORM=vulkan<br/>ANDROID_EGL_ON_EGL=1)"]
        N_VK1["Vulkan Loader -> Mesa KosmicKrisp"]
        N_M41["Apple Metal 4 GPU"]
        N_App --> N_Dec --> N_Ang --> N_VK1 --> N_M41
    end

    subgraph guest_angle["Alternative: GuestAngle Enabled"]
        direction TB
        G_App["Guest GLES 3.1 App"]
        G_Ang["Guest ANGLE<br/>(GLES -> Vulkan in guest)"]
        G_Mesa["Mesa gfxstream Guest VK ICD<br/>(vulkan.ranchu.so)"]
        G_Dec["gfxstream VkDecoder"]
        G_VK2["Vulkan Loader -> Mesa KosmicKrisp"]
        G_M42["Apple Metal 4 GPU"]
        G_App --> G_Ang --> G_Mesa --> G_Dec --> G_VK2 --> G_M42
    end
```

## Upstream gfxstream fixes for macOS

From August to November 2026, `google/gfxstream` landed four upstream fixes built on [our earlier macOS post](/2026/11/21/gfxstream-on-macos.html). `Emulator 37.4.3` syncs all four into `hardware/google/gfxstream`:

- **Synthetic `DEVICE_LOCAL` type on unified memory:** Unlike MoltenVK, KosmicKrisp exposes one unified memory type (`DEVICE_LOCAL | HOST_VISIBLE`). Metal cannot bind tiled images to imported host-pointer system blobs (`kk_image_plane_bind` asserts). Behind `__APPLE__`, `vk_emulated_physical_device_memory.cpp` synthesizes a guest-only `DEVICE_LOCAL` type for tiled images and remaps `vkGetDeviceImageMemoryRequirements` and `vkGetDeviceBufferMemoryRequirements`.
- **16 KB Apple Silicon system-blob alignment:** KosmicKrisp enforces a 16 KB `minImportedHostPointerAlignment` on Apple Silicon. In `vk_memory_allocation_helper.cpp`, `selectHostVisibleSharedMemoryStrategy()` rounds system blobs to `max(4096, minImportedHostPointerAlignment)` using the property from `vk_decoder_global_state.cpp`.
- **macOS `shm_open` PID and `O_EXCL` lifecycle:** `SharedMemory_posix.cpp` prefixes `shm_open` names with a slash and appends the PID to `shared-memory-vk-*`. It also unlinks stale names and passes `O_EXCL` so restarts after a crash avoid `ftruncate()` `EINVAL`.
- **Standalone macOS builds and CI:** `google/gfxstream` now compiles on macOS with Meson, CMake, and Bazel (`apple_support` Xcode toolchain and `-fno-objc-arc` for Objective-C files). Its Bazel workspace pulls Mesa via `third_party/mesa/mesa.MODULE.bazel` for Darwin `magma-gpu-rs` and `@rutabaga//:rutabaga_gfx_kumquat_server`, enabling Metal-backed CI tests.

```mermaid
flowchart TB
    subgraph mem_before["Before on Mesa KosmicKrisp (Unified Memory)"]
        direction TB
        MB_Img["Guest Tiled VkImage"]
        MB_Map["1:1 Map -> Host Type 0<br/>(DEVICE_LOCAL | HOST_VISIBLE)"]
        MB_Blob["SystemBlob (shm_open, 4 KB aligned)<br/>VK_EXT_external_memory_host"]
        MB_Fail["kk_image_plane_bind asserts<br/>+ 16 KB alignment mismatch"]
        MB_Img --> MB_Map --> MB_Blob --> MB_Fail
    end

    subgraph mem_now["After: __APPLE__ Memory Emulation"]
        direction TB
        MN_Tiled["Guest Tiled VkImage"]
        MN_Lin["Guest Host-Visible / Linear"]
        MN_AHB["ColorBuffer / AHB Swap"]

        MN_T0["Synthetic Guest Type 0<br/>(DEVICE_LOCAL only)"]
        MN_T1["Guest Type 1<br/>(DEVICE_LOCAL | HOST_VISIBLE)"]
        MN_ExtM["ExternalMemory::Mode::Metal<br/>(MTLHeap + VK_MVK_moltenvk shim)"]

        MN_Blob["SystemBlob (PID + O_EXCL shm_open)<br/>max(4096, 16 KB aligned)"]
        MN_KK["Mesa KosmicKrisp Unified Heap<br/>(direct GPU alloc vs host ptr)"]
        MN_Comp["Host Compositor / ANGLE"]

        MN_Tiled --> MN_T0 --> MN_KK
        MN_Lin --> MN_T1 --> MN_Blob --> MN_KK
        MN_AHB --> MN_ExtM --> MN_Comp
    end
```

### macOS memory layout

`EmulatedPhysicalDeviceMemoryProperties` in `vk_emulated_physical_device_memory.cpp` splits KosmicKrisp's single host memory type into three guest slots. Vulkan's strict-subset rule (`findIndexForNewMemoryType()`) orders both `DEVICE_LOCAL`-only slots ahead of the unified `HOST_VISIBLE` slot:

```mermaid
flowchart LR
    subgraph guest_types["Guest Memory Properties (37.4.3)"]
        direction TB
        GT0["Type 0: Synthetic __APPLE__<br/>DEVICE_LOCAL only<br/>(tiled VkImage, HOST_VISIBLE withheld)"]
        GT1["Type 1: Dedicated AHB<br/>DEVICE_LOCAL only<br/>(isReservedForAhbAllocations = true)"]
        GT2["Type 2: Host-Visible Unified<br/>DEVICE_LOCAL | HOST_VISIBLE |<br/>HOST_COHERENT | HOST_CACHED"]
    end

    subgraph host_types["Host KosmicKrisp Properties"]
        direction TB
        HT0["Host Type 0 (only type)<br/>DEVICE_LOCAL | HOST_VISIBLE |<br/>HOST_COHERENT | HOST_CACHED<br/>Heap 0: Unified LPDDR"]
    end

    subgraph backing["Host Memory Backing"]
        direction TB
        B_Tiled["Direct GPU Allocation<br/>(tiled MTLHeap, no host-ptr import)"]
        B_AHB["ExternalMemory::Mode::Metal<br/>(shared MTLHeap for ColorBuffer / AHB)"]
        B_Shm["SystemBlob / HeapMemory / Direct Map<br/>(16 KB-aligned shm_open or host ptr)"]
    end

    GT0 -->|"direct alloc"| HT0
    GT1 -->|"MTLHeap import"| HT0
    GT2 -->|"CPU-mappable"| HT0
    HT0 -->|"tiled VkImage"| B_Tiled
    HT0 -->|"ColorBuffer"| B_AHB
    HT0 -->|"linear / buffer"| B_Shm
```

Those three memory types span guest virtual memory, the macOS emulator process, and Apple Silicon unified RAM. Apple Silicon enforces 16 KB host-pointer alignment (`max(4096, minImportedHostPointerAlignment)` in `vk_memory_allocation_helper.cpp`), replacing old 4 KB rounding:

```mermaid
flowchart LR
    subgraph guest_va["Android Guest Address Space"]
        direction TB
        G_RAM["Guest VM DRAM<br/>(App Heap + CommandBufferStagingStream)"]
        G_ASG["ASG Shared Ring Pages<br/>(virtio-gpu / pipe command stream)"]
        G_PCI["PCI BAR / Direct-Map Window<br/>(RESOURCE_CREATE_BLOB mmap VAs,<br/>16 KB-aligned host-visible buffers)"]
        G_Opaque["Opaque GPU Handles (no guest VA)<br/>(Tiled VkImage + AHardwareBuffer refs)"]
    end

    subgraph host_va["macOS Host Process"]
        direction TB
        H_ASG["ASG Ring Buffer<br/>(read by RenderThread / VkDecoder)"]
        H_Shm["SystemBlob / SharedMemory Region<br/>(/shared-memory-vk-PID-ID, O_EXCL)<br/>[ 16 KB page | 16 KB page | ... ]<br/>(was 4 KB in 37.1.x -> alignment fail)"]
        H_Metal["Metal Handle Table<br/>(MTLResource_id / MTLHeap refs<br/>for Host ANGLE & Compositor)"]
    end

    subgraph phys_ram["Apple Silicon RAM (Metal 4)"]
        direction TB
        P_HostPtr["Host-Pointer-Imported Buffers<br/>(VK_EXT_external_memory_host,<br/>16 KB aligned, CPU+GPU coherent)"]
        P_Tiled["Private GPU-Tiled MTLHeap<br/>(KosmicKrisp optimal VkImage,<br/>never host-pointer imported)"]
        P_Swap["Shared Swapchain MTLHeap<br/>(ColorBuffer -> Metal 4 / Display,<br/>zero CPU readback)"]
    end

    G_RAM -.->|"encodes cmds"| G_ASG
    G_ASG <-->|"shared pages"| H_ASG
    G_PCI <-->|"direct mmap"| H_Shm
    H_Shm <-->|"host-ptr import"| P_HostPtr
    G_Opaque -.->|"synthetic Type 0"| P_Tiled
    G_Opaque -.->|"AHB / ColorBuffer"| H_Metal
    H_Metal <-->|"MTLHeap handle"| P_Swap
```

### How Mesa, upstream gfxstream, and external/qemu fit together

```mermaid
flowchart LR
    subgraph mesa_repo["Mesa (mesa/mesa / external/mesa3d)"]
        direction TB
        M_Guest["Guest Vulkan ICD<br/>(src/gfxstream/guest/vulkan -> vulkan.ranchu.so)"]
        M_ICDs["Host Vulkan ICDs<br/>(KosmicKrisp + Lavapipe)"]
        M_Magma["Darwin magma-gpu-rs<br/>+ virtgpu_kumquat_ffi"]
    end

    subgraph gfx_repo["Upstream google/gfxstream (hardware/google/gfxstream)"]
        direction TB
        G_Enc["Guest GLES Encoders<br/>(guest/GLESv1_enc, GLESv2_enc via Soong)"]
        G_Host["Host Backend<br/>(host/ libgfxstream_backend + VkDecoder)"]
        G_Bzl["Standalone Bazel Build & Tests<br/>(third_party/mesa/mesa.MODULE.bazel + kumquat)"]
    end

    subgraph qemu_repo["Android Emulator (external/qemu)"]
        direction TB
        Q_Build["CMake Emulator Build<br/>(links host/ + ANGLE)"]
        Q_Stage["lib64/vulkan/ Staging<br/>(emu-vulkan-config.cmake)"]
    end

    M_Guest -->|"Bazel @mesa for tests"| G_Bzl
    M_Magma -->|"macOS kumquat IPC"| G_Bzl
    G_Enc -->|"guest GLES protocol"| G_Host
    M_ICDs -->|"loaded at runtime"| G_Host
    M_ICDs -->|"staged as prebuilts"| Q_Stage
    G_Host -->|"compiled into emulator"| Q_Build
```

In `external/qemu`, `virtio-gpu-3d.c` still calls `gfxstream`'s C `stream_renderer_*` API directly rather than integrating `rutabaga_gfx` or `magma-gpu`. Upstream `google/gfxstream` pulls `rutabaga_gfx` only in its standalone Bazel workspace (`third_party/rutabaga/rutabaga.MODULE.bazel`) to build `kumquat_virtio` for VM-free macOS tests.

## Further reading

For file-by-file source walkthroughs across the `Emulator 37.4.3` tree (December 2026 snapshot), see [Android Emulator Internals](https://aospbooks.github.io/android-emulator-internal-book/):

- [Chapter 3: Running the Emulator](https://aospbooks.github.io/android-emulator-internal-book/03-running-the-emulator/) (`-gpu` selection, `-vulkan-validation`, and `-systemui-renderer`)
- [Chapter 12: Guest GPU Drivers](https://aospbooks.github.io/android-emulator-internal-book/12-guest-gpu-drivers/) (Mesa's `vulkan.ranchu.so`, `ResourceTracker`, `VkEncoder`, and `HostConnection` transports)
- [Chapter 13: Host Rendering](https://aospbooks.github.io/android-emulator-internal-book/13-host-rendering/) (`VulkanDispatch`, KosmicKrisp vs. MoltenVK, Lavapipe, and ANGLE on Vulkan)
