# Install the complete Zig 0.17.0 SDK

The G2.1 bundle pairs the published G2 Zig driver and libraries with the
`b2fc2e87` version of `bin/z_llvm`. It compiles pure Zig and its compiler
runtime in ReleaseFast for baseline `x86_64-linux-gnu`. The original G2
download has a separate tag and checksum. [G2.1 manifest](evidence/artifacts/zig-z_llvm-releasefast-x86_64-linux-gnu-g2.1.json) · [Original G2 release](https://github.com/alogic0/z-llvm/releases/tag/sdk-0.17.0-g2)

## Install the reviewed archive

Start in an empty directory on x86-64 Linux with curl, GNU tar, zstd and
sha256sum. These commands verify the archive, install it under a new
versioned directory and check both executables. [G2.1 release assets](https://github.com/alogic0/z-llvm/releases/tag/sdk-0.17.0-g2.1)

```sh
set -eu
release_url=${release_url:-https://github.com/alogic0/z-llvm/releases/download/sdk-0.17.0-g2.1}
archive=zig-z_llvm-0.17.0-g2.1-x86_64-linux-gnu.tar.zst
sdk=${sdk:-"$HOME/zig-zllvm-0.17.0-g2.1"}
curl --fail --location --retry 3 --output "$archive" "$release_url/$archive"
printf '%s  %s\n' b47594d8a121979620b484d1982331125e414543f20175d5e5e2981aa81409d6 "$archive" | sha256sum --check -
mkdir "$sdk"
tar --zstd --no-same-owner --same-permissions --delay-directory-restore -xf "$archive" -C "$sdk"
(cd "$sdk" && sha256sum --check - <<'SUMS'
f8b24bfd4613325a9b25abd6d912c6174ae3d341a3d1722bdf835cd7f66f39f4  bin/zig
d70dcb65c1868db52edeaa4c8d5e8e94e2f5acd49fe1244315e333db2609305e  bin/z_llvm
SUMS
)
```

## Local provider candidate for G2

The local `b2fc2e87` candidate packages the `z_llvm` executable for baseline
x86_64-linux-gnu. G2.1 includes this provider. These standalone instructions apply to an existing original G2 installation.
The archive is available from the development workspace's local artifact store.
Its [candidate manifest](evidence/artifacts/z_llvm-provider-b2fc2e87-x86_64-linux-gnu.json)
records the source revision, builder identities, executable checksum and archive
checksum. The [optimizer report](evidence/optimizer_verification_20261127.md)
identifies the separate provider binaries used for timing.

Run the following commands from the repository root. The default archive
path names the retained copy on the development machine. On another machine,
set `provider_archive` to the copy you transferred and `sdk` to your extracted G2 SDK.

```sh
set -eu
provider_archive=${provider_archive:-local-state/validations/g2-provider-candidate-20261128/batch-01/package-01/z_llvm-provider-b2fc2e87-x86_64-linux-gnu.tar.zst}
sdk="${sdk:-$HOME/zig-zllvm-0.17.0-g2}"
candidate="${candidate:-$HOME/z_llvm-provider-b2fc2e87-x86_64-linux-gnu}"
archive_sha=d8bc995f7deffeb132d0bd2206062ae242556ed5b46727cb5cb456e73ca77724
binary_sha=d70dcb65c1868db52edeaa4c8d5e8e94e2f5acd49fe1244315e333db2609305e
printf '%s  %s\n' "$archive_sha" "$provider_archive" | sha256sum -c -
mkdir "$candidate"
tar --zstd -xf "$provider_archive" -C "$candidate"
printf '%s  %s\n' "$binary_sha" "$candidate/bin/z_llvm" | sha256sum -c -
"$sdk/bin/zig" build-exe test/zig/integrated/std_debug_hello.zig \
  -O ReleaseFast -target x86_64-linux-gnu -mcpu=baseline \
  -fllvm -fno-libllvm -fno-lld --zllvm-object-provider "$candidate/bin/z_llvm" \
  -femit-bin=./hello
./hello
```

The program prints `hello` on standard error. Use the same absolute candidate
path for `--zllvm-object-provider` on subsequent compilations. When copying
the archive to another machine, include the manifest and use its SHA-256
values for both checks.

## Local C development SDK

Local preview 2 includes the Zig driver, Aro frontend, `z_llvm` emitter, GNU
assembler and musl sources for x86-64 Linux. A GNU executable uses the host's
libc development headers, startup objects and libraries, including the GCC
startup objects on the tested Ubuntu layout. A static musl build uses the
SDK's own headers, startup objects and libc. Both routes run with the bundled
compiler tools.

Copy the files from
`local-state/validations/sdk-c-support/batch-01/driver-final-package-01/assets/`
to the target machine. In that directory, verify the assets, extract into a
fresh directory and compile a standalone program.

```sh
sha256sum -c SHA256SUMS
mkdir c-sdk
tar --zstd -xf zig-z_llvm-0.17.0-c-linux-preview.2-x86_64-linux.tar.zst -C c-sdk
sdk=$(realpath c-sdk)
(cd "$sdk" && sha256sum -c BINARIES.sha256)
printf '%s\n' '#include <stdio.h>' 'int main(void) { return puts("hello") < 0; }' > hello.c
"$sdk/bin/zig" cc -c hello.c -o hello.o
"$sdk/bin/zig" cc hello.c -o hello
./hello
"$sdk/bin/zig" cc -target x86_64-linux-musl -static hello.c -o hello-musl
./hello-musl
```

Both programs print `hello`. The 52,056,916-byte SDK archive has SHA-256
`25b8c7db0c50ef31f03f6738ef5b65532c1f61633fc496a2f4ba8131239459a3`.
The first static link builds musl and caches it for subsequent links. The
accompanying README covers the supported optimization modes, minimal GNU
sysroots and rebuilding the tools from the supplied source archives.
[Installed tests and compile times](evidence/direct_c_sdk_x86_64.md)

## Build from the pinned sources

The driver and libraries come from Zig revision `bd0e36fa`, as shipped in
G2. The updated provider was built from backend revision `b2fc2e87` using
the original G2 driver and object provider. Both matching source archives
are release assets. From an empty directory, verify their checksums and
the commit IDs embedded by Git before extracting them.

```sh
set -eu
release_url=${release_url:-https://github.com/alogic0/z-llvm/releases/download/sdk-0.17.0-g2.1}
for file in zig-bd0e36fa-src.tar.zst z_llvm-b2fc2e87-src.tar.zst; do
  curl --fail --location --retry 3 --output "$file" "$release_url/$file"
done
sha256sum --check - <<'SUMS'
922c3208d627a2216f3d0b4731f2d25405a20d6d6ac022feee1d7d862cdc2039  zig-bd0e36fa-src.tar.zst
946950086982f9484ae4786fae65c9b76bcb82ed735d39d86bf19680a0169af0  z_llvm-b2fc2e87-src.tar.zst
SUMS
zstd -d zig-bd0e36fa-src.tar.zst -o zig-src.tar
zstd -d z_llvm-b2fc2e87-src.tar.zst -o backend-src.tar
test "$(git get-tar-commit-id < zig-src.tar)" = bd0e36fadb55abd10f502dac3d194488ff861ab8
test "$(git get-tar-commit-id < backend-src.tar)" = b2fc2e875c83def66dc0e9eaa3b8d0e95ef3a446
tar -xf zig-src.tar
tar -xf backend-src.tar
```

To build the updated provider, set `g2` to an absolute path to the original
G2 SDK. This command installs a fresh copy into `rebuilt-provider/bin`.
To bootstrap the driver and libraries from source, follow the original G2
source build. [G2 bootstrap instructions](https://github.com/alogic0/z-llvm/blob/498d0a2b092afc961332933b24ed32c423a6e320/docs/install_toolchain.md#build-from-the-pinned-sources)

```sh
set -eu
g2=${g2:-"$HOME/zig-zllvm-0.17.0-g2"}
work=$(pwd -P)
(cd "$work/backend-src" && "$g2/bin/zig" build install \
  --prefix "$work/rebuilt-provider" --cache-dir "$work/local-cache" --global-cache-dir "$work/global-cache" -j1 \
  -Dtarget=x86_64-linux-gnu -Dcpu=baseline -Doptimize=ReleaseFast -Dstrip=true \
  -Dzllvm-object-provider="$g2/bin/z_llvm")
```

## Check the installation

With `sdk` pointing to the G2.1 installation, run the driver and compile a
Zig program. Expect `0.17.0` from the driver and `hello` on standard error
from the executable.

```sh
"$sdk/bin/zig" version
demo=$(mktemp -d)
printf '%s\n' 'pub fn main() void { @import("std").debug.print("hello\n", .{}); }' > "$demo/main.zig"
"$sdk/bin/zig" build-exe "$demo/main.zig" -O ReleaseFast -target x86_64-linux-gnu \
  -mcpu=baseline -fllvm -fno-libllvm -fno-lld --zllvm-object-provider "$sdk/bin/z_llvm" \
  -femit-bin="$demo/hello" && "$demo/hello"
```
