## fgetpriority

A small arm64 LKM for getpriority / ioprio hiding.

This repository's `Build A05m 4.19.191 LKM` GitHub Actions workflow builds **only** for one specific phone kernel: the non-GKI Linux **4.19.191** `Image` on the **Samsung Galaxy A055F (SM-A055F, MT6768)**. It does **not** build the upstream GKI DDK matrix.

> **Do not use generic GKI builds on this phone.** A `.ko` built for `android12-5.10`, `android13-5.10/5.15`, `android14-5.15/6.1`, `android15-6.6`, `android16-6.12`, `android17-6.18`, or any stock upstream GKI module zip will **not** load on this `4.19.191` kernel. Their vermagic, kernel release, structure layouts and module-version CRCs differ.

### Exact target Image identity

| Item | Value |
| --- | --- |
| Device | Samsung Galaxy A055F (SM-A055F), MT6768 |
| Kernel release (`uname -r` / `UTS_RELEASE`) | `4.19.191` (`VERSION=4`, `PATCHLEVEL=19`, `SUBLEVEL=191`) |
| Phone's Image size | `34535424` bytes |
| Phone's Image sha256 | `8594fb3b1cde306a8be6087a4b6e5591e2fa8ce33a5540de9cdc41bb3a902878` |
| Kernel source repository | `https://github.com/Tiego80/kernel_samsung_a05m` |
| Integration commit (`KERNEL_REF`) | `3efdbc5cbc23a8b955d71b023ce0611fcf911bfa` |
| OSS source asset | Release asset `Kernel.tar.gz`, tag `oss-A055FXXS5CXF4` |
| OSS tarball sha256 / size | `284aefc92a79ef49878ebb9fa11e47e1fe01651bf76daf89eacfab46a97255ec` / `218326645` bytes |
| CXF4 update overlay asset | `A055FXXS5CXF4_Kernel.tar.gz`, same release tag (`28` updated, `0` new files, `0` `.patch` files) |
| CXF4 overlay sha256 / size | `0abe6e30dbd7a7aef63a4a268ede81223f713245b594fd43c0e122282fb1f0d9` / `375080` bytes |
| Connectivity port | G85-JDM `connectivity/{bt,wlan,fmradio,gps,connfem}` plus `common` glue and G85 `Makefile`, `Kconfig`, `common/wmt_build_in_adapter.c` |
| Root stack | KernelSU-Next legacy `e5f5ec998de88b9fc43c62cff8f7ae12d3f4800a` (`v3.4.0-legacy`, version `33327`, UAPI v5) + SUSFS `v2.4.0` NON-GKI + SELinux-hide v8 timing-parity |
| Hooks | `CONFIG_KSU_MANUAL_HOOK=y`; `CONFIG_KPROBES` and `CONFIG_KRETPROBES` off; KSU kprobe and syscall-table hooks off |
| Toolchain | Android clang **r383902** (clang `11.0.1`, `LLVM=1`, `LLVM_IAS=1`) + Arm GNU GCC **14.2** as in production CI |

The `G85` connectivity source directory tree used by the reconstruction is pinned by Git tree object `1c2f8842de9a18b4eee6637c1386db25462f8180` (identical between `linux-4.19.y` at run `50322630170` and `KERNEL_REF`). Reconstruction uses the pinned checkout's `scripts/oss-cxf4/kernel-delta.patch` + `apply-hook-fixups.py` and `scripts/kernelsu/setup-kernelsu.sh` at `KERNEL_REF`, extracted outside any Git worktree (as production did, under `$RUNNER_TEMP/oss-cxf4`) so `CONFIG_LOCALVERSION_AUTO=y` does not append a fork's `-g<hash>`/`-dirty` suffix to `4.19.191`.

### Kernel preparation, `CONFIG_MODVERSIONS=y` and `Module.symvers`

