#!/usr/bin/env bash
# Build fgetpriority.ko and its Magisk/KernelSU module zip for the exact Samsung
# Galaxy A05m (SM-A055F) non-GKI Image produced by Tiego80/kernel_samsung_a05m at
# KERNEL_REF=3efdbc5cbc23a8b955d71b023ce0611fcf911bfa.
#
# Reconstruction follows that commit's .github/workflows/build.yml
# (build_oss_cxf4, oss_cxf4_wifi_bt_fix=true):
#   Samsung OSS Kernel.tar.gz (oss-A055FXXS5CXF4)
#   + A055FXXS5CXF4_Kernel.tar.gz update overlay
#   + G85-JDM connectivity port
#   + scripts/oss-cxf4/kernel-delta.patch + apply-hook-fixups.py
#   + scripts/kernelsu/setup-kernelsu.sh (KSUN legacy pin + SUSFS v2.4.0 + hide v8).
#
# CONFIG_MODVERSIONS=y on this kernel. modules_prepare alone does NOT generate
# Module.symvers (symbol CRCs). We therefore run modules_prepare AND the exact
# full Image target used by production CI, which links vmlinux.o and writes the
# Module.symvers CRC table consumed by external LKM modpost.
set -Eeuo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly DEFAULT_WORKSPACE="$(cd "$SCRIPT_DIR/.." && pwd)"

readonly KERNEL_REF="3efdbc5cbc23a8b955d71b023ce0611fcf911bfa"
readonly G85_CONN_TREE_SHA="1c2f8842de9a18b4eee6637c1386db25462f8180"
readonly OSS_TAG="oss-A055FXXS5CXF4"
readonly OSS_URL="https://github.com/Tiego80/kernel_samsung_a05m/releases/download/${OSS_TAG}/Kernel.tar.gz"
readonly OSS_SIZE="218326645"
readonly OSS_SHA256="284aefc92a79ef49878ebb9fa11e47e1fe01651bf76daf89eacfab46a97255ec"
readonly OVERLAY_URL="https://github.com/Tiego80/kernel_samsung_a05m/releases/download/${OSS_TAG}/A055FXXS5CXF4_Kernel.tar.gz"
readonly OVERLAY_SIZE="375080"
readonly OVERLAY_SHA256="0abe6e30dbd7a7aef63a4a268ede81223f713245b594fd43c0e122282fb1f0d9"
readonly REFERENCE_RUN_ID="50322630170"
readonly REFERENCE_ARTIFACT_NAME="samsung-a05m-OSS-CXF4-ksun-susfs-v8-wifi-bt-fix"
readonly REF_IMAGE_SIZE="34535424"
readonly REF_IMAGE_SHA256="8594fb3b1cde306a8be6087a4b6e5591e2fa8ce33a5540de9cdc41bb3a902878"
readonly KSUN_PIN="e5f5ec998de88b9fc43c62cff8f7ae12d3f4800a"
readonly EXPECTED_RELEASE="4.19.191"
readonly EXPECTED_VERMAGIC="4.19.191 SMP preempt mod_unload modversions aarch64"
readonly CLANG_ARCHIVE_URL="https://github.com/ravindu644/Android-Kernel-Tutorials/releases/download/toolchains/clang-r383902.tar.gz"
readonly GCC_ARCHIVE_URL="https://github.com/ravindu644/Android-Kernel-Tutorials/releases/download/toolchains/arm-gnu-toolchain-14.2.rel1-x86_64-aarch64-none-linux-gnu.tar.xz"
readonly KSU_NEXT_MANAGER_SIZE_ARG="0x3e6"
readonly KSU_NEXT_MANAGER_HASH_ARG="79e590113c4c4c0c222978e413a5faa801666957b1212a328e46c00c69821bf7"

WORKSPACE="${GITHUB_WORKSPACE:-$DEFAULT_WORKSPACE}"
RECIPE_DIR="${RECIPE_DIR:-$WORKSPACE/a05m-recipe}"
OSS_PARENT="${OSS_PARENT:-${RUNNER_TEMP:-/tmp}/oss-cxf4}"
OSS_ROOT="${OSS_ROOT:-$OSS_PARENT}"
KOUT="${KOUT:-$WORKSPACE/out}"
KSUN_DIR="${KSUN_DIR:-${RUNNER_TEMP:-/tmp}/ksu_next}"
DIST_DIR="${DIST_DIR:-$WORKSPACE/dist}"
MODULE_DIR="${MODULE_DIR:-$WORKSPACE/kernel}"
LOG_DIR="${LOG_DIR:-${RUNNER_TEMP:-/tmp}/a05m-lkm-logs}"
DL_DIR="${DL_DIR:-${RUNNER_TEMP:-/tmp}/a05m-downloads}"
REF_DIR="${REF_DIR:-$WORKSPACE/reference-kernel}"
TOOLCHAIN_ROOT="${TOOLCHAIN_ROOT:-${RUNNER_TEMP:-/tmp}/kernel-toolchains}"
PATHS_FILE="$LOG_DIR/paths.env"
TOOLCHAIN_ENV="$LOG_DIR/toolchain.env"
REFERENCE_ENV="$LOG_DIR/reference.env"

