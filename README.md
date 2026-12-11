# MoonGeo

纯 MoonBit 的鲁棒二维空间查询库：精确方向判定、动态 R-tree、带边界诊断的区域查询。

## 十二月维护 · 0.3.0

十一月报名初审通过，正式验收因非法小数编号可能误删已有区域而未通过。0.3.0 在导入、插入、替换和删除前按原始 JSON 数字验证 Int32。外部编号 `1.0000000000000001` 会被拒绝，区域 1 和版本号保持不变。

新增 `RegionIndex::apply_batch` 和文件操作 `batch`。一次拆分服务区可把删除旧区和新增两个分区一起提交。版本不符、编号冲突或任一修改失败时，原区域和索引都保留。

首次运行请安装 MoonBit 和 Node.js，在解压后的源码根目录执行以下命令。文件接口接受 UTF-8 JSON。插入和替换只读取 Feature 自身的 `id`，删除只读取操作对象的 `id`。如需防止旧版本覆盖新数据，请使用 `batch` 并传入 `expected_revision`。工作流拒绝未声明的请求和操作字段，详见[字段表与失败处理](docs/december-maintenance.md#文件接口的输入和结果)。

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