1. `a05m_defconfig` from the OSS tree plus the exact production root/board override set is applied with `ARCH=arm64` and clang r383902, followed by `olddefconfig` and `headers_install`.
2. The workflow runs **`modules_prepare`** and a quick pre-Image external LKM compile check to catch compile issues early.
3. This target has **`CONFIG_MODVERSIONS=y`** (and `CONFIG_MODULE_SIG` is off). **`modules_prepare` by itself does not produce `Module.symvers`**, and external LKM modpost needs `Module.symvers` for kernel symbol CRCs. Therefore CI also builds the **exact production `Image` target** (`make O=... ... Image`), which links `vmlinux` and writes the prepared build tree's `Module.symvers`. That full link is the "equivalent" preparation required for matching modversions on this kernel.
4. It builds `fgetpriority.ko` out of tree (`Makefile.ddk` forwarding `KDIR`, `KOUT`/`O`, and `CONFIG_FGETPRIORITY=m` into `kernel/Makefile`) against that exact source/output pair using `LLVM=1 LLVM_IAS=1` and the full path to clang r383902 (`CC="$CLANG_BIN/clang"`, `LD="$CLANG_BIN/ld.lld"`, `AR=...`, `CROSS_COMPILE` pointing to Arm GCC `14.2` for GNU binutils fallback), just like production's `Image` make.
5. Fresh kernel links embed their own build timestamp (and Samsung `mkcompile_h` build stamp / `.version` counter) in `LINUX_COMPILER`, so a newly linked kernel `Image` is **not byte-identical** (`sha256` differs) to the prebuilt phone `Image` even when its source, config, size and vermagic match. CI records both hashes honestly instead of pretending they are the same file.

### Verified reference comparison (run `50635663133`)

In the passing CI run, `actions/download-artifact@v8` downloaded the real production workflow artifact `samsung-a05m-OSS-CXF4-ksun-susfs-v8-wifi-bt-fix` from run `50322630170` (`artifact id 17239381833`, `Tiego80/kernel_samsung_a05m`):

- The `Image` inside it matched the exact target size `34535424` bytes and sha256 `8594fb3b1cde306a8be6087a4b6e5591e2fa8ce33a5540de9cdc41bb3a902878`.
- Our prepared (and `Image`-synced) `.config` matched the config **embedded inside that exact reference Image** via `scripts/extract-ikconfig` with **0 diff lines**.
- The freshly built build-tree `Image` had size **`34535424` bytes** — identical to the reference Image's byte size. Its sha256 was `8038c89ce116245bd895e40e4f90b5bc7d2f546e34da8cb5512211829d50e2ea` (differs only because of build timestamp/version-string embedding during link).
- The built `.ko` measured `20368` bytes after `llvm-strip -d` (sha256 `c2a2bf4bf35e403acd613f860002e42515e5cbfcda51cb511002d47d2c41cd56`), with vermagic `4.19.191 SMP preempt mod_unload modversions aarch64`.

Note on `.config` compiler lines vs build compiler: just like production CI, `a05m_defconfig` + `./scripts/config` overrides + `olddefconfig` run in the OSS tree whose kbuild `Makefile` sets `CC = $(CROSS_COMPILE)gcc` (so at `olddefconfig` time `Kconfig` evaluates the `CROSS_COMPILE` GCC toolchain). Production then passed `LLVM=1 LLVM_IAS=1 CC=<clang r383902> LD=<ld.lld> ...` on the command line for `make Image` (which also runs `syncconfig` with that `CC` before compiling/linking `vmlinux` and generating `Module.symvers` CRCs). We use the same command-line `LLVM=1 CC=...` setup for `modules_prepare`, `Image` and the external LKM build, so the LKM is compiled with the same clang r383902 compiler settings as `vmlinux`. CI does **not** assert `CONFIG_CC_IS_CLANG` text lines that production itself never asserted.

### Expected vermagic and `KALLSYMS` checks

Expected `.ko` vermagic (hard-asserted by CI against the actual built `.ko`):

```text
4.19.191 SMP preempt mod_unload modversions aarch64
```

- First field must be **`4.19.191`** (no GKI `androidX-...` suffix, no `+`/`-g...` git suffix).
- `SMP preempt mod_unload modversions` come from `CONFIG_SMP=y`, `CONFIG_PREEMPT=y`, `CONFIG_MODULE_UNLOAD=y`, `CONFIG_MODVERSIONS=y`.
- `aarch64` comes from `MODULE_ARCH_VERMAGIC` (`arch/arm64/include/asm/module.h`).

CI fails the build if any of these prepared-tree `.config` lines are wrong:

```text
CONFIG_KALLSYMS=y
CONFIG_KALLSYMS_ALL=y
CONFIG_MODULES=y
CONFIG_MODVERSIONS=y
```

Why `CONFIG_KALLSYMS_ALL=y` matters here:

- `fgetpriority` resolves `init_user_ns` at init time through `kallsyms_lookup_name` (`resolve_init_user_ns()` in `kernel/routine.h`). `init_user_ns` is a **data** symbol; without `KALLSYMS_ALL` it is normally absent from kallsyms and module init fails (`-ENOENT`).
- On this 4.19 kernel `kallsyms_lookup_name` itself is **not `EXPORT_SYMBOL`** for modules, so the LKM receives its runtime address via the `kallsyms_lookup_name_fn` parameter (or falls back to its built-in scanner). `kernel/README.md` documents the manual parameter line and `module/service.sh` passes it automatically.

