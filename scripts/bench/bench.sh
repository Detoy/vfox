#!/usr/bin/env bash
# Copyright 2026 Han Li and contributors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Benchmarks vfox against the pinned asdf, mise and proto on Linux and macOS
# (bench.ps1 does the same on Windows). The competitors and hyperfine come from
# the versions and SHA-256 checksums in versions.env.
#
# Every tool gets the same stub runtime (./stub) in two versions, installed from
# local files, so no download is timed. hyperfine does not take turns between
# commands, so each case runs several short rounds, and the order of the tools
# rotates by one each round. report.py builds the table from the individual runs
# in the exported JSON files.
#
# Usage:
#   bench.sh --vfox-pr PATH [--vfox-main PATH] [--rounds N] [--work DIR] [--out FILE]
#
# --vfox-main adds a second vfox column, for comparing a pull request with main.

set -euo pipefail
trap 'rc=$?; echo "::error title=bench.sh::failed rc=$rc: $BASH_COMMAND" >&2; echo "bench.sh failed rc=$rc: $BASH_COMMAND" >&2' ERR

BENCH_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/bench/versions.env
. "$BENCH_DIR/versions.env"

VFOX_PR=""
VFOX_MAIN=""
ROUNDS=10
WORK=""
OUT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --vfox-pr) VFOX_PR=$2; shift 2 ;;
    --vfox-main) VFOX_MAIN=$2; shift 2 ;;
    --rounds) ROUNDS=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    --out) OUT=$2; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ -z "$VFOX_PR" ] || [ ! -x "$VFOX_PR" ]; then
  echo "--vfox-pr must name a vfox binary" >&2
  exit 2
fi
VFOX_PR=$(cd "$(dirname "$VFOX_PR")" && pwd)/$(basename "$VFOX_PR")
if [ -n "$VFOX_MAIN" ]; then
  VFOX_MAIN=$(cd "$(dirname "$VFOX_MAIN")" && pwd)/$(basename "$VFOX_MAIN")
fi

case "$(uname -s)" in
  Linux) OS=linux ;;
  Darwin) OS=darwin ;;
  *) echo "bench.sh supports Linux and macOS; use bench.ps1 on Windows" >&2; exit 2 ;;
esac
case "$(uname -m)" in
  x86_64 | amd64) ARCH=x64 ;;
  arm64 | aarch64) ARCH=arm64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 2 ;;
esac

if [ -z "$WORK" ]; then
  WORK=$(mktemp -d)
