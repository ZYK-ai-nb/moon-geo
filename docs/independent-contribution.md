# 功能重合、独立贡献与采用范围

## 十二月对照结果

[配送区拆分实测](delivery-comparison.md)使用三条调用路径。每条路径在四次区域变动、两种边界策略与八个订单点上的 64 项结果完全一致。MoonGeoKit 加应用逻辑、rbush 配合 moon-geometry 加应用逻辑都能完成这项任务。有成熟分配流程的使用方可以保留现有组件。

MoonGeo 面向需要将外部文件直接用于反复编辑的 MoonBit 应用。一个会话使用原始十进制编号，预览归属变化，以版本为条件提交批次，导出可重新打开的快照。批内第 25 步失败时，前 24 项删除也必须撤销。[独立状态模型](stateful.md)会重查这些地址，核对版本和快照。[工作台](atlas.md)展示同一接口如何接入离线浏览器。对照没有检验其他项目的回滚能力，不能据此推断它们缺少相关功能。

## 已有能力逐项披露

| 已有项目和来源 | 与 MoonGeo 重合的能力 | 本次实际核查 |
|---|---|---|
| [MoonGeoKit 0300c9c](https://github.com/cn-xjr/moongeokit/tree/0300c9cd7600c255011ddae96c9f7d929679e18a) | 几何、动态索引、诊断、GeoJSON 导出 | 运行 256 个矩形查询及删除，均正确。单环 Polygon 加应用代码可完成所测孔洞和边界任务。 |
| [moon-geometry 2b59b8b](https://github.com/walkzzz/moon-geometry/tree/2b59b8b953ecf8764ef6009dc2f7697f2eec539a) | 几何、GeoJSON、含孔区域、空间索引和鲁棒接口 | GeoJSON 解析同一带孔 Polygon 成功，三个内外点判断正确。其他大量接口未完成对照。 |
| [rbush ed1ed14](https://github.com/tc-adventureking/moon-rbush/tree/ed1ed14457b4b1965c5666b819d49a1f1c5acabb) | 动态二维 R-tree、查询、删除 | 相同的 256 个矩形查询及删除通过。对方还提供批装载和索引快照。MoonGeo 的区域快照只保存版本和几何，载入时重建索引。 |
| [robust 0.1.0](https://mooncakes.io/docs/t-ujiie-g/robust%400.1.0) | 鲁棒二维方向谓词 | 仅文档核查，已有 orient2d。不能用 MoonGeoKit 的数值反例推断该包的行为。 |
| [MoonSTRtree 88f1d30](https://github.com/LING71671/MoonSTRtree/tree/88f1d3074533bc6ede306d55af150a0eba11a8be) | 空间索引、几何和区域相关任务 | 已定位当前来源，未执行该版本完整统一任务对照，不据十月旧版本比较宣称优胜。 |

GeoJSON、动态 R-tree、孔洞与鲁棒谓词均不作为 MoonGeo 独有能力申报。前三项的固定输入、适配代码、观察结果和限制见 [同任务实测](package-comparison.md)。

## 十二月维护增量

本月修复 JSON 非整数编号误删，增加受版本约束的一组区域修改。应用可在同一内存索引上把删除旧区和插入两个新区一起提交，任一失败仍能查询原区域。[维护说明](december-maintenance.md)给出可执行输入、失败语义和复杂度。

最近邻、路径裁剪、空间连接、WKT 和 WKB 都有成熟实现。这里的采用场景是同一批区域修改会同时影响订单归属和路线覆盖，业务方需要在提交前看到变化，并在重载后复查结果。[配送区拆分示例](service-changes.md)把这一要求落到可复现的输入。旧区拆成两区后，共享边订单按优先级只分配一次，内院订单保留为未匹配，路线也必须扣除内院。可通过 `python scripts/check_service_change.py` 验证预览、提交、分配、快照往返和过期写入。上述同任务对照未覆盖这条完整流程，无法据此排除其他组合实现。

2026-12-11 复核 [MoonGeoKit](https://github.com/cn-xjr/moongeokit/tree/0300c9cd7600c255011ddae96c9f7d929679e18a)、[rbush](https://github.com/tc-adventureking/moon-rbush/blob/46709828c09d67e129ed19a88fdf5cae156c9d10/pkg.generated.mbti)、[moon-geometry](https://github.com/walkzzz/moon-geometry/blob/2b59b8b953ecf8764ef6009dc2f7697f2eec539a/pkg.generated.mbti) 和 [MoonSTRtree](https://github.com/LING71671/MoonSTRtree/tree/d6846408c09244c23da43078389fb29cc72018c9) 的已提交接口，检索 `apply_batch`、`expected_revision`、`rollback`、`snapshot` 等名称。rbush 已有批量加载和快照恢复，moon-geometry 已有点数组的批量变换。这里比较的是带版本条件的区域增删替换与失败后的点归属。接口名称检索不能排除其他等效方案，也没有据此推断独占性或速度优势。下表所述实测仍限十一月固定版本。

## 十一月实际新增

十月发布的 0.1.1 已有几何核心和动态 R-tree，不重复计为十一月新增。十一月新增内容是可复用的数据调用链及其状态契约。

1. `geojson.parse_feature_collection`、`build_index` 校验集合、ID 和拓扑，重算 bbox。整个集合通过后才建立新索引。
2. `workflow.run` 维护几何、区域目录和索引的一致性。单次修改先校验，失败时该次修改前的结果与 revision 保持不变。
3. 新增 `workflow` 输出统一返回 hits、逐候选三态 decisions 和版本，复用十月已有的边界诊断能力。边界开关只改变命中，边界环和边编号仍可核查，成功修改才改变版本。
4. Node 仅提供文件入口。MoonBit 完成解析、几何、索引与修改，公开数据、错误操作后的继续查询和 Shapely 独立对照验证整条入口。

这里的新增是外部数据入口和公开调用链对已有核心的复用，不能把已有的精确方向判定、含孔 Polygon、R-tree 或 revision 算法重新计为十一月发明。完整的状态语义、示例和复现入口见 [申报补充材料](submission-evidence.md)。

## 采用理由和限制

需要把局部区域文件接入 MoonBit、严格区分边界归属并频繁修改区域的应用，可以直接使用这套调用链。调用方因此获得统一的输入校验、修改顺序、边界策略和失败后状态契约。只需要索引、容差几何或更广泛算法的应用，可继续使用上述组件。

本次实测说明其他方案也能完成共同任务。采用理由应由上述具体契约与集成需求支撑，不能仅以接口封装或文件入口判定生态差异充分。[性能测量](benchmarks.md)只比较本库索引与扫描。工作台使用公开地理数据和模拟调整，尚无客户部署证据。

十一月报名初审通过，正式验收未通过。十二月沿用原仓库与提交历史，十月和十一月的成果不重复计入本期。

复现命令为 `python scripts/compare_packages.py` 和 `python scripts/check_geojson_workflow.py`。前者需网络和当前 MoonBit 工具链，后者需开发依赖 Shapely。运行库仅依赖 MoonBit 标准库。数据来源、算法依据、AI 参与和许可见 [provenance](provenance.md)，对照项目源码未复制到产品实现中。