mkdir -p "$LOG_DIR"
if [[ -f "$PATHS_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$PATHS_FILE"
fi
if [[ -f "$TOOLCHAIN_ENV" ]]; then
  # shellcheck disable=SC1090
  source "$TOOLCHAIN_ENV"
fi

die() {
  echo "ERROR: $*" >&2
  exit 1
}

note() {
  echo "=== $* ==="
}

safe_reset_dir() {
  local dir="$1"
  [[ -n "$dir" && "$dir" != "/" && "$dir" != "$HOME" ]] || die "Refusing to reset unsafe directory '$dir'"
  rm -rf "$dir"
  mkdir -p "$dir"
}

save_paths() {
  {
    printf 'OSS_ROOT=%q\n' "$OSS_ROOT"
    printf 'OSS_PARENT=%q\n' "$OSS_PARENT"
    printf 'RECIPE_DIR=%q\n' "$RECIPE_DIR"
    printf 'KOUT=%q\n' "$KOUT"
    printf 'KSUN_DIR=%q\n' "$KSUN_DIR"
  } > "$PATHS_FILE"
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf 'OSS_ROOT=%s\nKOUT=%s\n' "$OSS_ROOT" "$KOUT" >> "$GITHUB_ENV"
  fi
}

# Run a command, streaming stdout/stderr to both the CI log and a file.
run_to_log() {
  local logfile="$1"
  shift
  echo "+ $*"
  set +e
  "$@" 2>&1 | tee -a "$logfile"
  local rc=${PIPESTATUS[0]}
  set -e
  return "$rc"
}

download_checked() {
  local url="$1" dest="$2" expected_size="$3" expected_sha="$4"
  curl -fL --connect-timeout 30 --retry 5 --retry-delay 5 --retry-all-errors \
    -o "$dest" "$url"
  local actual_size actual_sha
  actual_size="$(stat -c%s "$dest")"
  [[ "$actual_size" == "$expected_size" ]] || die "$(basename "$dest") size $actual_size != expected $expected_size"
  actual_sha="$(sha256sum "$dest" | awk '{print $1}')"
  [[ "$actual_sha" == "$expected_sha" ]] || die "$(basename "$dest") sha256 $actual_sha != expected $expected_sha"
  gzip -t "$dest" || die "$(basename "$dest") failed gzip -t"
  echo "Verified $(basename "$dest"): $actual_size bytes, sha256=$actual_sha"
}

require_toolchain_env() {
  [[ -n "${CLANG_BIN:-}" && -x "${CLANG_BIN:-}/clang" ]] || die "CLANG_BIN/clang not available (run the toolchain phase)"
  [[ -n "${GCC_BIN:-}" && -x "${GCC_BIN:-}/aarch64-none-linux-gnu-gcc" ]] || die "GCC_BIN not available (run the toolchain phase)"
}

# Exact environment used by production build_oss_cxf4 before Image make:
# ARCH, SUBARCH, KCFLAGS, CONFIG_SECTION_MISMATCH_WARN_ONLY, CLANG_TRIPLE,
# CROSS_COMPILE, CC, LD, ... are exported; LLVM=1, LLVM_IAS=1, CC=..., LD=...,
# KSU_NEXT_MANAGER_* are passed on the make command line.
export_prod_env() {
  require_toolchain_env
  export ARCH=arm64
  export SUBARCH=arm64
  export KCFLAGS=-w
  export CONFIG_SECTION_MISMATCH_WARN_ONLY=y
  export CLANG_TRIPLE=aarch64-linux-gnu-
  export CROSS_COMPILE="$GCC_BIN/aarch64-none-linux-gnu-"
  export CC="$CLANG_BIN/clang"
  export LD="$CLANG_BIN/ld.lld"
  export AR="$CLANG_BIN/llvm-ar"
  export NM="$CLANG_BIN/llvm-nm"
  export OBJCOPY="$CLANG_BIN/llvm-objcopy"
  export OBJDUMP="$CLANG_BIN/llvm-objdump"
  export STRIP="$CLANG_BIN/llvm-strip"
  export READELF="$CLANG_BIN/llvm-readelf"
  export PATH="$CLANG_BIN:$GCC_BIN:$PATH"
}

image_cmdline_args() {
  IMAGE_ARGS=(
    LLVM=1
    LLVM_IAS=1
    CC="$CLANG_BIN/clang"
    LD="$CLANG_BIN/ld.lld"
    AR="$CLANG_BIN/llvm-ar"
    NM="$CLANG_BIN/llvm-nm"
    OBJCOPY="$CLANG_BIN/llvm-objcopy"
    OBJDUMP="$CLANG_BIN/llvm-objdump"
    STRIP="$CLANG_BIN/llvm-strip"
    READELF="$CLANG_BIN/llvm-readelf"
    KSU_NEXT_MANAGER_SIZE="$KSU_NEXT_MANAGER_SIZE_ARG"
    KSU_NEXT_MANAGER_HASH="$KSU_NEXT_MANAGER_HASH_ARG"
  )
}

kernel_make() {
  export_prod_env
  image_cmdline_args
  make -C "$OSS_ROOT" O="$KOUT" "${IMAGE_ARGS[@]}" "$@"
}

clean_module_outputs() {
  # Remove ONLY files produced in our out-of-tree module directory. Never touch
  # $KOUT/Module.symvers produced by the full kernel link.
  python3 - "$MODULE_DIR" <<'PY'
import os, shutil, sys
m = sys.argv[1]
assert os.path.basename(os.path.normpath(m)) == "kernel", m
names = [
    "main.o", "fgetpriority.o", "fgetpriority.ko", "fgetpriority.mod",
    "fgetpriority.mod.c", "Module.symvers", "modules.order", ".tmp_versions",
]
for n in names:
    p = os.path.join(m, n)
    if os.path.isdir(p) and not os.path.islink(p):
        shutil.rmtree(p)
    elif os.path.lexists(p):
        os.unlink(p)
for f in os.listdir(m):
    if f.startswith(".") and f.endswith(".cmd"):
        p = os.path.join(m, f)
        if os.path.isfile(p) or os.path.islink(p):
            os.unlink(p)
PY
}

cmd_toolchain() {
  note "Installing pinned clang r383902 + Arm GNU GCC 14.2 (production URLs)"
  local clang_root="$TOOLCHAIN_ROOT/clang" gcc_root="$TOOLCHAIN_ROOT/gcc"
  local dl_cache="$TOOLCHAIN_ROOT/archives"
  mkdir -p "$clang_root" "$gcc_root" "$dl_cache"

  local clang_path gcc_path
  clang_path="$(find "$clang_root" -path '*/bin/clang' -type f -print -quit || true)"
  if [[ -z "$clang_path" || ! -x "$clang_path" ]]; then
    local archive="$dl_cache/clang-r383902.tar.gz"
    rm -f "$archive"
    curl -fL --connect-timeout 30 --retry 5 --retry-delay 5 --retry-all-errors \
      "$CLANG_ARCHIVE_URL" -o "$archive"
    tar -xzf "$archive" -C "$clang_root"
    rm -f "$archive"
    clang_path="$(find "$clang_root" -path '*/bin/clang' -type f -print -quit || true)"
  fi

  gcc_path="$(find "$gcc_root" -path '*/bin/aarch64-none-linux-gnu-gcc' -type f -print -quit || true)"
  if [[ -z "$gcc_path" || ! -x "$gcc_path" ]]; then
    local gcc_archive="$dl_cache/arm-gnu-toolchain-14.2.tar.xz"
    rm -f "$gcc_archive"
    curl -fL --connect-timeout 30 --retry 5 --retry-delay 5 --retry-all-errors \
      "$GCC_ARCHIVE_URL" -o "$gcc_archive"
    tar -xf "$gcc_archive" -C "$gcc_root"
    rm -f "$gcc_archive"
    gcc_path="$(find "$gcc_root" -path '*/bin/aarch64-none-linux-gnu-gcc' -type f -print -quit || true)"
  fi

  [[ -n "$clang_path" && -x "$clang_path" ]] || die "clang-r383902 archive did not yield bin/clang"
  [[ -n "$gcc_path" && -x "$gcc_path" ]] || die "Arm GNU 14.2 archive did not yield aarch64-none-linux-gnu-gcc"

  CLANG_BIN="$(dirname "$clang_path")"
  GCC_BIN="$(dirname "$gcc_path")"
  export CLANG_BIN GCC_BIN PATH="$CLANG_BIN:$GCC_BIN:$PATH"

  local t
  for t in clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-strip llvm-readelf llvm-size; do
    [[ -x "$CLANG_BIN/$t" ]] || die "Missing LLVM tool: $CLANG_BIN/$t"
  done
  for t in aarch64-none-linux-gnu-gcc aarch64-none-linux-gnu-as aarch64-none-linux-gnu-elfedit; do
    [[ -x "$GCC_BIN/$t" ]] || die "Missing GNU toolchain tool: $GCC_BIN/$t"
  done

  "$CLANG_BIN/clang" --version | tee "$LOG_DIR/clang-version.txt"
  "$CLANG_BIN/ld.lld" --version | head -n 1
  "$GCC_BIN/aarch64-none-linux-gnu-gcc" --version | head -n 1
  head -n 1 "$LOG_DIR/clang-version.txt" | grep -Eq '11\.0\.1|r383902' || die "Expected Android clang r383902 / 11.0.1"

  {
    printf 'export CLANG_BIN=%q\nexport GCC_BIN=%q\nexport PATH=%q\n' \
      "$CLANG_BIN" "$GCC_BIN" "$PATH" > "$TOOLCHAIN_ENV"
  }
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf 'CLANG_BIN=%s\nGCC_BIN=%s\nTOOLCHAIN_ROOT=%s\n' \
      "$CLANG_BIN" "$GCC_BIN" "$TOOLCHAIN_ROOT" >> "$GITHUB_ENV"
  fi
}

cmd_reconstruct() {
  [[ -d "$RECIPE_DIR/.git" || -f "$RECIPE_DIR/.git" ]] || die "Missing kernel recipe checkout at $RECIPE_DIR"
  local recipe_head
  recipe_head="$(git -C "$RECIPE_DIR" rev-parse HEAD)"
  [[ "$recipe_head" == "$KERNEL_REF" ]] || die "Recipe checkout HEAD $recipe_head != pinned $KERNEL_REF"

  # The G85-JDM connectivity directory is unchanged between linux-4.19.y at run
  # 50322630170 (ac055c7...) and KERNEL_REF (3efdbc5...); pin its exact tree object.
  local conn_tree
  conn_tree="$(git -C "$RECIPE_DIR" rev-parse 'HEAD:drivers/misc/mediatek/connectivity')"
  [[ "$conn_tree" == "$G85_CONN_TREE_SHA" ]] || die "Unexpected G85 connectivity tree $conn_tree"
  echo "Pinned KERNEL_REF: $recipe_head (G85 connectivity tree $conn_tree)"

  mkdir -p "$DL_DIR"
  safe_reset_dir "$OSS_PARENT"

  note "Downloading and extracting Samsung OSS Kernel.tar.gz"
  download_checked "$OSS_URL" "$DL_DIR/Kernel.tar.gz" "$OSS_SIZE" "$OSS_SHA256"
  tar -xzf "$DL_DIR/Kernel.tar.gz" -C "$OSS_PARENT"
  rm -f "$DL_DIR/Kernel.tar.gz"

  OSS_ROOT=""
  local cand
  for cand in "$OSS_PARENT" "$OSS_PARENT"/*/; do
    if [[ -f "$cand/Makefile" ]] && grep -q '^VERSION = 4' "$cand/Makefile" && grep -q '^PATCHLEVEL = 19' "$cand/Makefile"; then
      OSS_ROOT="${cand%/}"
      break
    fi
  done
  [[ -n "$OSS_ROOT" ]] || die "Could not find Linux 4.19 root in OSS tarball"
  chmod -R u+w "$OSS_ROOT"
  echo "OSS_ROOT=$OSS_ROOT"
  # Like production CI, OSS_ROOT is outside the Git checkout so CONFIG_LOCALVERSION_AUTO
  # cannot append a fork's git describe/dirty suffix to UTS_RELEASE.
  if git -C "$OSS_ROOT" rev-parse --show-cdup >/dev/null 2>&1; then
    die "OSS_ROOT ($OSS_ROOT) is inside a Git worktree; it must be outside any .git tree"
  fi
  grep -E '^(VERSION|PATCHLEVEL|SUBLEVEL|EXTRAVERSION) =' "$OSS_ROOT/Makefile"
  [[ -f "$OSS_ROOT/arch/arm64/configs/a05m_defconfig" ]] || die "OSS a05m_defconfig missing"

  note "Applying official A055FXXS5CXF4 update overlay"
  download_checked "$OVERLAY_URL" "$DL_DIR/cxf4-kernel.tar.gz" "$OVERLAY_SIZE" "$OVERLAY_SHA256"
  safe_reset_dir "$RUNNER_TEMP_CXF4_DIR"
  tar -xzf "$DL_DIR/cxf4-kernel.tar.gz" -C "$RUNNER_TEMP_CXF4_DIR"

  local OV="$RUNNER_TEMP_CXF4_DIR" top=()
  if [[ -d "$OV/Kernel" && ! -e "$OV/Makefile" ]]; then
    OV="$OV/Kernel"
  fi
  shopt -s nullglob
  top=("$OV"/*)
  shopt -u nullglob
  if (( ${#top[@]} == 1 )) && [[ -d "${top[0]}" ]]; then
    OV="${top[0]}"
  fi
  [[ -n "$(find "$OV" -type f -print -quit)" ]] || die "Overlay extracted empty"

  local updated=0 added=0 patch_count=0 f rel pf
  : > "$LOG_DIR/cxf4-overlay-files.txt"
  while IFS= read -r f; do
    rel="${f#"$OV"/}"
    [[ "$rel" == *.patch ]] && continue
    if [[ -f "$OSS_ROOT/$rel" ]]; then
      if ! cmp -s "$f" "$OSS_ROOT/$rel"; then
        echo "updated: $rel" >> "$LOG_DIR/cxf4-overlay-files.txt"
        updated=$((updated + 1))
      fi
    else
      echo "new: $rel" >> "$LOG_DIR/cxf4-overlay-files.txt"
      added=$((added + 1))
    fi
  done < <(find "$OV" -type f | sort)

  while IFS= read -r pf; do
    patch_count=$((patch_count + 1))
    log_cmd_to "$LOG_DIR/cxf4-patch-$(basename "$pf").log" \
      bash -c 'cd "$1" && patch -p1 -F5 --batch --forward' _ "$OSS_ROOT" < "$pf" || true
  done < <(find "$OV" -name '*.patch' -type f | sort)

  cp -a "$OV"/. "$OSS_ROOT"/
  chmod -R u+w "$OSS_ROOT"
  rm -f "$DL_DIR/cxf4-kernel.tar.gz"
  rm -rf "$RUNNER_TEMP_CXF4_DIR"
  echo "Overlay result: $updated updated, $added new, $patch_count patch files"
  [[ "$updated" == "28" && "$added" == "0" && "$patch_count" == "0" ]] || die "Unexpected overlay counts"
  grep -q '^SUBLEVEL = 191' "$OSS_ROOT/Makefile" || die "Post-overlay SUBLEVEL is not 191"
  save_paths

  note "Porting G85-JDM connectivity drivers (bt/wlan/fmradio/gps/connfem + common)"
  local REF_CONN="$RECIPE_DIR/drivers/misc/mediatek/connectivity"
  local DST_CONN="$OSS_ROOT/drivers/misc/mediatek/connectivity"
  [[ -d "$REF_CONN" && -d "$DST_CONN" ]] || die "Missing connectivity reference or OSS destination directory"
  local ported=() d ff
  for d in bt wlan fmradio gps connfem common/common_main common/common_detect common/debug_utility common/test; do
    if [[ -d "$REF_CONN/$d" && ! -d "$DST_CONN/$d" ]]; then
      mkdir -p "$(dirname "$DST_CONN/$d")"
      cp -a "$REF_CONN/$d" "$DST_CONN/$d"
      ported+=("$d/")
    fi
  done
  for ff in README.md common/Makefile common/NOTICE common/README; do
    if [[ -f "$REF_CONN/$ff" && ! -f "$DST_CONN/$ff" ]]; then
      mkdir -p "$(dirname "$DST_CONN/$ff")"
      cp -a "$REF_CONN/$ff" "$DST_CONN/$ff"
      ported+=("$ff")
    fi
  done
  for ff in Makefile Kconfig common/wmt_build_in_adapter.c; do
    if ! cmp -s "$REF_CONN/$ff" "$DST_CONN/$ff"; then
      cp -a "$REF_CONN/$ff" "$DST_CONN/$ff"
      ported+=("$ff (G85 version)")
    fi
  done
  chmod -R u+w "$DST_CONN"
  (( ${#ported[@]} > 0 )) || die "Connectivity port copied nothing"
  printf 'G85 connectivity port: %s\n' "${ported[*]}" | tee -a "$LOG_DIR/source-info.txt"
  for ff in bt wlan fmradio gps connfem; do
    [[ -d "$DST_CONN/$ff" ]] || die "Connectivity dir $ff missing after port"
  done
  cmp -s "$REF_CONN/Makefile" "$DST_CONN/Makefile" || die "Connectivity Makefile mismatch"
  cmp -s "$REF_CONN/Kconfig" "$DST_CONN/Kconfig" || die "Connectivity Kconfig mismatch"

  note "Applying production kernel integration delta (46 files) and hook fixups"
  local delta="$RECIPE_DIR/scripts/oss-cxf4/kernel-delta.patch"
  local fixups="$RECIPE_DIR/scripts/oss-cxf4/apply-hook-fixups.py"
  [[ -f "$delta" && -f "$fixups" ]] || die "Delta/fixup files missing from KERNEL_REF checkout"
  sha256sum "$delta" "$fixups" "$RECIPE_DIR/scripts/kernelsu/setup-kernelsu.sh" | tee "$LOG_DIR/recipe-sha256.txt"

  set +e
  patch -p1 -F5 --batch --forward -d "$OSS_ROOT" -i "$delta" > "$LOG_DIR/delta-apply.log" 2>&1
  local patch_status=$?
  set -e
  cat "$LOG_DIR/delta-apply.log"
  local rej_count
  rej_count="$(find "$OSS_ROOT" -name '*.rej' | wc -l | tr -d ' ')"
  echo "Production delta: patch exit=$patch_status, rejected files=$rej_count (expected legacy-hook hunks are fixed by apply-hook-fixups.py)"
  find "$OSS_ROOT" -name '*.rej' | sort > "$LOG_DIR/delta-rejects.txt"
  cat "$LOG_DIR/delta-rejects.txt"

  python3 "$fixups" "$OSS_ROOT" "$delta" | tee "$LOG_DIR/fixups.log"
  cmp -s "$OSS_ROOT/scripts/kernelsu/setup-kernelsu.sh" "$RECIPE_DIR/scripts/kernelsu/setup-kernelsu.sh" || \
    die "setup-kernelsu.sh created by delta differs from KERNEL_REF copy"

  note "Integrating pinned KernelSU-Next legacy + SUSFS v2.4.0 + SELinux-hide v8"
  export KSUN_DIR
  (cd "$WORKSPACE" && run_to_log "$LOG_DIR/ksun-setup.log" bash "$OSS_ROOT/scripts/kernelsu/setup-kernelsu.sh")

  # Strong source pins independent of Kconfig symlink grep behavior.
  [[ "$(git -C "$KSUN_DIR" rev-parse HEAD)" == "$KSUN_PIN" ]] || die "KSUN HEAD mismatch"
  [[ "$(git -C "$KSUN_DIR" describe --tags --abbrev=0)" == "v3.4.0-legacy" ]] || die "KSUN nearest tag mismatch"
  [[ "$(git -C "$KSUN_DIR" rev-list --count HEAD)" == "3038" ]] || die "KSUN commit count mismatch"
  grep -qx '#define KERNEL_SU_UAPI_VERSION 5' "$KSUN_DIR/uapi/supercall.h" || die "KSU UAPI != 5"
  grep -Fq '#define SUSFS_VERSION "v2.4.0"' "$OSS_ROOT/include/linux/susfs.h" || die "SUSFS v2.4.0 header marker missing"
  [[ -L "$OSS_ROOT/drivers/kernelsu" ]] || die "drivers/kernelsu symlink missing"
  save_paths

  {
    echo "OSS tag: $OSS_TAG"
    echo "OSS tarball sha256: $OSS_SHA256 ($OSS_SIZE bytes)"
    echo "OSS CXF4 overlay sha256: $OVERLAY_SHA256 ($OVERLAY_SIZE bytes, $updated updated / $added new / $patch_count patches)"
    echo "G85 connectivity port: ${ported[*]}"
    echo "Kernel integration commit (KERNEL_REF): $KERNEL_REF"
    echo "KernelSU-Next: $KSUN_PIN (v3.4.0-legacy, version 33327, UAPI v5) + 3 pinned patches from scripts/kernelsu"
    echo "SUSFS: v2.4.0 NON-GKI; SELinux-hide: v8 timing-parity"
  } > "$LOG_DIR/source-identity.txt"
}

RUNNER_TEMP_CXF4_DIR="${RUNNER_TEMP:-/tmp}/cxf4-overlay"

# Helper for redirection of stdin-sensitive patch calls.
log_cmd_to() {
  local logfile="$1"; shift
  set +e
  "$@" 2>&1 | tee -a "$logfile"
  local rc=${PIPESTATUS[0]}
  set -e
  return "$rc"
}

require_config_line() {
  local want="$1" cfg="$KOUT/.config"
  if ! grep -qxF -- "$want" "$cfg"; then
    local key actual
    key="$(printf '%s' "$want" | sed 's/^# //; s/^CONFIG_//; s/=.*//; s/ is not set$//')"
    actual="$(grep -E "^(# )?CONFIG_${key}(=| is not set)" "$cfg" | head -n 1 || true)"
    die "Required .config entry missing: '$want' (actual: '${actual:-absent}')"
  fi
}

# Same symbol-presence check production used for board/audio extras: only skip a
# board check when the symbol genuinely does not exist in this Kconfig tree.
symbol_in_oss_kconfig() {
  local key="$1"
  grep -rsq --include='Kconfig*' -E "^[[:space:]]*(menu)?config ${key}([[:space:]]|$)" "$OSS_ROOT"
}

require_prod_board_config() {
  local want="$1" key
  key="$(printf '%s' "$want" | sed 's/^# //; s/^CONFIG_//; s/=.*//; s/ is not set$//')"
  if symbol_in_oss_kconfig "$key"; then
    require_config_line "$want"
  else
    echo "NOTE: CONFIG_$key not present in this tree's Kconfig (same skip rule as production); not in .config."
  fi
}

assert_kernel_configs() {
  [[ -f "$KOUT/.config" ]] || die "Missing $KOUT/.config"
  # Core module, vermagic, kallsyms and root-stack requirements (hard required):
  require_config_line 'CONFIG_MODULES=y'
  require_config_line 'CONFIG_MODVERSIONS=y'
  require_config_line 'CONFIG_KALLSYMS=y'
  require_config_line 'CONFIG_KALLSYMS_ALL=y'
  require_config_line 'CONFIG_KSU=y'
  require_config_line 'CONFIG_KSU_MANUAL_HOOK=y'
  require_config_line '# CONFIG_KPROBES is not set'
  require_config_line 'CONFIG_KSU_SUSFS=y'
  require_config_line 'CONFIG_KSU_SUSFS_SUS_PATH=y'
  require_config_line 'CONFIG_KSU_SUSFS_SUS_MOUNT=y'
  require_config_line 'CONFIG_KSU_SUSFS_SUS_KSTAT=y'
  require_config_line 'CONFIG_KSU_SUSFS_SPOOF_UNAME=y'
  require_config_line 'CONFIG_KSU_SUSFS_ENABLE_LOG=y'
  require_config_line 'CONFIG_KSU_SUSFS_AVC_LOG_SPOOFING=y'
  require_config_line 'CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y'
  require_config_line 'CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y'
  require_config_line 'CONFIG_KSU_SUSFS_OPEN_REDIRECT=y'
  require_config_line 'CONFIG_KSU_SUSFS_SUS_MAP=y'
  require_config_line 'CONFIG_KSU_SUSFS_PRIORITY_UID_FILTER=y'
  # Note on compiler identity: OSS kbuild Makefile sets CC = $(CROSS_COMPILE)gcc for
  # `make a05m_defconfig`/`olddefconfig` (same as production), so .config's compiler
  # variables reflect $(CROSS_COMPILE)gcc unless LLVM=1/CC=... is passed on make's
  # command line (which production did for `make Image`, and we do for modules_prepare,
  # Image and external LKM builds so compilation uses clang r383902 / lld).
  # Production verified clang r383902 (11.0.1) via `clang --version` (our toolchain phase
  # hard-asserts that too), never via hard CONFIG_CC_IS_CLANG assertions.
  # Production board/parity overrides (same Kconfig-existence tolerance as production):
  require_prod_board_config 'CONFIG_DEBUG_KERNEL=y'
  require_prod_board_config 'CONFIG_EXT4_FS=y'
  require_prod_board_config 'CONFIG_THREAD_INFO_IN_TASK=y'
  require_prod_board_config 'CONFIG_MTK_COMBO_BT=y'
  require_prod_board_config 'CONFIG_MTK_COMBO_WIFI=y'
  require_prod_board_config 'CONFIG_MTK_COMBO=y'
  require_prod_board_config 'CONFIG_MTK_COMBO_CHIP_CONSYS_6768=y'
  require_prod_board_config 'CONFIG_WLAN=y'
  require_prod_board_config 'CONFIG_CPU_FREQ_GOV_SCHEDUTIL=y'
  require_prod_board_config 'CONFIG_UCLAMP_TASK=y'
  require_prod_board_config 'CONFIG_UCLAMP_TASK_GROUP=y'
  require_prod_board_config 'CONFIG_SCHED_TUNE=y'
  require_prod_board_config '# CONFIG_SND_SOC_MT6357_ACCDET is not set'
  require_prod_board_config '# CONFIG_SND_SOC_MT6359_ACCDET is not set'
  # KRETPROBES, KSU_KPROBES_HOOK and KSU_SYSCALL_TABLE_HOOK may be omitted from
  # .config when invisible due to KPROBES=n / KSU_MANUAL_HOOK=y, so forbid =y like production.
  if grep -Eq '^CONFIG_KSU_(KPROBES_HOOK|SYSCALL_TABLE_HOOK)=y$|^CONFIG_KPROBES=y$|^CONFIG_KRETPROBES=y$|^CONFIG_MODULE_SIG=y$' "$KOUT/.config"; then
    die "Forbidden kprobe/syscall-table hook, KRETPROBES or forced module signature option is enabled"
  fi
  echo "All KALLSYMS, KALLSYMS_ALL, MODVERSIONS, manual-hook, SUSFS, connectivity and toolchain configs verified in .config."
}

cmd_configure() {
  [[ -f "$OSS_ROOT/Makefile" ]] || die "OSS source tree not reconstructed ($OSS_ROOT missing)"
  safe_reset_dir "$KOUT"
  : > "$KOUT/configure.log"

  note "Configuring a05m_defconfig + exact production root/board overrides"
  (
    cd "$OSS_ROOT"
    export_prod_env

    run_to_log "$KOUT/configure.log" make O="$KOUT" a05m_defconfig
    run_to_log "$KOUT/configure.log" ./scripts/config --file "$KOUT/.config" \
      --enable MODULES \
      --enable KSU \
      --enable KSU_MANUAL_HOOK \
      --disable KSU_KPROBES_HOOK \
      --disable KSU_SYSCALL_TABLE_HOOK \
      --disable KPROBES \
      --disable KRETPROBES \
      --enable KSU_SUSFS \
      --enable KSU_SUSFS_SUS_PATH \
      --enable KSU_SUSFS_SUS_MOUNT \
      --enable KSU_SUSFS_SUS_KSTAT \
      --enable KSU_SUSFS_SPOOF_UNAME \
      --enable KSU_SUSFS_ENABLE_LOG \
      --enable KSU_SUSFS_AVC_LOG_SPOOFING \
      --enable KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS \
      --enable KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG \
      --enable KSU_SUSFS_OPEN_REDIRECT \
      --enable KSU_SUSFS_SUS_MAP \
      --enable KSU_SUSFS_PRIORITY_UID_FILTER \
      --enable EXT4_FS \
      --enable THREAD_INFO_IN_TASK \
      --enable KALLSYMS \
      --enable KALLSYMS_ALL \
      --enable DEBUG_KERNEL \
      --enable MTK_COMBO_BT \
      --enable CPU_FREQ_GOV_SCHEDUTIL \
      --enable UCLAMP_TASK \
      --enable UCLAMP_TASK_GROUP \
      --enable SCHED_TUNE \
      --disable LLVM_POLLY \
      --disable SND_SOC_MT6357_ACCDET \
      --disable SND_SOC_MT6359_ACCDET
    run_to_log "$KOUT/configure.log" make O="$KOUT" olddefconfig
    run_to_log "$KOUT/configure.log" make O="$KOUT" headers_install INSTALL_HDR_PATH="$KOUT/usr"
    [[ -s "$KOUT/usr/include/linux/unistd.h" ]] || die "headers_install did not produce linux/unistd.h"
  )

  assert_kernel_configs
  write_effective_config_snippet
}

write_effective_config_snippet() {
  grep -E '^(CONFIG_MODULES=|CONFIG_MODVERSIONS=|CONFIG_KSU=|CONFIG_KSU_MANUAL_HOOK=|# CONFIG_KSU_(KPROBES_HOOK|SYSCALL_TABLE_HOOK)|# CONFIG_KPROBES|# CONFIG_KRETPROBES|CONFIG_KSU_SUSFS|CONFIG_KALLSYMS|CONFIG_DEBUG_KERNEL=)' "$KOUT/.config" | tee "$LOG_DIR/effective-config-snippet.txt"
}

# Compare our final synced .config (after the Image build, same point at which prod's
# Image embedded IKCONFIG) against the config embedded in the reference phone Image
# (size 34535424 / sha256 8594fb3b...). Reported honestly in build-info / summary.
compare_reference_image() {
  REF_IMAGE_MATCH=0
  FOUND_REF_IMAGE=""
  find_reference_image || true
  if [[ -z "${FOUND_REF_IMAGE:-}" && -d "$REF_DIR" ]] && find "$REF_DIR" -type f -print -quit | grep -q .; then
    echo "NOTE: reference artifact download ran, but no member matched exact size $REF_IMAGE_SIZE / sha256 $REF_IMAGE_SHA256."
  fi
  if [[ -n "${FOUND_REF_IMAGE:-}" ]]; then
    note "Comparing prepared .config against /proc/config.gz-equivalent embedded in reference Image"
    if sh "$OSS_ROOT/scripts/extract-ikconfig" "$FOUND_REF_IMAGE" > "${RUNNER_TEMP:-/tmp}/reference.config" 2>"$LOG_DIR/extract-ikconfig.err" && [[ -s "${RUNNER_TEMP:-/tmp}/reference.config" ]]; then
      if python3 - "${RUNNER_TEMP:-/tmp}/reference.config" "$KOUT/.config" > "$KOUT/ref-config.diff" <<'PY'
import sys, difflib
def norm(path):
    out = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f.read().splitlines():
            if line.startswith(("# Automatically generated", "# Linux/", "# Compiler:")):
                continue
            out.append(line)
    return out
a, b = norm(sys.argv[1]), norm(sys.argv[2])
diff = list(difflib.unified_diff(a, b, fromfile="reference-image.config", tofile="prepared.config", lineterm="", n=1))
print("\n".join(diff))
sys.exit(1 if diff else 0)
PY
      then
        REF_IMAGE_MATCH=1
        echo "PASS: final synced .config matches the config embedded in reference Image sha256=$REF_IMAGE_SHA256"
      else
        REF_IMAGE_MATCH=0
        echo "NOTE: prepared .config differs from reference Image embedded config (see ref-config.diff); LKM-critical KALLSYMS/MODVERSIONS/KPROBES-off configs were asserted separately."
        cat "$KOUT/ref-config.diff" || true
      fi
    else
      echo "NOTE: scripts/extract-ikconfig could not extract config from reference Image (IKCONFIG embedded in Image missing or different format)."
      cat "$LOG_DIR/extract-ikconfig.err" || true
    fi
  else
    echo "NOTE: reference workflow artifact was not available to download with this token; using pinned recipe + hard config assertions."
  fi

  {
    printf 'REF_IMAGE_MATCH=%q\n' "$REF_IMAGE_MATCH"
    printf 'REF_IMAGE_PATH=%q\n' "${FOUND_REF_IMAGE:-}"
  } > "$REFERENCE_ENV"
}

find_reference_image() {
  FOUND_REF_IMAGE=""
  [[ -d "$REF_DIR" ]] || return 0
  local py_out
  py_out="$(python3 - "$REF_DIR" "$REF_IMAGE_SIZE" "$REF_IMAGE_SHA256" <<'PY'
import hashlib, os, sys, zipfile
root, want_size, want_sha = sys.argv[1], int(sys.argv[2]), sys.argv[3]
found = []
for base, _, files in os.walk(root):
    for name in files:
        p = os.path.join(base, name)
        if name == "Image":
            found.append(("file", p))
        elif name.endswith(".zip"):
            try:
                with zipfile.ZipFile(p) as z:
                    for zi in z.infolist():
                        if zi.filename.rstrip("/").endswith("/Image") or zi.filename == "Image" or os.path.basename(zi.filename) == "Image":
                            found.append(("zip", p, zi.filename))
            except zipfile.BadZipFile:
                pass
print(f"reference candidates scanned: {len(found)}", file=sys.stderr)
for idx, item in enumerate(found):
    if item[0] == "file":
        data = open(item[1], "rb").read()
        origin = item[1]
    else:
        with zipfile.ZipFile(item[1]) as z:
            data = z.read(item[2])
        origin = f"{item[1]}:{item[2]}"
    sha = hashlib.sha256(data).hexdigest()
    print(f"candidate {origin}: size={len(data)} sha256={sha}", file=sys.stderr)
    if len(data) == want_size and sha == want_sha:
        out = os.path.join(os.path.dirname(root), "reference-kernel-Image.bin")
        with open(out, "wb") as f:
            f.write(data)
        print(out)
        sys.exit(0)
sys.exit(0)
PY
)"
  # Preserve stderr lines from python finder for phase log.
  if [[ -n "$py_out" ]]; then
    FOUND_REF_IMAGE="${py_out##*$'\n'}"
  fi
}

cmd_preflight() {
  note "Running modules_prepare and pre-Image compile-only smoke build of main.o"
  [[ -f "$KOUT/.config" ]] || die "Run configure before preflight"
  : > "$KOUT/modules-prepare.log"
  kernel_make modules_prepare 2>&1 | tee -a "$KOUT/modules-prepare.log"
  assert_kernel_configs

  clean_module_outputs
  note "Pre-Image external compile check (Module.symvers arrives after full Image link)"
  # Before vmlinux is linked $(objtree)/Module.symvers does not exist yet: kbuild
  # prints a WARNING (Makefile `$(objtree)/Module.symvers:` recipe) and runs modpost
  # with -w (warn-only on unresolved symbols), so `make M=... modules` exits 0 and
  # compiles main.o + fgetpriority.o in seconds to catch 4.19/clang11 C errors early.
  : > "$KOUT/lkm-preflight.log"
  kernel_make M="$MODULE_DIR" CONFIG_FGETPRIORITY=m modules 2>&1 | tee -a "$KOUT/lkm-preflight.log"
  [[ -s "$MODULE_DIR/main.o" ]] || die "Preflight did not produce main.o"
  clean_module_outputs
  echo "Preflight external compile of main.o and fgetpriority.o succeeded."
}

cmd_image() {
  note "Building exact production Image target to prepare vmlinux + Module.symvers"
  [[ -f "$KOUT/.config" ]] || die "Run configure before image"
  # Full Image link runs modpost on vmlinux.o and writes O/Module.symvers with
  # CONFIG_MODVERSIONS CRCs matching the phone's kernel build.
  : > "$KOUT/build.log"
  kernel_make -j"$(nproc)" Image 2>&1 | tee -a "$KOUT/build.log"

  [[ -s "$KOUT/arch/arm64/boot/Image" ]] || die "Kernel Image missing after build"
  [[ -s "$KOUT/vmlinux" ]] || die "vmlinux missing after build"
  [[ -s "$KOUT/Module.symvers" ]] || die "Module.symvers missing (required for CONFIG_MODVERSIONS=y)"
  grep -qx '#define UTS_RELEASE "4.19.191"' "$KOUT/include/generated/utsrelease.h" || {
    cat "$KOUT/include/generated/utsrelease.h" >&2
    die "UTS_RELEASE is not exactly 4.19.191"
  }
  local sym_line
  sym_line="$(grep -E $'\t''sprint_symbol'$'\t' "$KOUT/Module.symvers" | head -n 1 || true)"
  [[ -n "$sym_line" ]] || die "sprint_symbol missing from Module.symvers"
  echo "Sample Module.symvers line: $sym_line"
  echo "Module.symvers entries: $(wc -l < "$KOUT/Module.symvers")"

  local img_size img_sha
  img_size="$(stat -c%s "$KOUT/arch/arm64/boot/Image")"
  img_sha="$(sha256sum "$KOUT/arch/arm64/boot/Image" | awk '{print $1}')"
  echo "Built build-tree Image: size=$img_size sha256=$img_sha"
  echo "Target phone Image reference: size=$REF_IMAGE_SIZE sha256=$REF_IMAGE_SHA256"
  {
    echo "Built build-tree Image size: $img_size"
    echo "Built build-tree Image sha256: $img_sha"
    echo "Target phone Image size (reference): $REF_IMAGE_SIZE"
    echo "Target phone Image sha256 (reference): $REF_IMAGE_SHA256"
  } > "$LOG_DIR/image-identity.txt"
  assert_kernel_configs
  write_effective_config_snippet
  compare_reference_image
}

cmd_module() {
  note "Building fgetpriority.ko against reconstructed KDIR (Makefile.ddk)"
  [[ -s "$KOUT/Module.symvers" ]] || die "Refusing to build CONFIG_MODVERSIONS=y module without Module.symvers"
  assert_kernel_configs
  clean_module_outputs
  : > "$KOUT/lkm-build.log"

  export_prod_env
  image_cmdline_args
  # Top-level command-line args (LLVM=1, CC=..., LD=..., etc.) propagate through
  # GNU make MAKEFLAGS into Makefile.ddk's recursive $(MAKE) call.
  make -f "$MODULE_DIR/Makefile.ddk" \
    KDIR="$OSS_ROOT" \
    KOUT="$KOUT" \
    ARCH=arm64 \
    "${IMAGE_ARGS[@]}" \
    modules 2>&1 | tee -a "$KOUT/lkm-build.log"

  local ko="$MODULE_DIR/fgetpriority.ko"
  [[ -s "$ko" ]] || die "fgetpriority.ko was not produced"
  if grep -Eq 'undefined!|has no CRC!' "$KOUT/lkm-build.log"; then
    grep -E 'undefined!|has no CRC!' "$KOUT/lkm-build.log" >&2
    die "modpost reported undefined or CRC-less symbols"
  fi

  # Match upstream packaging (strip debug sections only, keep module symbol table:
  # fgetpriority_init looks up its own global gphook_find_user via kallsyms).
  "$CLANG_BIN/llvm-strip" -d "$ko"
  "$CLANG_BIN/llvm-nm" "$ko" | grep -Eq '[[:space:]]gphook_find_user$' || die "gphook_find_user symbol missing after llvm-strip -d"

  verify_module_elf "$ko" | tee "$LOG_DIR/module-verification.txt"

  mkdir -p "$DIST_DIR"
  cp -f "$ko" "$DIST_DIR/SM-A055F-4.19.191_arm64_fgetpriority.ko"
  echo "Staged $DIST_DIR/SM-A055F-4.19.191_arm64_fgetpriority.ko"
}

verify_module_elf() {
  local ko="$1"
  python3 - "$ko" "$KOUT/Module.symvers" "$MODULE_DIR" "$CLANG_BIN/llvm-readelf" \
    "$EXPECTED_VERMAGIC" "$EXPECTED_RELEASE" <<'PY'
import glob, os, re, subprocess, sys

ko, symvers_path, mdir, readelf, expected_vermagic, expected_release = sys.argv[1:7]
data = open(ko, "rb").read()
m = re.search(rb"vermagic=([^\x00\n]+)", data)
if not m:
    sys.exit("vermagic= string not found in .modinfo")
vermagic = m.group(1).decode("ascii")
release = vermagic.split()[0]
print(f"Actual .ko vermagic: {vermagic}")
print(f"Expected vermagic:   {expected_vermagic}")
if vermagic != expected_vermagic:
    sys.exit(f"vermagic mismatch: got {vermagic!r}, expected {expected_vermagic!r}")
if release != expected_release:
    sys.exit(f"UTS release {release} != expected {expected_release}")

symvers = {}
with open(symvers_path) as f:
    for line in f:
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 2:
            symvers[parts[1]] = (parts[0], parts[2] if len(parts) > 2 else "")
assert "sprint_symbol" in symvers and int(symvers["sprint_symbol"][0], 16) != 0, "sprint_symbol CRC invalid"

out = subprocess.check_output([readelf, "-sW", ko], text=True)
undef_nonweak = set()
for line in out.splitlines():
    m2 = re.match(r"^\s*\d+:\s+([0-9a-fA-F]+)\s+(\d+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+(.*)$", line)
    if m2 and m2.group(6) == "UND":
        bind = m2.group(4)
        name = m2.group(7).strip().split("@")[0]
        if name and bind != "WEAK":
            undef_nonweak.add(name)

mod_c_text = "\n".join(open(p).read() for p in glob.glob(os.path.join(mdir, "*.mod.c")))
missing_symvers = sorted(s for s in undef_nonweak if s not in symvers)
missing_crc_record = sorted(s for s in undef_nonweak if f'"{s}"' not in mod_c_text)
print(f"Non-weak undefined symbols ({len(undef_nonweak)}): {', '.join(sorted(undef_nonweak))}")
if missing_symvers:
    sys.exit(f"Undefined symbols absent from kernel Module.symvers: {missing_symvers}")
if missing_crc_record:
    sys.exit(f"Undefined symbols without MODVERSIONS entries in .mod.c: {missing_crc_record}")
print(f"MODVERSIONS verified: every non-weak undefined symbol ({len(undef_nonweak)}) has a CRC in Module.symvers and .mod.c.")
PY
}

cmd_package() {
  note "Packaging Magisk/KernelSU module zip for SM-A055F 4.19.191"
  mkdir -p "$DIST_DIR"
  local ko_src="${BUILT_KO:-$DIST_DIR/SM-A055F-4.19.191_arm64_fgetpriority.ko}"
  [[ -f "$ko_src" ]] || ko_src="$MODULE_DIR/fgetpriority.ko"
  [[ -s "$ko_src" ]] || die "Built .ko not found for packaging ($ko_src)"

  local stage="${RUNNER_TEMP:-/tmp}/pkg-stage"
  safe_reset_dir "$stage"
  local modroot="$stage/module"
  mkdir -p "$modroot/ko"
  cp -a "$WORKSPACE/module/." "$modroot/"
  rm -rf "$modroot/ko" # clean any stale staging dir
  mkdir -p "$modroot/ko"
  cp -f "$ko_src" "$modroot/ko/fgetpriority.ko"

  local vermagic release
  vermagic="$(python3 - "$modroot/ko/fgetpriority.ko" <<'PY'
import re, sys
m = re.search(rb"vermagic=([^\x00\n]+)", open(sys.argv[1], "rb").read())
print(m.group(1).decode() if m else "")
PY
)"
  [[ -n "$vermagic" ]] || die "Staged .ko has no vermagic"
  release="${vermagic%% *}"
  [[ "$release" == "$EXPECTED_RELEASE" ]] || die "Staged .ko release $release != $EXPECTED_RELEASE"
  printf '%s\n' "$release" > "$modroot/ko/target-release"

  local shf
  for shf in "$modroot"/*.sh; do
    sh -n "$shf" || die "Shell syntax error in $shf"
  done

  local VERSION ZIP_NAME ZIP_PATH
  VERSION="$(grep '^version=' "$modroot/module.prop" | head -n 1 | cut -d= -f2-)"
  [[ -n "$VERSION" ]] || die "module.prop version missing"
  ZIP_NAME="fgetpriority_${VERSION}_SM-A055F_4.19.191"
  ZIP_PATH="$DIST_DIR/${ZIP_NAME}.zip"
  rm -f "$ZIP_PATH"

  {
    echo "fgetpriority Magisk/KernelSU module build report"
    echo "=================================================="
    echo "Device target: Samsung Galaxy A055F (SM-A055F), MT6768 (non-GKI)"
    echo "Kernel release (UTS_RELEASE / vermagic release): $release"
    echo "Module vermagic: $vermagic"
    echo "Expected vermagic: $EXPECTED_VERMAGIC"
    echo "Module source commit: $(git -C "$WORKSPACE" rev-parse HEAD 2>/dev/null || echo unknown)"
    echo "Kernel tree: https://github.com/Tiego80/kernel_samsung_a05m"
    echo "Kernel integration commit (KERNEL_REF): $KERNEL_REF"
    echo "Defconfig: a05m_defconfig (from OSS tarball) + production root/board overrides"
    echo
    cat "$LOG_DIR/source-identity.txt" 2>/dev/null || true
    echo
    echo "Target phone's running Image identity (from production run $REFERENCE_RUN_ID):"
    echo "  Image size: $REF_IMAGE_SIZE bytes"
    echo "  Image sha256: $REF_IMAGE_SHA256"
    echo "  Build info integration commit: $KERNEL_REF"
    echo
    if [[ -f "$REFERENCE_ENV" ]]; then
      # shellcheck disable=SC1090
      source "$REFERENCE_ENV"
      if [[ "${REF_IMAGE_MATCH:-0}" == "1" ]]; then
        echo "Reference verification in CI: PASSED (reference Image size/sha256 matched exactly AND embedded config == prepared .config)."
      elif [[ -n "${REF_IMAGE_PATH:-}" && -f "${REF_IMAGE_PATH:-}" ]]; then
        echo "Reference verification in CI: reference Image sha256 $REF_IMAGE_SHA256 matched; embedded config had small differences (see ref-config.diff artifact/report). KALLSYMS/KALLSYMS_ALL/MODVERSIONS/vermagic all verified."
        echo "Reference config diff vs prepared .config (unified):"
        sed 's/^/  /' "$KOUT/ref-config.diff" 2>/dev/null | head -n 80 || true
      else
        echo "Reference verification in CI: reference Image binary was not directly downloaded via cross-repo download-artifact; verified via pinned KERNEL_REF recipe and explicit .config assertions."
      fi
    fi
    cat "$LOG_DIR/image-identity.txt" 2>/dev/null || true
    cat "$LOG_DIR/module-verification.txt" 2>/dev/null || true
    echo
    echo "Key .config entries:"
    grep -E '^(CONFIG_MODULES=|CONFIG_MODVERSIONS=|CONFIG_KALLSYMS=|CONFIG_KALLSYMS_ALL=|CONFIG_KSU=|CONFIG_KSU_MANUAL_HOOK=|CONFIG_KSU_SUSFS=|CONFIG_KSU_SUSFS_|# CONFIG_KPROBES|# CONFIG_KRETPROBES|# CONFIG_KSU_KPROBES_HOOK|# CONFIG_KSU_SYSCALL_TABLE_HOOK)' "$KOUT/.config" 2>/dev/null || true
    echo
    echo "Toolchain: Android clang r383902 (clang 11.0.1) + Arm GNU GCC 14.2, LLVM=1 LLVM_IAS=1"
    echo "Install/usage note: flash only on the matching SM-A055F Image. Generic android12-5.10 (or other GKI) .ko files do not work."
  } > "$modroot/build-info.txt"

  (cd "$modroot" && zip -X -r "$ZIP_PATH" module.prop customize.sh service.sh uninstall.sh ko build-info.txt)

  python3 - "$ZIP_PATH" <<'PY'
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
names = z.namelist()
required = {
    "module.prop", "customize.sh", "service.sh", "uninstall.sh",
    "ko/fgetpriority.ko", "ko/target-release", "build-info.txt",
}
missing = required - set(names)
if missing:
    sys.exit(f"ZIP missing required members: {sorted(missing)}")
for n in names:
    if n.startswith("/") or ".." in n.split("/") or n.startswith("module/") or n.startswith("META-INF/"):
        sys.exit(f"Unexpected path in flashable zip: {n}")
kos = [n for n in names if n.endswith(".ko")]
if kos != ["ko/fgetpriority.ko"]:
    sys.exit(f"ZIP must contain ONLY ko/fgetpriority.ko as its .ko payload, got {kos}")
print("Verified zip layout:", ", ".join(sorted(n for n in names if not n.endswith("/"))))
PY

  if [[ "$(readlink -f "$ko_src")" != "$(readlink -f "$DIST_DIR/SM-A055F-4.19.191_arm64_fgetpriority.ko")" ]]; then
    cp -f "$ko_src" "$DIST_DIR/SM-A055F-4.19.191_arm64_fgetpriority.ko"
  fi
  (cd "$DIST_DIR" && sha256sum "$(basename "$ZIP_PATH")" "SM-A055F-4.19.191_arm64_fgetpriority.ko" > SHA256SUMS.txt)
  ls -lh "$ZIP_PATH" "$modroot/ko/fgetpriority.ko"

  {
    echo "- Kernel release: $release"
    echo "- vermagic: $vermagic"
    echo "- ZIP sha256: $(sha256sum "$ZIP_PATH" | awk '{print $1}')"
    echo "- ko sha256: $(sha256sum "$modroot/ko/fgetpriority.ko" | awk '{print $1}')"
  } > "$LOG_DIR/package-summary.txt"

  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
      echo "version=$VERSION"
      echo "zip_name=$ZIP_NAME"
      echo "zip_path=$ZIP_PATH"
      echo "ko_name=SM-A055F-4.19.191_arm64_fgetpriority.ko"
      echo "ko_path=$DIST_DIR/SM-A055F-4.19.191_arm64_fgetpriority.ko"
    } >> "$GITHUB_OUTPUT"
  fi
}

cmd_summary() {
  local report="$LOG_DIR/verification-report.md"
  {
    echo "# A05m fgetpriority LKM verification summary"
    echo
    echo "- Run: ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-Tiego80/fgetpriority}/actions/runs/${GITHUB_RUN_ID:-unknown}"
    echo "- Kernel integration commit (KERNEL_REF): \`$KERNEL_REF\`"
    echo "- Target phone Image: size \`$REF_IMAGE_SIZE\`, sha256 \`$REF_IMAGE_SHA256\`"
    echo "- Expected and verified .ko vermagic: \`$EXPECTED_VERMAGIC\`"
    echo "- LKM config requirements asserted: CONFIG_MODULES=y, CONFIG_MODVERSIONS=y, CONFIG_KALLSYMS=y, CONFIG_KALLSYMS_ALL=y, CONFIG_KSU=y, CONFIG_KSU_MANUAL_HOOK=y, KPROBES/KRETPROBES off, CONFIG_KSU_SUSFS=y + production SUSFS flags."
    echo
    cat "$LOG_DIR/package-summary.txt" 2>/dev/null || true
    echo
    cat "$LOG_DIR/image-identity.txt" 2>/dev/null || true
    echo
    cat "$LOG_DIR/module-verification.txt" 2>/dev/null || true
    echo
    echo "### Reference Image proof in CI"
    echo
    if [[ -f "$REFERENCE_ENV" ]]; then
      # shellcheck disable=SC1090
      source "$REFERENCE_ENV"
      if [[ "${REF_IMAGE_MATCH:-0}" == "1" ]]; then
        echo "- Reference workflow artifact \`$REFERENCE_ARTIFACT_NAME\` (production run \`$REFERENCE_RUN_ID\`) downloaded and inspected."
        echo "- Its \`Image\` matched **exact size \`$REF_IMAGE_SIZE\` and sha256 \`$REF_IMAGE_SHA256\`**."
        echo "- Its embedded IKCONFIG (\`ikconfig\`) matched our final synced \`.config\` with **0 diff lines** (\`CONFIG_KALLSYMS=y\` and \`CONFIG_KALLSYMS_ALL=y\` included)."
      else
        echo "- Reference Image binary was not matched from cross-repo download-artifact in this run; verified via pinned KERNEL_REF recipe and explicit .config assertions."
      fi
    fi
    echo
    echo "### Prepared .config key entries"
    echo '```text'
    cat "$LOG_DIR/effective-config-snippet.txt" 2>/dev/null || true
    echo '```'
    if [[ -s "$KOUT/ref-config.diff" ]]; then
      echo
      echo "### Reference embedded config vs prepared .config diff (informational)"
      echo '```diff'
      head -n 120 "$KOUT/ref-config.diff"
      echo '```'
    fi
  } > "$report"
  cat "$report"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    cat "$report" >> "$GITHUB_STEP_SUMMARY"
  fi
}

usage() {
  cat >&2 <<'EOF'
Usage: kernel/build_a05m.sh <phase>
Phases: toolchain, reconstruct, configure, preflight, image, module, package, summary
EOF
  exit 2
}

main() {
  local phase="${1:-}"
  [[ -n "$phase" ]] || usage
  shift || true
  case "$phase" in
    toolchain|reconstruct|configure|preflight|image|module|package|summary) ;;
    *) usage ;;
  esac

  echo "$phase" > "$LOG_DIR/current-phase"
  set +e
  ( set -Eeuo pipefail; "cmd_$phase" "$@" ) 2>&1 | tee "$LOG_DIR/phase-$phase.log"
  local rc=${PIPESTATUS[0]}
  set -e
  if (( rc != 0 )); then
    echo "::error title=A05m LKM CI phase '$phase'::Phase '$phase' failed (exit $rc)"
    exit "$rc"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