fi
mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
TOOLS_DIR=$WORK/tools
RESULTS=$WORK/results
mkdir -p "$TOOLS_DIR" "$RESULTS"
rm -f "$RESULTS"/*.json

sha256_check() {
  local file=$1 expected=$2 actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum "$file" | cut -d' ' -f1)
  else
    actual=$(shasum -a 256 "$file" | cut -d' ' -f1)
  fi
  if [ "$actual" != "$expected" ]; then
    echo "checksum mismatch for $file: got $actual, want $expected" >&2
    exit 1
  fi
}

# download NAME URL SHA256 DEST_DIR  -- downloads, verifies and extracts an archive.
download() {
  local name=$1 url=$2 sha=$3 dest=$4 archive
  archive=$WORK/downloads/$(basename "$url")
  mkdir -p "$WORK/downloads" "$dest"
  if [ ! -f "$archive" ]; then
    curl -fsSL --retry 3 -o "$archive" "$url"
  fi
  sha256_check "$archive" "$sha"
  case "$archive" in
    *.tar.gz) tar -xzf "$archive" -C "$dest" ;;
    *.tar.xz) tar -xJf "$archive" -C "$dest" ;;
    *.zip) unzip -qo "$archive" -d "$dest" ;;
  esac
  echo "installed $name from $(basename "$url")"
}

pin() {
  local var=$1
  echo "${!var}"
}

platform_key() {
  case "$OS-$ARCH" in
    linux-x64) echo LINUX_X64 ;;
    linux-arm64) echo LINUX_ARM64 ;;
    darwin-x64) echo MACOS_X64 ;;
    darwin-arm64) echo MACOS_ARM64 ;;
  esac
}

asdf_platform_key() {
  case "$OS-$ARCH" in
    linux-x64) echo LINUX_AMD64 ;;
    linux-arm64) echo LINUX_ARM64 ;;
    darwin-x64) echo DARWIN_AMD64 ;;
    darwin-arm64) echo DARWIN_ARM64 ;;
  esac
}

KEY=$(platform_key)
download "mise $MISE_VERSION" \
  "https://github.com/jdx/mise/releases/download/$MISE_VERSION/mise-$MISE_VERSION-$(echo "$OS" | sed 's/darwin/macos/')-$ARCH.tar.gz" \
  "$(pin "MISE_SHA256_$KEY")" "$TOOLS_DIR/mise"
PROTO_TARGET=""
case "$OS-$ARCH" in
  linux-x64) PROTO_TARGET=x86_64-unknown-linux-gnu ;;
  linux-arm64) PROTO_TARGET=aarch64-unknown-linux-gnu ;;
  darwin-x64) PROTO_TARGET=x86_64-apple-darwin ;;
  darwin-arm64) PROTO_TARGET=aarch64-apple-darwin ;;
esac
download "proto $PROTO_VERSION" \
  "https://github.com/moonrepo/proto/releases/download/$PROTO_VERSION/proto_cli-$PROTO_TARGET.tar.xz" \
  "$(pin "PROTO_SHA256_$KEY")" "$TOOLS_DIR/proto"
HF_TARGET=$PROTO_TARGET
download "hyperfine $HYPERFINE_VERSION" \
  "https://github.com/sharkdp/hyperfine/releases/download/$HYPERFINE_VERSION/hyperfine-$HYPERFINE_VERSION-$HF_TARGET.tar.gz" \
  "$(pin "HYPERFINE_SHA256_$KEY")" "$TOOLS_DIR/hyperfine"
ASDF_KEY=$(asdf_platform_key)
download "asdf $ASDF_VERSION" \
  "https://github.com/asdf-vm/asdf/releases/download/$ASDF_VERSION/asdf-$ASDF_VERSION-$OS-$(echo "$ARCH" | sed 's/x64/amd64/').tar.gz" \
  "$(pin "ASDF_SHA256_$ASDF_KEY")" "$TOOLS_DIR/asdf"

MISE=$(find "$TOOLS_DIR/mise" -type f -name mise -perm -u+x -print | sed -n '1p')
PROTO=$(find "$TOOLS_DIR/proto" -type f -name proto -perm -u+x -print | sed -n '1p')
HYPERFINE=$(find "$TOOLS_DIR/hyperfine" -type f -name hyperfine -perm -u+x -print | sed -n '1p')
ASDF=$(find "$TOOLS_DIR/asdf" -type f -name asdf -perm -u+x -print | sed -n '1p')
echo "located tools: mise=$MISE proto=$PROTO hyperfine=$HYPERFINE asdf=$ASDF"

# The stub runtime, built for this machine in both versions.
STUB_BIN=$WORK/stub-bin
ARCHIVES=$WORK/stub-archives
mkdir -p "$STUB_BIN" "$ARCHIVES"
for v in 1.0.0 1.1.0; do
  echo "building stub $v"
  (cd "$BENCH_DIR/stub" && CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -X main.version=$v" -o "$STUB_BIN/stub-$v" .)
  echo "built stub $v"
  mkdir -p "$WORK/stub-root/$v/bin"
  cp "$STUB_BIN/stub-$v" "$WORK/stub-root/$v/bin/stub"
  echo "copied stub $v"
  tar -czf "$ARCHIVES/stub-$v.tar.gz" -C "$WORK/stub-root/$v" .
  echo "archived stub $v"
done

# A local HTTP server serves the stub archives to proto, whose plugin downloads
# over HTTP only.
echo starting-http
echo "python3=$(command -v python3 || echo missing)"
python3 --version || echo "python3 --version failed rc=$?"
port_log=$WORK/port.err
if ! PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()' 2>"$port_log"); then
  echo "::error title=bench.sh::python3 could not pick a local port"
  echo "python3 port selection failed" >&2
  cat "$port_log" >&2 || true
  exit 1
fi
echo "picked-port=$PORT"
echo "bash=$BASH_VERSION"
echo before-http-server
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$ARCHIVES" >"$WORK/http.log" 2>&1 &
HTTP_PID=$!
echo "after-http-server pid=$HTTP_PID"
trap 'kill "$HTTP_PID" 2>/dev/null || true' EXIT
echo after-exit-trap

# Each tool runs with its own home, a clean environment and a base PATH that
# holds only the system directories and the tools under test.
BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
echo before-tools-array
TOOLS=(vfox-pr)
echo after-tools-init
[ -n "$VFOX_MAIN" ] && TOOLS+=(vfox-main)
echo after-tools-main
TOOLS+=(asdf mise proto)
echo after-tools-all

tool_home() {
  echo "$WORK/home-$1"
}

vfox_bin() {
  case "$1" in
    vfox-pr) echo "$VFOX_PR" ;;
    vfox-main) echo "$VFOX_MAIN" ;;
  esac
}

setup_vfox() {
  local tool=$1 home plugin_zip project
  home=$(tool_home "$tool")
  rm -rf "$home"
  mkdir -p "$home"
  plugin_zip=$WORK/$tool-stub-plugin.zip
  rm -f "$plugin_zip"
  python3 - "$BENCH_DIR/plugins/vfox-stub" "$plugin_zip" <<'PY'
import sys, zipfile, pathlib
src, dest = pathlib.Path(sys.argv[1]), sys.argv[2]
with zipfile.ZipFile(dest, "w") as z:
    for f in sorted(src.iterdir()):
        z.write(f, f.name)
PY
  clean_env "$tool" "$(vfox_bin "$tool")" add stub --source "$plugin_zip" >/dev/null
  for v in 1.0.0 1.1.0; do
    clean_env "$tool" "$(vfox_bin "$tool")" link "stub@$v" "$WORK/stub-root/$v" >/dev/null
  done
  project=$WORK/project-$tool
  rm -rf "$project"
  mkdir -p "$project"
  # The activation's exit trap calls a bare `vfox`; its message is noise here.
  (cd "$project" && clean_env_in "$tool" bash -c "source <(\"$(vfox_bin "$tool")\" activate bash); \"$(vfox_bin "$tool")\" use -p stub@1.0.0" >/dev/null 2>&1)
}

setup_asdf() {
  local home plugin project
  home=$(tool_home asdf)
  rm -rf "$home"
  mkdir -p "$home"
  plugin=$WORK/asdf-stub-plugin
  rm -rf "$plugin"
  cp -R "$BENCH_DIR/plugins/asdf-stub" "$plugin"
  git -C "$plugin" init -q
  git -C "$plugin" add -A
  git -C "$plugin" -c user.name=bench -c user.email=bench@localhost -c commit.gpgsign=false commit -qm stub
  clean_env asdf "$ASDF" plugin add stub "$plugin" >/dev/null
  for v in 1.0.0 1.1.0; do
    clean_env asdf "$ASDF" install stub "$v" >/dev/null
  done
  project=$WORK/project-asdf
  rm -rf "$project"
  mkdir -p "$project"
  (cd "$project" && clean_env asdf "$ASDF" set stub 1.0.0 >/dev/null)
}

setup_mise() {
  local project
  rm -rf "$(tool_home mise)"
  mkdir -p "$(tool_home mise)"
  clean_env mise "$MISE" plugins link stub "$BENCH_DIR/plugins/asdf-stub" >/dev/null 2>&1
  for v in 1.0.0 1.1.0; do
    clean_env mise "$MISE" install "stub@$v" >/dev/null 2>&1
  done
  project=$WORK/project-mise
  rm -rf "$project"
  mkdir -p "$project"
  (cd "$project" && clean_env mise "$MISE" use stub@1.0.0 >/dev/null 2>&1)
}

setup_proto() {
  local project plugin
  rm -rf "$(tool_home proto)"
  mkdir -p "$(tool_home proto)"
  plugin=$WORK/proto-stub.toml
  sed "s#@BENCH_STUB_URL@#http://127.0.0.1:$PORT#" "$BENCH_DIR/plugins/proto-stub/stub.toml" >"$plugin"
  project=$WORK/project-proto
  rm -rf "$project"
  mkdir -p "$project"
  cat >"$project/.prototools" <<PROTO
stub = "1.0.0"

[plugins.tools]
stub = "file://$plugin"
PROTO
  (cd "$project" && clean_env proto "$PROTO" trust . >/dev/null 2>&1)
  for v in 1.0.0 1.1.0; do
    (cd "$project" && clean_env proto "$PROTO" install stub "$v" >/dev/null 2>&1)
  done
}

# clean_env TOOL CMD...  -- runs CMD in the tool's project with only that tool's home.
clean_env() {
  local tool=$1
  shift
  (cd "$WORK/project-$tool" 2>/dev/null || cd "$WORK"; clean_env_run "$tool" "$@")
}

clean_env_in() {
  local tool=$1
  shift
  clean_env_run "$tool" "$@"
}

clean_env_run() {
  local tool=$1
  shift
  local home
  home=$(tool_home "$tool")
  env -i HOME="$home" PATH="$BASE_PATH:$(dirname "$ASDF")" \
    VFOX_HOME="$home" \
    ASDF_DATA_DIR="$home" \
    MISE_DATA_DIR="$home" MISE_CONFIG_DIR="$home/config" MISE_CACHE_DIR="$home/cache" MISE_STATE_DIR="$home/state" \
    MISE_TRUSTED_CONFIG_PATHS="$WORK" \
    PROTO_HOME="$home" \
    BENCH_STUB_BIN="$STUB_BIN" \
    "$@"
}

# write_case_scripts TOOL -- writes one bash script per case for TOOL into
# $WORK/cases/TOOL/<case>.sh. Each script starts in the tool's project directory
# with only that tool's home in the environment.
write_case_scripts() {
  local tool=$1 dir project home rc vfox prelude
  dir=$WORK/cases/$tool
  project=$WORK/project-$tool
  home=$(tool_home "$tool")
  mkdir -p "$dir"
  rc=$WORK/rc-$tool.bash
  prelude="cd '$project'
export HOME='$home'
export PATH='$WORK/bin-$tool:$BASE_PATH'
export VFOX_HOME='$home' ASDF_DATA_DIR='$home' PROTO_HOME='$home'
export MISE_DATA_DIR='$home' MISE_CONFIG_DIR='$home/config' MISE_CACHE_DIR='$home/cache' MISE_STATE_DIR='$home/state'
export BENCH_STUB_BIN='$STUB_BIN'"

  case "$tool" in
    vfox-pr | vfox-main)
      vfox=$(vfox_bin "$tool")
      clean_env "$tool" "$vfox" activate bash >"$rc"
      write_script "$dir/hook.sh" "$prelude" "exec '$vfox' env -s bash >/dev/null"
      write_script "$dir/runtime.sh" "$prelude" "source '$rc'
export PATH='$WORK/bin-$tool':\$PATH
hash -r
check_stub \"\$(stub)\""
      write_script "$dir/exec.sh" "$prelude" "check_stub \"\$('$vfox' exec stub -- stub)\""
      write_script "$dir/current.sh" "$prelude" "'$vfox' current stub >/dev/null"
      write_script "$dir/switch.sh" "$prelude" "source '$rc'
export PATH='$WORK/bin-$tool':\$PATH
'$vfox' use -p stub@1.1.0 >/dev/null"
      write_script "$dir/switch-prepare.sh" "$prelude" "source '$rc'
export PATH='$WORK/bin-$tool':\$PATH
'$vfox' use -p stub@1.0.0 >/dev/null"
      ;;
    asdf)
      printf 'export PATH="%s/shims:$PATH"\n' "$home" >"$rc"
      write_script "$dir/runtime.sh" "$prelude" "export PATH='$home/shims':\$PATH
hash -r
check_stub \"\$(stub)\""
      write_script "$dir/exec.sh" "$prelude" "check_stub \"\$('$ASDF' exec stub)\""
      write_script "$dir/current.sh" "$prelude" "'$ASDF' current stub >/dev/null"
      write_script "$dir/switch.sh" "$prelude" "'$ASDF' set stub 1.1.0"
      write_script "$dir/switch-prepare.sh" "$prelude" "'$ASDF' set stub 1.0.0"
      ;;
    mise)
      clean_env mise "$MISE" activate bash >"$rc" 2>/dev/null
      write_script "$dir/hook.sh" "$prelude" "exec '$MISE' hook-env -s bash >/dev/null"
      write_script "$dir/runtime.sh" "$prelude" "source '$rc'
export PATH='$WORK/bin-$tool':\$PATH
hash -r
check_stub \"\$(stub)\""
      write_script "$dir/exec.sh" "$prelude" "check_stub \"\$('$MISE' exec -- stub)\""
      write_script "$dir/current.sh" "$prelude" "'$MISE' current stub >/dev/null"
      write_script "$dir/switch.sh" "$prelude" "'$MISE' use stub@1.1.0 >/dev/null 2>&1"
      write_script "$dir/switch-prepare.sh" "$prelude" "'$MISE' use stub@1.0.0 >/dev/null 2>&1"
      ;;
    proto)
      clean_env proto "$PROTO" activate bash 2>/dev/null | grep -v '^{"type"' >"$rc" || true
      write_script "$dir/hook.sh" "$prelude" "exec '$PROTO' activate bash --export >/dev/null 2>&1"
      write_script "$dir/runtime.sh" "$prelude" "export PATH='$home/shims':\$PATH
hash -r
check_stub \"\$(stub)\""
      write_script "$dir/exec.sh" "$prelude" "check_stub \"\$('$PROTO' run stub -- stub 2>/dev/null)\""
      write_script "$dir/current.sh" "$prelude" "'$PROTO' status >/dev/null 2>&1"
      write_script "$dir/switch.sh" "$prelude" "'$PROTO' pin stub 1.1.0 >/dev/null 2>&1"
      write_script "$dir/switch-prepare.sh" "$prelude" "'$PROTO' pin stub 1.0.0 >/dev/null 2>&1"
      ;;
  esac

  # vfox's bash activation ends with `trap 'vfox env --cleanup' EXIT`, which
  # fails when `vfox` is not on PATH, for example in a non-interactive shell.
  if [ -f "$rc" ]; then
    python3 - "$rc" "$WORK/bin-$tool/vfox" <<'PY'
import sys
path, vfox = sys.argv[1], sys.argv[2]
text = open(path).read()
text = text.replace("trap 'vfox env --cleanup' EXIT", "trap '" + vfox + " env --cleanup' EXIT")
open(path, "w").write(text)
PY
  fi

  # Starting an interactive shell whose startup file activates the tool.
  write_script "$dir/shell.sh" "$prelude" "exec bash --noprofile --rcfile '$rc' -i -c exit 2>/dev/null"
}

# write_script FILE PRELUDE BODY
write_script() {
  {
    echo '#!/usr/bin/env bash'
    echo 'set -euo pipefail'
    echo 'check_stub() { [ "$1" = "stub 1.0.0" ] || { echo "unexpected stub output: $1" >&2; exit 1; }; }'
    printf '%s\n' "$2"
    printf '%s\n' "$3"
  } >"$1"
}

for tool in "${TOOLS[@]}"; do
  case "$tool" in
    vfox-pr | vfox-main) setup_vfox "$tool" ;;
    asdf) setup_asdf ;;
    mise) setup_mise ;;
    proto) setup_proto ;;
  esac
  # The activation scripts of vfox call a bare `vfox` in their exit trap; point
  # it at the binary under test through a symlink directory on PATH.
  mkdir -p "$WORK/bin-$tool"
  case "$tool" in
    vfox-pr | vfox-main) ln -sf "$(vfox_bin "$tool")" "$WORK/bin-$tool/vfox" ;;
    asdf) ln -sf "$ASDF" "$WORK/bin-$tool/asdf" ;;
    mise) ln -sf "$MISE" "$WORK/bin-$tool/mise" ;;
    proto) ln -sf "$PROTO" "$WORK/bin-$tool/proto" ;;
  esac
  write_case_scripts "$tool"
done

CASES=(hook runtime exec current switch shell)

# check CASE TOOL -- runs the case script once so a broken setup fails loudly
# before timing.
check() {
  local c=$1 tool=$2 script=$WORK/cases/$2/$1.sh
  [ -f "$script" ] || return 0
  if ! bash "$script" >/dev/null; then
    echo "setup check failed: $c for $tool" >&2
    bash "$script" || true
    exit 1
  fi
}

for c in "${CASES[@]}"; do
  for tool in "${TOOLS[@]}"; do
    check "$c" "$tool"
  done
done

# The switch check leaves every project on 1.1.0; put them back on 1.0.0.
for tool in "${TOOLS[@]}"; do
  bash "$WORK/cases/$tool/switch-prepare.sh" >/dev/null
done

# Rotated rounds: in round r, the tool at index i runs at position (i + r) mod n.
n=${#TOOLS[@]}
for c in "${CASES[@]}"; do
  for ((r = 0; r < ROUNDS; r++)); do
    for ((i = 0; i < n; i++)); do
      tool=${TOOLS[$(((i + r) % n))]}
      script=$WORK/cases/$tool/$c.sh
      [ -f "$script" ] || continue
      prepare=()
      if [ "$c" = switch ]; then
        prepare=(--prepare "bash '$WORK/cases/$tool/switch-prepare.sh'")
      fi
      "$HYPERFINE" --runs 1 --warmup 0 --style none "${prepare[@]}" \
        --export-json "$RESULTS/${c}__${tool}__r${r}.json" \
        "bash '$script'" >/dev/null
    done
  done
done

meta=(
  "runner: $(uname -s) $(uname -m)"
  "vfox (PR): $("$VFOX_PR" --version 2>/dev/null | head -n 1)"
  "asdf $ASDF_VERSION, mise $MISE_VERSION, proto $PROTO_VERSION"
  "stub runtime 1.0.0 and 1.1.0, built from scripts/bench/stub"
  "rounds: $ROUNDS, one run per tool per round, tool order rotated each round"
)
if [ -n "$VFOX_MAIN" ]; then
  meta+=("vfox (main): $("$VFOX_MAIN" --version 2>/dev/null | head -n 1)")
fi
args=()
for m in "${meta[@]}"; do
  args+=(--meta "$m")
done
if [ -n "$OUT" ]; then
  python3 "$BENCH_DIR/report.py" "$RESULTS" --title "Benchmark on $OS $ARCH" "${args[@]}" | tee "$OUT"
else
  python3 "$BENCH_DIR/report.py" "$RESULTS" --title "Benchmark on $OS $ARCH" "${args[@]}"
fi
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  python3 "$BENCH_DIR/report.py" "$RESULTS" --title "Benchmark on $OS $ARCH" "${args[@]}" >>"$GITHUB_STEP_SUMMARY"
fi
