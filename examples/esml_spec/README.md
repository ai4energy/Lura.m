# `esml-language` 语法全层对照示例（MATLAB `Lura.m` ↔ Python `pylura` ↔ Julia `Lura.jl` ↔ TypeScript `Lura.ts`）

本目录与 `esml-language` 官方 13 层语法规范（`D-skeleton` → `L0`–`L9` → `T-tasks` → `X-use`）一一对应，确保 **ESML v3.0.1 原生语法 ↔ `Lura.m` ↔ `pylura` ↔ `Lura.jl` ↔ `Lura.ts`** 全链路语义与数值结果严格一致。

## 运行前准备

```matlab
% 首次使用若本地未缓存社区运行库，可一键下载并校验至 ~/.cache/esml/
Lura.install_runtime();

% 运行任意单层示例，例如：
run('examples/esml_spec/01_D_skeleton.m');

% 运行标准组件库检索与双后端求解示例：
run('examples/ex10_library_load.m');
```

## 13 层语法对照索引

| `esml-language` 层级 | MATLAB 示例文件 | 核心主题 |
|---|---|---|
| `D-skeleton` | [`01_D_skeleton.m`](./01_D_skeleton.m) | D-skeleton · ESML v3.0.1 文档骨架与双态 XML 命名空间（`https://www.ai4energy.cn/esml/v3`） |
| `L0-type-unit` | [`02_L0_type_unit.m`](./02_L0_type_unit.m) | L0-type-unit · 物理量纲自动推导（MPa/kPa 换算与带量纲边界约束校验） |
| `L1-expr-equation` | [`03_L1_expr_equation.m`](./03_L1_expr_equation.m) | L1-expr-equation · 非线性代数方程与连续一阶微分方程 `der(y)` |
| `L2-discrete` | [`04_L2_discrete_bounds.m`](./04_L2_discrete_bounds.m) | L2-discrete · 变量上下界与不等式约束优化 |
| `L3-model` | [`05_L3_model_optimize.m`](./05_L3_model_optimize.m) | L3-model · 完整模型块（参数/决策变量/等式约束/二次目标函数） |
| `L4-port` | [`06_L4_port_component.m`](./06_L4_port_component.m) | L4-port · 物理端口组件块封装、语法预检 `check_esml` 与独立运行校验 |
| `L5-instance` | [`07_L5_instance_system.m`](./07_L5_instance_system.m) | L5-instance · 系统实例化（`system` / `inst`）多设备并联混合计算 |
| `L6-connect` | [`08_L6_connect_flowsheet.m`](./08_L6_connect_flowsheet.m) | L6-connect · 朗肯蒸汽循环 4 状态点串联能量平衡 |
| `L7-partition` | [`09_L7_partition_multi_unit.m`](./09_L7_partition_multi_unit.m) | L7-partition · 双级串联换热分区耦合 |
| `L8-function` | [`10_L8_function_props.m`](./10_L8_function_props.m) | L8-function · 内置 6 工质热物性 `props`/`props_tx` 查表与符号温度反算 |
| `L9-method-schedule` | [`11_L9_method_schedule.m`](./11_L9_method_schedule.m) | L9-method-schedule · 求解前 `m.check()` 预检、约束求解与结果核验 |
| `T-tasks` | [`12_T_tasks_multi.m`](./12_T_tasks_multi.m) | T-tasks · 单物理模型显式挂载多任务（`m.Task` / `m.solve(taskName)`） |
| `X-use` | [`13_X_use_roundtrip.m`](./13_X_use_roundtrip.m) | X-use · 双向文档复用（`to_xml` → 直接运行 XML / `fmt_esml` → `run_esml` 闭环） |

## 许可边界说明

本目录示例代码与 `Lura.m` 源代码遵循根目录 [Apache-2.0](../../LICENSE) 开源协议；底层预编译社区求解运行库（`libesml-3.0.1-20270102-linux-x86_64.so` / `esml-3.0.1-20270102-windows-x86_64.dll`）遵循专有社区运行库许可（见 [RUNTIME_LICENSE.md](../../RUNTIME_LICENSE.md)）。
- 维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
