# Bazel `--experimental_remote_repo_contents_cache` / toolchains_llvm reproducer

Minimal, self-contained reproducer for a Bazel 9.1.0 failure that surfaces when
`--experimental_remote_repo_contents_cache` is used together with a remote
cache and a fresh `--output_user_root`:

```
ERROR: Compiling main.cc failed: (Exit 5): cc_wrapper.sh failed
ERROR: could not find clang; PWD="/proc/self/cwd"; PATH="/bin:/usr/bin:/usr/local/bin";
  toolchain_path_prefix=external/toolchains_llvm++llvm+llvm_toolchain_llvm/.
```

The repo `@@toolchains_llvm++llvm+llvm_toolchain_llvm` (which holds `bin/clang`)
is not on disk when a local action that needs it runs.

Filed upstream:

- bazel: https://github.com/bazelbuild/bazel/issues/29656
- toolchains_llvm: https://github.com/bazel-contrib/toolchains_llvm/issues/739

Cross-filed because we could not determine whether the gap is in Bazel's
contents-cache implementation or in how `toolchains_llvm`'s `llvm` extension
declares its repos.

Distinct from [bazel#29649](https://github.com/bazelbuild/bazel/issues/29649)
(the `--repository_cache` + `--output_user_root` regression). This reproducer
does not pass `--repository_cache`.

## Repro

```
./repro.sh
```

The script:

1. Brings up a local `buchgr/bazel-remote-cache:v2.6.1` Docker container on
   `127.0.0.1:9192` (status `:8180`).
2. Runs **pass 0** (warmup): `bazel build //:repro` with
   `--experimental_remote_repo_contents_cache`, a fresh
   `--output_user_root`, and the empty remote cache. Expected: succeed.
3. Runs **pass 1** (repro): same flag, a different fresh `--output_user_root`,
   the warmed remote cache, and `--action_env=FOO=<stamp>` to force every
   action's cache key to miss. Expected: fail with `could not find clang`.
4. Tears the container down on exit (success, failure, or signal).

Prints `REPRODUCED` if pass 0 succeeded and pass 1 failed.

Env overrides: `BAZEL`, `CONTAINER`, `IMAGE`, `PORT`, `STATUS_PORT`,
`SUFFIX`, `WORK0`, `WORK1`, `TARGET`, `PASS0_FLAG` (default `1`).

Subcommands:

- `./repro.sh pass1` &ndash; skip pass 0, only run pass 1.
- `./repro.sh down` &ndash; tear the container down and clean `/tmp/bazel-rrcc-*`.

## Conditions that we observed are required to reproduce

- `--experimental_remote_repo_contents_cache` enabled in both pass 0 and pass 1.
  Running pass 0 with the flag off (via `PASS0_FLAG=0`) does not reproduce on a
  fresh remote cache.
- Pass 1 uses a fresh `--output_user_root` (no on-disk toolchain repo).
- Pass 1 has at least one action that misses the action cache and must execute
  locally. With every action a hit, pass 1 succeeds because no local action
  needs to read the missing toolchain on disk.

## What we observed

Pass 1's DEBUG output reports materializing the parent extension-owning repos
(`@@rules_cc+`, `@@toolchains_llvm+`, `@@apple_support+`, `@@rules_kotlin+`)
from the remote contents cache. The extension-generated child repo
`@@toolchains_llvm++llvm+llvm_toolchain_llvm` is not mentioned in the DEBUG
output and is absent from the on-disk external repo directory when the
sandboxed compile starts.

A second target in this workspace, `//:no_toolchain` (a `genrule` that just
`echo`es to a file, no toolchain dependency), does **not** fail under the
same conditions. With `TARGET=//:no_toolchain ./repro.sh`, pass 1's local
action runs and succeeds.

## Files

- `MODULE.bazel` &ndash; pins `toolchains_llvm` 1.7.0 with LLVM 19.1.7.
- `BUILD.bazel` &ndash; `cc_binary //:repro` (the failing target) and
  `genrule //:no_toolchain` (the passing comparison target).
- `main.cc` &ndash; one source file; never mutated.
- `.bazelversion` &ndash; pins Bazel 9.1.0.
- `repro.sh` &ndash; the orchestrator.
