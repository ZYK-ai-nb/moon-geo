# MoonGeo

用 MoonBit 维护二维区域，查询一个点属于哪些区，或一条路线在哪些区内经过。支持带孔多边形、多面区域和可更新的 R-tree。运行库只依赖 MoonBit 标准库，使用 Apache-2.0 许可证。

[工作台与示例](docs/atlas.md) · [独立库调用](README.mbt.md) · [长序列测试](docs/stateful.md) · [性能实测](docs/benchmarks.md) · [三条实现路径对照](docs/delivery-comparison.md)

## 先看一次区域调整

在仓库根目录运行 `python scripts/build_atlas.py`，双击生成的 `work/atlas/MoonGeo.html`。构建需要 MoonBit 和 Python 3.10+，运行只需要浏览器。也可以从 [GitHub Actions 的成功记录](https://github.com/ZYK-ai-nb/moon-geo/actions/workflows/ci.yml) 下载 `moon-geo-atlas` 后解压。

![MoonGeo 区域工作台，展示省级区域、居民点和未命中点](docs/atlas.png)

选择“预览两省暂停服务”，观察 72 个居民点中哪些会失去分配。预览时仍有 71 个点已分配，提交后剩 45 个，撤销后恢复到 71 个。图形来自 Natural Earth，服务变动为模拟。切换配送区示例还可以查看共享边、院落和订单权重。[查看来源、操作与验证](docs/atlas.md)。

**源码 0.4.0** 新增 `workflow.Session`。应用可以反复向一个图层发出查询、编辑和恢复请求。工作台使用这一接口。[连续编辑测试](docs/stateful.md)会在每步操作后比较会话与文件结果，并用独立模型逐点重查归属。需要单次查询时仍可直接调用 `RegionIndex`。

**RC3 安装**　使用 `1.0.0-rc3+59b6157b9`。0.4.1 修复了从下载包严格构建 CLI 时 `Session` 的 W0102，调用方法和批次行为不变。　在使用方工程运行 `moon add ZYK-ai-nb/moon-geo@0.4.1`，再按[库调用示例](README.mbt.md)导入。处理外部区域编号时，请保留原始 JSON 文本。若上游先把 `1.0000000000000001` 转成浮点数再序列化，接收端只能看到 `1`。

## 复验非法编号不会误删区域

在本仓库根目录分别运行以下命令。第一条需要 MoonBit 和 Node.js，第二条需要 MoonBit 和 Python 3.10+。

```sh
node scripts/query_geojson.mjs testdata/id-regression.json
python scripts/check_consumer.py
```

1. 第一条故意请求删除非法编号，预期退出码 **1**。顶层 `ok=true` 说明请求已执行。中间的 `results[1].ok=false` 表示删除遭拒。首尾查询都应命中 `[1]`，版本保持 1。
2. 第二条在独立工程调用 `workflow.run`，分别用原始输入和合法的 `100e-2` 做对照。后者应成功删除区域 1，再查为空，版本变为 2。Wasm、Wasm-GC 和 JS 都应通过，退出码 **0**。验证已发布的库可在此仓库运行 `python scripts/check_registry_consumer.py --version 0.4.1`。

## 离线命令行

用 MoonBit、Node.js 和 Python 运行 `python scripts/build_portable.py`，得到 `work/moon-geo-node.zip`。将它解压到另一台只装有 Node.js 22 或更新版的电脑，进入解压目录运行 `node scripts/query_geojson.mjs testdata/service-change.json areas.json`。无需安装编译器或访问包注册表。下方源码命令使用同一个文件读取入口。

## 在提交改动前看清影响

把一个配送区拆成两个，旧区域里的内院仍须排除，共享边上的订单只能派给一个区。下面的示例先预览受影响的点，再提交编辑、分配订单、从路线中扣掉内院，最后导出可重新打开的快照。请在源码根目录使用 MoonBit 1.0.0-rc3+59b6157b9 和 Node.js 运行。

```sh
node scripts/query_geojson.mjs testdata/service-change.json work/areas.json
```

查看输出的 `results[4].summary`。20 个单位的订单中，11 区分得 4，12 区分得 11，内院中的 5 未分配。结果按输入顺序保留每个点，方便查出具体哪笔订单未派出。[逐步查看输入和结果](docs/service-changes.md)。

| 需求 | 文档与可运行示例 |
|---|---|
| 找最近的服务区、测量路线经过的区间、查询两层相交对 | [距离、路径与区域查询](docs/spatial-queries.md) |
| 审核修改、对比新旧归属、撤销和解决冲突 | [版本与审阅](docs/revisions.md) |
| 从空间数据库导入文本或二进制几何 | [二维 WKT、WKB 和带 SRID 的交换格式](docs/interchange.md) |
| 处理重叠区域中的订单、导出和重开快照 | [文件接口与空间分配](docs/service-changes.md) |

## 十二月维护 · 编号与原子编辑

十一月报名初审通过，正式验收因非法小数编号可能误删已有区域而未通过。0.3.0 在导入、插入、替换和删除前按原始 JSON 数字验证 Int32。外部编号 `1.0000000000000001` 会被拒绝，区域 1 和版本号保持不变。

新增 `RegionIndex::apply_batch` 和文件操作 `batch`。一次拆分服务区可把删除旧区和新增两个分区一起提交。版本不符、编号冲突或任一修改失败时，原区域和索引都保留。

[三条配送区实现路径](docs/delivery-comparison.md)在全部 64 组判定上结果相同。MoonGeo 的价值在于把变更预览、版本条件、批量提交和订单分配放在同一图层上。已有完整业务逻辑的使用方可继续使用原有几何组件。关于索引选择，参见[不同规模的实测和重叠反例](docs/benchmarks.md)。

文件接口接受 UTF-8 JSON。插入和替换按 Feature 或 encoded 记录自身的 `id` 定位，删除只读取操作对象的 `id`。如需防止旧版本覆盖新数据，请使用 `batch` 并传入 `expected_revision`。工作流拒绝未声明的请求和操作字段，详见[字段表与失败处理](docs/december-maintenance.md#文件接口的输入和结果)。

```sh
node scripts/query_geojson.mjs testdata/atomic-edits.json
python scripts/check_exact_ids.py
python scripts/check_atomic_edits.py
python scripts/check_request_files.py
```

第一个示例的查询依次命中 `[2]`、`[3]`、`[2,3]`、`[]`。后三项另需 Python 3.10+。最后一项用一个带内院的仓库验证错误搬迁遭拒、原址归属保留和正确重试。查看[本月维护范围和原始反例](docs/december-maintenance.md)、[验收说明](docs/验收说明.md)及[可复制的库调用](README.mbt.md)。

## 十一月新增

在十月 `0.1.1` 基础上，`0.2.0` 新增受限 GeoJSON 导入与文件查询工作流。当前版本需要 MoonBit 0.10.21 或更新版本。实施方案、复现命令与限制见 [实施方案](docs/十一月本地实施方案.md)，采用取舍见 [同任务实测](docs/package-comparison.md)。

```sh
node scripts/query_geojson.mjs testdata/geojson-demo.json work/geojson-result.json
```

Node.js 仅负责文件读写和构建，JSON 解析、几何、索引与更新逻辑由 MoonBit 执行。首次运行需要已安装 MoonBit 和 Node.js。

## 快速体验

安装 MoonBit 后，在仓库根目录运行：

```sh
moon run examples/service_area --target js
```

示例模拟一个带排除区的服务范围：点落在排除区时被判为服务范围外，更新范围后成为内部命中，删除范围后不再有候选；边界是否计入由调用者决定。运行时会执行断言。示例使用平面坐标，不是经纬度，也不是实际用户数据。

```text
revision=1 point=(3,3): candidate=101, outside (inside excluded zone)
revision=1 point=(2,3): boundary excluded; ring=1, edge=3
revision=2 point=(3,3): inside; hits=[101]
revision=3 point=(3,3): area removed; candidates=0
revision=4 distant region: hits=[102]; no fixed world extent
```

完整使用说明及四个例子见 [README.mbt.md](README.mbt.md)。

- [功能边界与算法口径](docs/semantics.md)
- [同类调研与差异](docs/related-work.md)
- [生态重合与独立贡献说明](docs/independent-contribution.md)
- [固定版本同任务实测](docs/package-comparison.md)
- [算法来源与许可证](docs/provenance.md)
- [十一月申报书](docs/申报书-十一月本地草稿.md)
- [申报补充材料：任务、状态契约与贡献范围](docs/submission-evidence.md)
- [十月申报历史](docs/申报书草稿.md)
- [本地验证记录](docs/validation/2026-10-29.md)
- [十一月验证记录](docs/validation/2026-11-19.md)

模块账号：`ZYK-ai-nb/moon-geo`。代码仓库：[ZYK-ai-nb/moon-geo](https://github.com/ZYK-ai-nb/moon-geo)。

十一月历史记录见[五轮维护记录](docs/validation/2026-11-23.md)和 [0.2.1](docs/release-0.2.1.md)。更早版本见 [0.2.0](docs/release-0.2.0.md)、[0.1.1](docs/release-0.1.1.md) 和 [0.1.0](docs/release-0.1.0.md)。