`KALLSYMS` and `KALLSYMS_ALL` are checked directly in `$KOUT/.config` after `olddefconfig` (not skipped by Kconfig-existence probes). All root/SUSFS/manual-hook values listed above are asserted as literal `.config` lines.

### Getting and flashing the module

Run **Build A05m 4.19.191 LKM**: open/update a pull request (or push to `master` for matching paths), or use `workflow_dispatch` once the workflow file is on the default branch (`workflow_dispatch` from the branch via API requires GitHub to have registered the workflow on the default branch first).

Each successful run uploads two workflow artifacts (both uploaded with `archive: false`, so each artifact is the direct file itself without an outer wrapper zip):

- **`SM-A055F-4.19.191_arm64_fgetpriority.ko`** — the raw `.ko` file. Use for manual `insmod` testing only (see cautions below).
- **`fgetpriority_v0.0.4_SM-A055F_4.19.191.zip`** — the flashable Magisk/KernelSU module zip.

The flashable zip has standard module layout at zip root (`module.prop`, `customize.sh`, `service.sh`, `uninstall.sh`) and puts the module at **`ko/fgetpriority.ko`**, which is where `module/service.sh` looks for it. It contains **only** this `4.19.191` build — no GKI `.ko` variants.

To install:

1. Open Magisk (or KernelSU-Next) → Modules → **Install from storage** and pick `fgetpriority_v0.0.4_SM-A055F_4.19.191.zip`.
2. `customize.sh` aborts installation unless `uname -r` equals `4.19.191` and `ko/fgetpriority.ko` exists.
3. Reboot. `module/service.sh` looks up `kallsyms_lookup_name` in `/proc/kallsyms`, runs `insmod ko/fgetpriority.ko kallsyms_lookup_name_fn=<addr>`, and falls back to `ksud insmod ...` if plain `insmod` fails.

This workflow also supports an **optional** release: manual dispatch with `publish_release=true` (and optionally `release_tag`). The default release tag is `sm-a055f-4.19.191-v<version>`, never the upstream `v0.0.4` tag. `publish_release` defaults to `false`, so normal CI runs only upload workflow artifacts.

### Manual `insmod` with `kallsyms_lookup_name_fn`

From `kernel/README.md`:

```shell
#!/bin/sh

kptr_set=$(cat /proc/sys/kernel/kptr_restrict)
echo 1 > /proc/sys/kernel/kptr_restrict
addr=$(grep " kallsyms_lookup_name$" /proc/kallsyms | awk {'print "0x"$1'})
echo $kptr_set > /proc/sys/kernel/kptr_restrict

insmod fgetpriority.ko kallsyms_lookup_name_fn="$addr"
```

Or directly if `/proc/kallsyms` is readable with real addresses:

```shell
insmod fgetpriority.ko kallsyms_lookup_name_fn="$(grep ' kallsyms_lookup_name$' /proc/kallsyms | awk '{print "0x"$1}')"
```

**Caution before manual loading:**

- If you flashed the zip and `service.sh` has already loaded the module, do **not** run `insmod` a second time in the same boot.
- `fgetpriority` hides its own kobject in `/sys/module` after init (`kobject_del`), so it can be absent from `lsmod` even while active.
- The target kernel disables `CONFIG_KPROBES`. The module's fallback kprobe path therefore cannot register probes on this kernel (`register_kprobe` is not available); runtime hooking relies on its raw arm64 branch-patching path (`aarch64_insn_patch_text`, `aarch64_insn_gen_branch_imm`, `find_user`, `free_uid` resolved through kallsyms).
- CI verifies source reconstruction, config, `Module.symvers` CRCs, `vermagic` and ELF contents on GitHub-hosted runners. **CI does not have physical phone hardware attached and does not claim to have boot-tested or insmod-tested on your phone.**

You can inspect a built `.ko` on a computer with:

```sh
modinfo -F vermagic SM-A055F-4.19.191_arm64_fgetpriority.ko
# or
strings SM-A055F-4.19.191_arm64_fgetpriority.ko | grep '^vermagic='
```

## Credits

- [backslashxx](https://github.com/backslashxx) - Initial project owner
- [KodateMitsuru](https://github.com/KodateMitsuru) - LKM installation script and other indirect contributions
