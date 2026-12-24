# R53-A 后三 ABI .so 重建证据（2026-12-25）

## 背景
- R53-A 修改 Rust 源码后，`armeabi-v7a` 的 `liblegado_ffi.so` 仍旧（指纹 `3bb5e71e74d5fcec…`），`arm64-v8a` / `x86_64` 已被更新到当前源码树指纹。
- 本任务仅重建 `.so`，不构建 APK。

## 执行命令
```
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/build-android.ps1 -Mode release -Targets "aarch64,armv7,x86_64"
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/rust-fingerprint.ps1 -Check -Targets "aarch64,armv7,x86_64"
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/verify-ffi-android.ps1 -Targets "aarch64,armv7,x86_64"
pwsh.exe -NoProfile -ExecutionPolicy Bypass -File rust/scripts/verify-ffi-android.ps1 -Mode release -Targets "aarch64,armv7,x86_64"
```

## 构建结果
- 开始：2026-12-25T03:02:27+08:00，结束：2026-12-25T03:03:51+08:00（总耗时约 84s），EXIT=0。
- NDK：D:\Android\ndk\28.2.13676358；Mode：release；FRB content hash：192145144。
- 各 ABI cargo 耗时：
  - aarch64-linux-android（arm64-v8a）：0.45s（已是最新，无重编）
  - armv7-linux-androideabi（armeabi-v7a）：1m 17s（重编 legado-core/parser/net/book/db/js/fetcher/server/ffi）
  - x86_64-linux-android（x86_64）：0.38s（已是最新，无重编）
- 产物大小：arm64-v8a 52.6 MB、armeabi-v7a 34.7 MB、x86_64 53.1 MB。

## 三 ABI 指纹 / mtime / sha256

| ABI | 重建前 sha256 | 重建后 sha256 | 重建后 mtime | quickjs | rustFingerprint | 状态 |
|---|---|---|---|---|---|---|
| arm64-v8a | a3cb7578…6de0e6 | a3cb7578…6de0e6（未变） | 2026-12-25 02:46:46 +0800 | true | 2c28da5e37d27f35… | 一致 |
| armeabi-v7a | 55cd64c8…79cbd27 | 9781721c0fd1791be3635a8d6dfa838531fc5d4200577f3b88b8386047c85059 | 2026-12-25 03:03:50 +0800 | false | 2c28da5e37d27f35… | 已重建 |
| x86_64 | 749365ff…bd0950c | 749365ff…bd0950c（未变） | 2026-12-25 02:48:13 +0800 | true | 2c28da5e37d27f35… | 一致 |

当前 Rust 源码树指纹：`2c28da5e37d27f3523217e6f5978b95c424614bf4988e94a4bf6489e57870994`

## 复验结果
- `rust-fingerprint.ps1 -Check`：三 ABI 均一致，`DECISION=REUSE fingerprint=2c28da5e37d27f3523217e6f5978b95c424614bf4988e94a4bf6489e57870994`
- `verify-ffi-android.ps1`：`=== FFI verify PASSED (FFI 面与 Rust 源码指纹一致，复用现有 .so) ===`，exit 0（默认 debug 与 `-Mode release` 两次均通过）

## 证据文件
- `00_pre_state.txt` 重建前 mtime/sha256/.meta
- `01_fingerprint_before.txt` 重建前指纹检查（REBUILD）
- `02_build.log` 构建完整日志
- `03_fingerprint_after.txt` 重建后指纹检查（REUSE）
- `04_verify_ffi.txt` verify 输出（默认参数）
- `04b_verify_ffi_release_mode.txt` verify 输出（-Mode release）
- `05_post_state.txt` 重建后 mtime/sha256/.meta

## 说明
- `flutter_legado/android/app/src/main/jniLibs/` 按仓库 `.gitignore` 不入库，仅提交本证据目录；未使用 `git add -f`。
- 未构建 APK，未改动 Dart 侧文件。
