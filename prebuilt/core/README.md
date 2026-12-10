# fqapi-core — 万源同观的核心引擎

主仓（`wanyuan-tongguan`）的内核单独放在这里：产物、源码、校验、市场索引都在这个仓库，
主仓只管界面和业务，换核从 App 的插件市场里点。

## 为什么要拆

核心（Rust + flutter_rust_bridge）编一次几十分钟，跟界面版本完全两条节奏。
拆出来之后：

- 主仓不再绑 Rust 工具链，克隆下来装 Flutter 就能出包（用 `prebuilt/core` 里的产物）
- 换核不用重新发版：市场里挑版本，下完校验、落盘、重启就是新核心
- 内核崩了能自愈：启动前先记一笔「正在试」，这次进程没能通过健康检查，
  下次启动自动删掉导入核、退回内置核，不会把人卡在黑屏

## 目录

```
core/                     三 ABI 产物，市场直接从这里下
manifest.json             市场索引（App 认这个）
SHA256SUMS.txt            产物校验清单
rust/                     核心源码（cargo 工程）
scripts/build-core.sh     编三 ABI + 校验 + 写 manifest
scripts/verify-core.py    校验 ELF 格式 / 架构 / FRB 必需符号
scripts/make-manifest.py  把产物写进 manifest.json
```

## 发一版新的

```bash
# 1. 编（需要 NDK r28，rustup 三 target）
ANDROID_NDK_HOME=/path/to/ndk/28.2.13676358 ./scripts/build-core.sh 2026.12.21 \
  --notes "这版改了什么"

# 2. 提交并打标签（云端会自动再编一遍并挂 Release）
git add core manifest.json
git commit -m "core: 2026.12.21"
git tag v2026.12.21
git push origin main --tags
```

市场按 `manifest.json` 里最新一条显示。旧版本条目留着，用户可以往回换。

## App 怎么用

「我的」→ 插件市场 → 分类条选「内核」：

- 当前核心（内置 / 导入 · 版本）
- 版本列表：换用 → 下载 → 校验（格式 / 架构 / sha256 / FRB 指纹）→ 落盘
- 本地导入：自己编的包也能换，走同一套校验
- 恢复内置：停用并删掉导入的核
- 市场源：换成自己的 manifest 地址

换核不改站点、书架和设置；新核在重启后生效。

## 校验链（少一条都不行）

1. **sha256**：市场下完先对摘要，对不上直接扔
2. **ELF/PE/Mach-O 头**：自己解头判断格式，不看扩展名
3. **架构**：arm64 / armv7 / x86_64 必须和本机一致
4. **符号**：`frb_get_rust_content_hash`、`frb_dart_fn_deliver_output` 必须导出
5. **FRB content-hash**：接口指纹对不上就拒收（说明和这版 App 的绑定不匹配）
6. **启动健康检查**：试跑没通过，下次启动自动回滚

## 注意

- 产物只放 Android 三 ABI。桌面端的核在主仓各自构建流程里出，不在这里发。
- `rust/testdata` 里有测试用的抓包样本，别删，测试靠它。
- 版本号跟 App 版本对齐（`2026.12.21`），方便对上「这版 App 配这版核」。
