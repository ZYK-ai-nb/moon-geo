# 配送区拆分后，三条调用路径如何分配同一批订单

2026 年 12 月 12 日在 JS 后端实测。使用本仓库源码与三个固定提交 [MoonGeoKit 0300c9c](https://github.com/cn-xjr/moongeokit/tree/0300c9cd7600c255011ddae96c9f7d929679e18a)、[rbush ed1ed14](https://github.com/tc-adventureking/moon-rbush/tree/ed1ed14457b4b1965c5666b819d49a1f1c5acabb)、[moon-geometry 2b59b8b](https://github.com/walkzzz/moon-geometry/tree/2b59b8b953ecf8764ef6009dc2f7697f2eec539a)。

**三条路径的逐点命中与分配结果一致。** 对照覆盖 4 次区域变动、2 种边界策略和 8 个点，每条路径核对 64 组判定。这个小样例用于判断应用需承担哪些工作，不能推算整体性能或其他版本的行为。

## 哪些订单会改变归属

沿用[配送示例](../testdata/service-change.json)的四笔模拟订单。点 `(1,3)`、`(2.5,3)`、`(4,3)`、`(6,3)` 的权重分别为 4、5、3、8。另设四个权重为零的点，分别落在院落边、外边、分割线顶端和区外。零权重点也逐个检查，避免汇总数字掩盖漏报。

7 区覆盖 `[0,8] × [0,6]`，扣除院落 `[2,3] × [2,4]`。沿 `x=4` 拆成左右两区后，再临时加入覆盖 `[3.5,7] × [2,5]` 的 13 区，最后撤销 13 区并调换共享边优先级。每笔订单只分配给命中列表中优先级最高的区域。

| 操作 | 优先顺序 | 计入边界时的权重 | 排除边界时的权重 |
|---|---|---|---|
| 建立原区 | 7 | 7 区 15，未分配 5 | 同左 |
| 删除 7 区，插入 11 和 12 | 12、11 | 11 区 4，12 区 11，未分配 5 | 11 区 4，12 区 8，未分配 8 |
| 加入临时区 | 13、12、11 | 11 区 4，12 区 0，13 区 11，未分配 5 | 同左 |
| 删除临时区并调换优先级 | 11、12 | 11 区 7，12 区 8，未分配 5 | 11 区 4，12 区 8，未分配 8 |

权重 3 的订单落在拆分后的共享边。排除边界时它暂时无人接单，加入 13 区后它位于该区内部，因而两种边界策略都把它交给 13 区。院落内权重 5 的订单始终未分配。

## 复用已有库时，调用方还做了什么

| 调用路径 | 本次使用的接口 | 调用方承担的工作 |
|---|---|---|
| MoonGeo | `RegionIndex.apply_batch`、`spatialjoin.allocate` | 提供预期版本、几何、策略及权重，读取逐点命中和汇总 |
| MoonGeoKit | `GridSpatialIndex`、`point_on_segment`、`Polygon.contains_point` | 设定网格范围，维护编号与环的映射，组合外环和孔洞判定 |
| rbush 与 moon-geometry | `RBush.search`、`robust_point_on_segment`、`polygon_with_holes_contains` | 用包围盒筛选候选，维护区域映射，逐边识别边界后调用含孔多边形判定 |

后两条路径逐项移除、插入。对照程序先比较它们的候选及几何命中，再对一致的命中列表应用共享的优先级与计重逻辑，和 MoonGeo 返回的分配与汇总逐项比较。Python 另按手算表核对全部命中、接单者、权重和未分配量。已有索引和分配规则的应用可沿用原组件。希望直接读取同一版本下的分配明细与汇总时，可以选用 MoonGeo。

这里仅测成功更新后的结果。未比较其他库的失败回滚、并发写入、文件解析或近共线精度，也未穷举可选接口。MoonGeo 的非法编号与回滚另见[维护说明](december-maintenance.md)。

## 重放

安装 MoonBit、Node.js 和 Python 3.10+，从 Git 仓库根目录运行 `python scripts/compare_packages.py`。该命令下载固定版公开快照，核对相对路径和文件内容的 SHA-256 摘要后，在独立工作区运行[适配代码](../testdata/comparison/delivery.mbt)和[手算断言](../scripts/compare_packages.py)。[原有 256 个中心点对照](package-comparison.md)仍会执行。

[本次完整逐点结果](validation/delivery.json)保留固定提交、源码摘要与观察值，省略本机路径。重新运行的结果写入 `work/validation/package-comparison.json`。其中 `observed.delivery` 按变动顺序记录，每组先计入边界、再排除边界。使用上次结果中的 `workspace` 路径作为参数 `--snapshots PATH` 可以离线重跑。已在 MoonBit 1.0.0-rc2 和 0.10.21 实测通过。
