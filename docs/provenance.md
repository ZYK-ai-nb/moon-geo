# 算法来源与许可证

可选的 Node 离线包由 `scripts/build_portable.py` 在本地编译。随包保留本项目 LICENSE 和所用 SDK 中 moonbitlang/core 的 LICENSE-core、NOTICE-core。发行用的源码包不内嵌编译产物。离线包中的配送区、批量编辑和编号回归样本均为人工数据。

本工程采用根目录 Apache-2.0 LICENSE。几何与索引代码为本次工作中编写；交接工程原来只有 MoonBit 模板、许可证、账号绑定脚本和 Array 探针。本次使用 AI 辅助设计、实现和检查，维护者仍需理解算法与验证记录。

十一月新增 `testdata/natural-earth-request.json` 与 `geojson-demo.json` 使用 Natural Earth 公有领域数据中的 South Africa、Lesotho 几何。固定源提交、原文件和派生文件 SHA-256 见 `testdata/natural-earth-source.json`，许可见 https://www.naturalearthdata.com/about/terms-of-use/ 。提取时保留几何，添加整数 ID、查询点与人为更新操作。这些修改步骤为测试场景，不表示真实行政边界变化。小比例尺数据的验证结果也不表示测绘精度。

| 来源 | 本次参考范围 | 与源码的关系 |
|---|---|---|
| [Shewchuk, Adaptive Precision Floating-Point Arithmetic and Fast Robust Geometric Predicates](https://www.cs.cmu.edu/~quake/robust.html) | 浮点方向判定的误差与筛选／精确回退思路 | 不是其 C 或 robust-predicates JS 的逐行移植；精确回退独立使用 core/bigint 的二进制有理数表示 |
| [Guttman 1984, R-Trees: A Dynamic Index Structure for Spatial Searching](https://doi.org/10.1145/602259.602266) | ChooseLeaf、quadratic split、CondenseTree 设计 | 本次独立实现；删除采用收集叶条目再插入的变体 |
| Joseph O'Rourke, Computational Geometry in C | 方向、线段、射线／绕数、凸包等经典概念 | 不复制书中代码、插图或题目数据 |
| IEEE-754 二进制浮点表示 | binary64 符号位、指数、有效位解码 | 按公开格式编写；精确对象是输入的二进制值 |
| [Python fractions 标准库](https://docs.python.org/3/library/fractions.html) | Fraction.from_float 独立生成精确符号 | 仅开发工具；不把 Python 标准库源码带入工程 |
| [Shapely](https://github.com/shapely/shapely) 2.2.0 / GEOS 3.14.1 | 开发时为有限样本生成线段和多边形点定位的对照结果 | 仅用于运行生成器，不是 MoonBit 库的运行时依赖；生成器与测试样本属于本工程，未复制 Shapely 或 GEOS 源码 |
| moonbitlang/core | bigint、math、json、debug、测试 quickcheck | 由 MoonBit 工具链提供，标准库源码未打入本包，无第三方 Mooncakes 运行依赖 |

`testdata/orientation_oracle.json` 及对应生成测试由本工程的标准库生成器产生，种子 20261029，180 条数据；其来源可重跑，无下载的数据集。手算形状、随机矩形和状态机操作数据均为本次自建。

`geos_oracle_test.mbt` 的对照样本由 `scripts/generate_geos_oracle.py` 产生：固定种子的小整数坐标、503 对线段和 3 个多边形的 507 个点。通过该有限样本不代表对完整几何行为或极端浮点输入完成全面对拍。

调研中阅读了 related-work 列出的仓库 README、接口或指定源码文件，未把这些项目的源码、测试数据或图片复制进本项目。不存在“改名后作为原创”的第三方移植代码。

十二月的 `testdata/id-regression.json` 根据误删现象独立构造，`testdata/atomic-edits.json` 是自建服务区拆分示例。精确编号对照使用 Python 标准库 decimal，批量编辑对照使用固定种子的矩形与字典模型。二者只用于开发验证。MoonBit 实现使用 core/json 保留数字原文，未复制对照库源码。

## 本期新增的几何交换与空间查询

读写器按 [GEOS 的 WKT 说明](https://libgeos.org/specifications/wkt/) 和 [WKB 格式说明](https://libgeos.org/specifications/wkb/) 实现二维子集。GeoJSON 环方向与扩展成员参考 [RFC 7946](https://www.rfc-editor.org/rfc/rfc7946.html)。快照信封、`moon_geo` 结果字段、版本历史和冲突解决约定由本工程定义。SRID 只做一致性核对，未引入坐标转换代码。

`testdata/service-change.json`、路径和空间连接对照数据均为自建。Shapely 及 GEOS 只在开发检查中作为独立实现运行。`scripts/check_interchange.py` 在临时目录生成 GEOS 测试输入，`scripts/check_spatial_queries.py` 用固定种子生成服务区和路线，不向包内复制第三方程序或几何数据。代码与测试均有 AI 辅助，已知限制见各接口文档。

## 分发清单

| 文件 | 来源与用途 | 分发方式 |
|---|---|---|
| `LICENSE`、`AGENTS.md`、`scripts/rebind.py`、`scripts/rebind.sh` | 初始工程及其本地绑定脚本，最早可追溯到本仓库 `4bb2c86`。绑定脚本只供维护使用，用户无需运行 | Git 源码和模块包保留根许可证及这些文件 |
| 各目录的 `pkg.generated.mbti` | `moon info` 根据本工程声明生成的接口，随源码版本核对 | 随模块分发，不包含编译器 |
| `testdata/natural-earth-source.json`、`geojson-demo.json`、`natural-earth-request.json` | Natural Earth 公有领域几何，清单记录来源提交、文件哈希和修改内容 | 清单及两份派生请求同在 `testdata/` |
| `scripts/compare_packages.py`、`testdata/comparison/main.mbt`、`docs/validation/package-comparison.json` | 本工程编写的对照程序与观测结果。上游仓库及固定提交列在脚本的 `SOURCES` 中 | 分发调用代码和结果。下载的上游源码留在忽略的 `work/`，不随包分发 |
| `atlas/data/*.json`、`docs/atlas.png` | [Natural Earth 公有领域数据](https://www.naturalearthdata.com/about/terms-of-use/)，由 [脚本](../scripts/prepare_atlas.py) 固定源版本和三个 SHA-256，按国家代码筛选、删减属性、重编区域编号。截图来自本工程运行 | 提供原始几何的摘录、演示源文件和运行截图 |
| `atlas/`、`scripts/build_atlas.py`、`scripts/check_atlas.py` | 本工程界面、构建脚本和离线浏览器测试。生成的单文件内嵌 MoonGeo 的 LICENSE 及 MoonBit core 的 NOTICE、LICENSE | 生成物仅作为单独的演示附件。Playwright、Chromium、外部地图服务均不作为库依赖 |
| `testdata/comparison/delivery.mbt`、`testdata/benchmark/`、`scripts/check_stateful.py` | 本工程编写的调用适配、合成几何和状态模型。公开数据校验另用 Shapely 和 GEOS | 仅分发测试代码与测量数据。比较项目、开发工具和临时工作区不随模块分发 |
| `scripts/check_request_files.py`、`index_contract_test.mbt`、`measurements_wbtest.mbt` | 自建仓库搬迁、索引状态与数值边界用例 | 随模块分发，文件检查仅需 Python 标准库、Node.js 与 MoonBit |
| `.github/`、`.githooks/`、`.gitignore`、`.gitattributes` | 仓库工作流和开发配置，GitHub Actions 通过引用运行 | 仅 Git 源码，外部工具及运行缓存不随模块分发 |

从初始提交以前取得的模板和本地脚本没有逐文件上游版本记录。以上说明以交接记录、Git 历史与当前文件为依据。项目不将工具链、Shapely、GEOS 或比较库的许可证作为本工程代码的授权依据。
