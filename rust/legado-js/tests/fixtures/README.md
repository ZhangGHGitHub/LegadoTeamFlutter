# legado-js 测试夹具

本目录为 `legado-js` 自持测试夹具。`songhe/` 于 2026-10-01 从
`legado-ffi/tests/fixtures/songhe/` 迁移/复制而来（P2 工程卫生：消除 `legado-js`
测试对 `legado-ffi` 测试夹具的跨 crate 路径引用，保证 legado-js 可独立移动/裁剪，
稀疏检出或仅检出 legado-js 时测试不挂；迁移模式参照 `legado-fetcher/tests/fixtures/README.md`）。

夹具均为**采集自真实站点的逐字数据**，请勿手改字节（含格式化）；如需更新请重新采集
并同步更新本文件中的 sha256。

## songhe 清单

| 文件 | 消费测试（`src/host_api/quickjs_impl.rs` 单元测试） | 来源与归属 |
|---|---|---|
| `detail.json` | `test_binding_songhe_detail_kind_no_zero_words` | 真实源「🏷松鹤庭沐·言璃」详情响应（curl 采集）；原位于 `legado-ffi/tests/fixtures/songhe/`，ffi 侧零引用，**迁移后已删除 ffi 副本**，本目录为唯一持有者 |
| `chapters.json` | `test_binding_songhe_chapters_no_free_lock` | 同名源目录页响应；原位于 `legado-ffi/tests/fixtures/songhe/`，ffi 侧零引用，**迁移后已删除 ffi 副本** |
| `search.json` | `test_binding_songhe_search_category` | 同名源真实搜索响应；**ffi 侧仍有引用**（`legado-ffi/examples/dbg_songhe_bookurl.rs` 默认读 `tests/fixtures/songhe/search.json`），故 ffi 保留原件、本目录留同源副本（双同步） |
| （`source.json`） | 本 crate 不消费 | 仍由 `legado-ffi/examples/dbg_songhe_{bookurl,explore,switch_break2}.rs` 使用，未迁移 |

sha256（2026-10-01 迁移时）：

```
16a6497d40e64dfbfa5ad88f632c0c70052ec86c9d6316702d9e66461c2d3357  chapters.json
4d32b1f120fb6e2ed2000049260fcdf835b4ac8b7bb3b81559766a88a69a52eb  detail.json
6a1a5cfa1c4af8dcb05da4758c9d192957cd41924b4336c9919d0dfd458e8bc5  search.json
```

## rar 清单

`rar/` 于 2026-12-27（ARMv7 JS 验证：`rar` 0.4 → `rars`）从 `legado-book/tests/fixtures/`
逐字复制而来，覆盖旧 `rar` 0.4 不具备的能力面（RAR4 STORE/压缩/固实、RAR5 压缩/固实、
加密、以及分卷/路径穿越/绝对路径等安全拒绝用例）。夹具由脚本/工具构造（非真实站点采集），
消费测试为 `src/host_api/archive_utils.rs` 单元测试。请勿手改字节；如需更新请重新构造并
同步更新本文件 sha256（与 `legado-book` 副本保持一致）。

| 文件 | 用途 |
|---|---|
| `rar4_store.rar` | RAR4 STORE 解压（旧库完全不支持 RAR4） |
| `rar4_compressed.rar` | RAR4 压缩（LZSS/PPMd）+ 传统编码中文文件名 |
| `rar4_solid.rar` | RAR4 固实（共享历史解码） |
| `rar5_store.rar` | RAR5 STORE 多条目（含二进制条目） |
| `rar5_compressed.rar` | RAR5 压缩条目 |
| `rar5_solid.rar` | RAR5 固实（非固实前驱条目交错） |
| `rar5_encrypted.rar` | 明文头 + 加密载荷（无密码须失败） |
| `rar5_header_encrypted.rar` | 头部加密（无密码解析期失败） |
| `rar5_absolute.rar` | 绝对路径条目（整包拒绝） |
| `rar5_traversal.rar` | `../` 路径穿越条目（整包拒绝、不写出） |
| `rar5_volume_part1.rar` | 分卷归档（明确拒绝） |

sha256（2026-12-27 复制时，与 legado-book 副本一致）：

```
31871b1b9d0b80a7d427dab4a7b73f5e7c1ba8506b0c91ef37c613d254c2cd71  rar4_compressed.rar
d86e6d4d15f29bc57a73982b3e4fd7450ca50d41892b6b81bda897aed717c85d  rar4_solid.rar
8630020356e4b2d693d51f7e736d00898ed8e4e52395c515ec222580e426fd63  rar4_store.rar
9d6525b92513e4b418f4493c67c4f67272191688f55bc2fc5e633565817f9c15  rar5_absolute.rar
ffd7fd5f4c32e7462fb06271aaa0528d6d7d98742aa2144eb2f7db9be6200d46  rar5_compressed.rar
54dcda06a58bfe1568598e6fd846008bdf9d1f70a589643d96ebf76b84f3b6a3  rar5_encrypted.rar
7f3bcf69500caa82a190e2b96fef1d6b45e7ade48044af375a9c43749218a5b3  rar5_header_encrypted.rar
e66379050908fc47a9ac0d01f24fd15b124e36d81a49e01e59351289842290ed  rar5_solid.rar
80dde8e99bc8b189ce55b63fd052506cf117b65d344062058585796c3ae51ac8  rar5_store.rar
6da4db82f082aea8b22217f24f61ec0527611df9bdf94f8a76b89416a0399b78  rar5_traversal.rar
50fb2485aee5a3b1c9b60c598f1dcb174421fd2f3fd159000691b96f115de644  rar5_volume_part1.rar
```

## 双同步纪律

- `search.json` 为 legado-js 与 `legado-ffi` **双方持有**的同源副本：任何改动必须双处
  同步（本目录与 `legado-ffi/tests/fixtures/songhe/search.json`），并同步更新本文件
  sha256。
- `detail.json`、`chapters.json` ffi 侧已无引用并删除，legado-js 为唯一持有者；如未来
  ffi 需要复用，请从本目录复制一份自持副本，不要写跨 crate 相对路径。
- legado-js 测试只允许引用本 crate 目录内的夹具路径
  （`env!("CARGO_MANIFEST_DIR") + "/tests/fixtures/…"`）；由
  `quickjs_impl.rs::tests::test_songhe_fixtures_local_and_present` 守卫存在性与
  路径不得逃逸 crate 目录。新增跨 crate 反向引用一律禁止。
