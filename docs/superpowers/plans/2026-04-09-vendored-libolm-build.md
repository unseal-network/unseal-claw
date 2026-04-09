# Vendored libolm Build Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make clean checkouts build `nullclaw` and `unseal` without any prebuilt local `vendor/libolm/libolm.a` or system-installed libolm, and then resume CLI acceptance fixes on that reproducible baseline.

**Architecture:** Replace the current hard dependency on an untracked static archive with a vendored-source libolm static library built inside `build.zig`. Keep the public C header layout under `vendor/libolm/` intact so existing Zig FFI include paths continue to work while the binary is produced reproducibly for each target. After the build baseline is fixed, use the isolated worktree to debug the failing advertised CLI commands against the real `keepsecret` acceptance environment.

**Tech Stack:** Zig 0.15.2 build system, vendored C sources for libolm, existing `vendor/libolm/*.h` FFI surface, real `unseal` CLI acceptance against `HOME=/tmp/unseal-keepsecret-home` and `UNSEAL_HOMESERVER=https://keepsecret.io`

---

### Task 1: Vendor libolm source and wire build.zig to compile it

**Files:**
- Create: `vendor/libolm/src/*.cpp` or upstream-equivalent source tree required to build libolm from source
- Modify: `build.zig`
- Verify: clean checkout in worktree builds without pre-existing `vendor/libolm/libolm.a`

- [ ] **Step 1: Identify the exact upstream source set needed by the current header surface**

Inspect the vendored header layout and upstream libolm source tree, then map the minimal source files needed for the current API surface (`olm`, `megolm`, `sas`, `pk`, utility helpers). Keep the vendored include layout stable.

Run: `find vendor/libolm -maxdepth 3 -type f | sed -n '1,200p'`
Expected: headers are present but no tracked source tree exists.

- [ ] **Step 2: Add the vendored libolm sources to `vendor/libolm/` in the worktree**

Copy the upstream libolm source files into a stable vendored location under `vendor/libolm/`, preserving any include paths expected by the upstream code and by the existing headers. Do not rely on Homebrew paths or external install locations.

Run: `find vendor/libolm -maxdepth 3 -type f | sed -n '1,260p'`
Expected: both headers and C/C++ source files are present in-repo.

- [ ] **Step 3: Replace `addObjectFile("vendor/libolm/libolm.a")` with an in-build static library**

In `build.zig`, create a static library target for libolm from the vendored source files, set include paths to `vendor/libolm`, and link that library into the main module and test modules instead of the untracked archive. Keep this change local to the build graph; do not change runtime code yet.

Implementation sketch in `build.zig`:
```zig
fn addLibolmDeps(module: *std.Build.Module, b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) void {
    const libolm = b.addStaticLibrary(.{
        .name = "olm",
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    libolm.addIncludePath(b.path("vendor/libolm"));
    libolm.addCSourceFiles(.{
        .root = b.path("vendor/libolm"),
        .files = &.{
            // exact upstream source list goes here
        },
        .flags = &.{ "-std=c++17" },
    });
    module.addIncludePath(b.path("vendor/libolm"));
    module.linkLibrary(libolm);
}
```
Expected: the build no longer references `vendor/libolm/libolm.a` as an external object file.

- [ ] **Step 4: Update all call sites of `addLibolmDeps` to pass target/optimize as needed**

Adjust the helper signature and the module/test call sites in `build.zig` so the same vendored libolm library is reused for executables and tests.

Run: `rg -n "addLibolmDeps\(" build.zig`
Expected: all call sites use the new helper signature consistently.

- [ ] **Step 5: Verify clean-worktree build succeeds without `vendor/libolm/libolm.a`**

Temporarily ensure the worktree does not contain a copied archive and run a full build from the isolated worktree.

Run: `test ! -f vendor/libolm/libolm.a && zig build`
Expected: `zig build` succeeds.

### Task 2: Lock in reproducible build behavior with regression coverage

**Files:**
- Modify: `build.zig`
- Create/Modify: lightweight build validation doc comment or test helper only if needed
- Verify: `zig build test --summary all`

- [ ] **Step 1: Add an explicit build-time failure message if vendored libolm sources are incomplete**

Guard the vendored-source path so missing source files fail with a direct message about the repository being incomplete, not a generic linker error.

Expected failure shape: `vendored libolm source missing: <path>`

- [ ] **Step 2: Run the full test suite on the worktree baseline**

Run: `zig build test --summary all`
Expected: the suite passes on a clean worktree with the vendored-source build.

### Task 3: Re-run advertised CLI acceptance and capture remaining product bugs

**Files:**
- Modify later only if acceptance exposes real product issues; do not preemptively change runtime code here
- Verify with real CLI commands against `keepsecret`

- [ ] **Step 1: Re-run the accepted CLI matrix under the real keepsecret environment**

Run the current acceptance commands with:
```bash
HOME=/tmp/unseal-keepsecret-home
UNSEAL_HOMESERVER=https://keepsecret.io
```
Include at least:
```bash
./zig-out/bin/unseal help
./zig-out/bin/unseal version
./zig-out/bin/unseal ops
./zig-out/bin/unseal ops runtime-status --json
./zig-out/bin/unseal ops rooms --json
./zig-out/bin/unseal ops devices --json
./zig-out/bin/unseal ops verification-status --json
./zig-out/bin/unseal ops to-device --json
./zig-out/bin/unseal ops repair retry-pending-a2d --json
./zig-out/bin/unseal ops repair refresh-device-keys --json
```
Expected: build-related failures disappear; only product-level command issues remain.

- [ ] **Step 2: Keep a fresh failure list and only then start runtime fixes**

Document which advertised commands still fail after the build baseline is fixed. Do not mix build-system fixes with runtime-command fixes in the same unreviewed patch.

