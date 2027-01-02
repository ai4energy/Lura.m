# Lura.m · ESML v3.0.1 跨运行时 M 语言建模接口（MATLAB / MWORKS.Syslab / GNU Octave 11+）

> **零工具箱依赖的跨运行时 M 语言建模接口**：将 **ESML v3.0.1** 语言标准（`https://www.ai4energy.cn/esml/v3/`）与纯 Rust 求解内核直接引入 **MATLAB**、**MWORKS.Syslab（TyMLang）** 与 **GNU Octave 11+** 工程工作流，与 Python `pylura`、Julia `Lura.jl`、TypeScript `Lura.ts` 保持语义、单位、错误码与数值结果严格一致。

## 三运行时支持与薄 FFI 适配层（`ESML_BACKEND`）

上层建模 API（`Lura` / `Param` / `Var` / `Equation` / `Minimize` / `set_tspan` / `check` / `solve` / `to_xml` / `props` / `library_*`）在三个运行时中保持完全一致，底层通过薄 FFI 适配层 `Lura.abi_json(op, ...)` 自动择优对接同一预编译社区运行库：

| `ESML_BACKEND` 值 | 目标运行时 | 底层调用通道 | 额外依赖 | 自动探测顺序 |
| :--- | :--- | :--- | :--- | :--- |
| `matlab` | MATLAB | 原生 `loadlibrary` / `calllib`（配 [`include/esml_public.h`](./include/esml_public.h)） | MATLAB C 编译器（无编译器时可切换 `python`） | 第 1 优先 |
| `syslab` | MWORKS.Syslab（TyMLang） | `jeval` / `jcall` 调用零依赖 Julia 桥 [`bridges/EsmlBridge.jl`](./bridges/EsmlBridge.jl) | 仅 Julia 标准库 `Libdl` / `SHA` / `Downloads` | 第 2 优先 |
| `python` | GNU Octave 11+ 及通用兜底 | `system()` + 临时 UTF-8 JSON 文件调用 [`bridges/esml_bridge.py`](./bridges/esml_bridge.py) | 仅 Python 3 标准库 `ctypes`（零第三方包） | 第 3 优先（兜底） |

- **默认自动探测**：留空或设置 `ESML_BACKEND=auto` 时，按 **`matlab` → `syslab` → `python`** 顺序自动选择；调用 `Lura.resolve_backend()` 可查看当前激活后端。
- **手动强制指定**：
  ```matlab
  % 例如：在未配置 C 编译器的 MATLAB 中强制使用零依赖 Python 桥
  setenv('ESML_BACKEND', 'python');
  disp(Lura.resolve_backend());  % 'python'

  % 或在 MWORKS.Syslab 中显式锁定 Julia 桥
  setenv('ESML_BACKEND', 'syslab');
  ```
- **零 Java 硬依赖与跨运行时（MATLAB R2026b / MWORKS.Syslab 2026a / GNU Octave 11+）便携封装**：
  - **MATLAB 零编译器推荐路径（`python` 桥 / `auto` 自动回退）**：在未安装 C 编译器或无 Java 的 MATLAB（已实测 MATLAB R2026b）下，推荐直接走系统 Python 3 桥（`bridges/esml_bridge.py`，零 MinGW/C 编译器依赖）：`ESML_BACKEND=auto` 会自动捕获 `loadlibrary` 失败并发出一次性中文提示后无缝回退至 `python` 桥，亦可显式设置 `ESML_BACKEND=python` 与 `ESML_PYTHON` 指定 Python 解释器路径（每次 ABI 调用拉起一次轻量 Python 进程；如需极限高频原生加速，可另行选装 MinGW-w64 启用 `loadlibrary`）。
  - `Lura.sha256_file` 已移除对 `java.security.MessageDigest` 的强依赖，按序五级回退：`hash('sha256', ...)`（GNU Octave 原生）→ `java.security.MessageDigest`（仅当 MATLAB JVM 可用）→ `EsmlBridge.sha256_file`（Syslab）→ `bridges/esml_bridge.py`（Python 标准库）→ `certutil` / `sha256sum` 系统命令。
  - `Lura.runtime_cache_dir` 与 `Lura.library_default_cache_base` 已移除 `java.lang.System.getProperty('user.home')`，按序回退 `ESML_CACHE_DIR` → `USERPROFILE` / `HOME` → `tempdir()`。
  - 内置 `contains`、`splitlines`、四级下载通道 `Lura.download_file`（`websave` → `urlwrite` → `EsmlBridge.download_file_bytes`（Syslab）→ `curl -L -o`）、纯 M 递归 JSON 编码回退 `Lura.to_json`（兼容无 `jsonencode` 的 Syslab 2026a）、零 `containers.Map` 实现、`Lura.is_mac()` 平台守卫、Base64 编码与字段名清洗，全面兼容 MATLAB、MWORKS.Syslab 2026a 与 GNU Octave 11+。
- **MWORKS.Syslab 2026a（TyMLang）实测 CLI 用法**：
  - 需先在 Syslab 桌面端激活许可证，并将同元内置 Julia 目录 `%PUBLIC%\TongYuan\julia-1.9.3\bin` 加入 `PATH`，同时显式设置 `SYSLAB_VERSION=26.1.2`（避免 `version()` 读取环境变量报错）。
  - 在仓库根目录通过 `mlang.bat` 直接运行兼容性探针或建模示例（本地模式 `remote=false` 全功能可用，含 `Lura.install_runtime()` / `Lura.library_fetch()` / `Lura.props` / `solve()` / `to_xml()`）：
    ```bat
    :: Windows CMD（仓库根目录执行）
    set SYSLAB_VERSION=26.1.2
    set PATH=%PUBLIC%\TongYuan\julia-1.9.3\bin;%PATH%
    "C:\Program Files\MWORKS\Syslab 2026a\Tools\TyMLangDist\mlang.bat" "mworks_probe"
    "C:\Program Files\MWORKS\Syslab 2026a\Tools\TyMLangDist\mlang.bat" "run('examples/ex01_steady_heat_balance.m')"
    ```
    ```powershell
    # Windows PowerShell（仓库根目录执行）
    $env:SYSLAB_VERSION = "26.1.2"
    $env:PATH = "$env:PUBLIC\TongYuan\julia-1.9.3\bin;$env:PATH"
    & "C:\Program Files\MWORKS\Syslab 2026a\Tools\TyMLangDist\mlang.bat" "mworks_probe"
    ```
  - **远端模式边界说明**：MWORKS.Syslab 2026a 当前尚未内置 `webread` / `webwrite` / `weboptions`；调用 `remote=true` 时 `Lura.m` 将给出清晰中文诊断提示，建议在 2026a 使用完整本地模式，或升级至 Syslab 2026b+ / MATLAB / GNU Octave 11+ 使用远端模式。
- **跨运行时兼容性探针**：可在 MATLAB / MWORKS.Syslab / GNU Octave 中直接运行 [`tests/probe/mworks_probe.m`](./tests/probe/mworks_probe.m) 逐项输出 `[PASS]`/`[FAIL]` 能力体检报告；在 Julia 环境中可运行 [`tests/probe/bridge_test.jl`](./tests/probe/bridge_test.jl) 实测 `bridges/EsmlBridge.jl`。

## 双模架构与分发边界
- **本地社区版（`remote=false`）**：经薄 FFI 适配层 `Lura.abi_json` 调用预编译社区运行库（Linux 默认 `libesml-3.0.1-20270102-linux-x86_64.so`，Windows 默认 `esml-3.0.1-20270102-windows-x86_64.dll`，附标准 C 头文件 [`include/esml_public.h`](./include/esml_public.h)；macOS 请使用远端模式），毫秒级离线运行。
  - **预编译运行库不包含在 Git 源代码仓库中**（详见 [`RUNTIME_LICENSE.md`](./RUNTIME_LICENSE.md) 与 [`deps/README.md`](./deps/README.md)），首次使用执行 `Lura.install_runtime()` 自动从官方分发地址 `https://www.ai4energy.cn/esml/v3/runtime/`（备用 GitHub Release）拉取并执行强制 SHA-256 校验（失败抛出 `[LURA-LIB-004]`）。
  - 标准组件库通过 `Lura.library_fetch('3.0.1')` 从官方分发地址 `https://www.ai4energy.cn/esml/v3/libraries/` 下载并校验。
- **远端旗舰版（`remote=true`）**：通过原生 `webwrite` / `webread` 对接远端 **`ESML_SERVER_URL`**（标准 REST `/v1/jobs` 协议，统一双发 `Authorization: Bearer` 与 `X-Ai4E-Key`；严格仅识别 `ESML_SERVER_URL`，不读取已废弃旧环境变量，且**绝不参与任何运行库或标准库下载**），代码一行不改即可调用集群全规模算力。

## 官方环境变量清单（四大 SDK 统一）

| 环境变量 | 用途与边界 |
| :--- | :--- |
| `ESML_SERVER_URL` | 远端 `/v1/jobs` 求解服务基地址（**仅用于远端求解，绝不用于下载运行库或标准库**） |
| `ESML_API_KEY` | 远端求解服务访问令牌 |
| `ESML_BACKEND` | 本地 FFI 适配后端选择：`matlab` / `syslab` / `python`（留空或 `auto` 时按 `matlab → syslab → python` 自动探测） |
| `ESML_PYTHON` | 可选：使用 `ESML_BACKEND=python` 时显式指定 Python 3 解释器路径 |
| `ESML_PUBLIC_LIB` | 手动指定本地社区求解运行库绝对路径（离线/内网覆盖，兼容 `ESML_LIB`） |
| `ESML_PUBLIC_SHA256` | 自定义本地运行库期望 SHA-256 校验和（默认使用官方内置平台钉死指纹） |
| `ESML_CACHE_DIR` | 运行库与标准库本地缓存根目录（默认按 `USERPROFILE`/`HOME` 解析至 `~/.cache/esml`，缺失时回退 `tempdir()`） |
| `ESML_LIBRARY_PATH` | 本地标准组件库根目录（含 `catalog.json`；支持多路径分隔符） |

## 跨语言使用要点（与 `pylura` / `Lura.jl` / `Lura.ts` 对齐）
- **声明参数顺序**：`Lura.m` 与 `Lura.ts` 采用 `(name, value)` 顺序（如 `m.Param('P_in', 1.2, 'MPa')`、`m.Var('P_out', 1.0, 'unit', 'MPa', 'lb', 0.0)`，也支持 `m.Var('P_out', 1.0, 'MPa')` 简写），与 Python `pylura` 的 `(value, name=...)` 不同，跨语言迁移时请注意区分。
- **统一清洗结果结构**：`m.solve()`、`Lura.run_local()`、`Lura.run_remote()` 与 `Lura.library_run()` 统一返回 `sol.backend`、清洗后的 `sol.values`（如 `sol.values.P_out`，免手动解析带单位字段名）以及动态轨迹顶层字段 `sol.time` 与 `sol.series`（如 `sol.series.y`），同时完整保留原始 `sol.observables`。
- **缩减空间优化**：优化模式自动执行结构化二部图最大匹配（将等式约束匹配至状态变量并严格施加状态变量上下界约束），与 `Lura.jl` 一致直达精确 KKT 最优解；亦支持显式 `'decision', true/false` 标注。
- **物性安全护栏与双模调用**：`Lura.props` 同时支持位置参 `Lura.props('h', 'water', T, p)` 与跨语言一致的名值对 `Lura.props('h', 'water', 'T', T, 'p', p)` / `Lura.props('h', 'water', 'T', T, 'x', x)`，内置 6 工质三相点/临界点物理域护栏，并提供 `Lura.props_expr(...)` 辅助生成方程物性调用串。
- **只读版本常量**：可通过 `Lura.Version`、`Lura.EsmlSpecVersion`、`Lura.RuntimeVersion`、`Lura.RuntimeDate`、`Lura.EsmlXmlNamespace` 程序化读取版本与命名空间元数据。

## 快速上手

```matlab
% 首次使用一键拉取并校验 ESML v3.0.1 社区运行库（官方地址优先，自动回退 GitHub Release）
Lura.install_runtime();

% 查看当前激活后端、SDK 与运行库版本、ABI 及 6 种内置参考工质
fprintf('Lura.m %s | 后端=%s | ABI v%d | 内核 %s | 工质：%s\n', ...
    Lura.Version, Lura.resolve_backend(), Lura.abi_version(), ...
    Lura.engine_version(), strjoin(Lura.allowed_fluids(), ', '));

% 声明稳态模型、预检、求解与 XML 导出
m = Lura('HeaterBalance', 'remote', false);
m.Param('T_in', 300.0);
m.Param('dT', 25.0);
m.Var('T_out', 300.0);
m.Equation('T_out = T_in + dT');

info = m.summary(); % 自由度与社区版规模摘要
chk = m.check();    % 语法、类型、量纲与规模预检
sol = m.solve();    % 本地稳态求解（sol.values.T_out == 325.0）
xml = m.to_xml();   % 导出标准 ESML v3.0.1 XML (xmlns="https://www.ai4energy.cn/esml/v3")

% 瞬态仿真：支持显式时间尺度（s / ms / min / h / d）与顶层轨迹 sol.time / sol.series
mOde = Lura('DecayODE');
mOde.set_tspan(0.0, 4.0, 'h');
mOde.Param('tau', 2.0, 'h');
mOde.Var('y', 1.0);
mOde.Equation('der(y) = -y / tau');
odeSol = mOde.solve();  % odeSol.time、odeSol.series.y、odeSol.values.y

% 直接查内置 6 工质热物性（单相 TP 与两相饱和 TX，支持名值对与三相点护栏）
h_tp = Lura.props('h', 'water', 373.15, 101325.0);
h_tx = Lura.props('h', 'water', 'T', 373.15, 'x', 0.5);
expr = Lura.props_expr('enthalpy', 'water', 'T', 'T_sol', 'p', 'p');

% 直接预检与运行手写或 ESML Studio 导出的 .esml / .esml.xml 文件
rep = Lura.check_esml('rankine.esml.xml');
res = Lura.run_esml('rankine.esml.xml');

% 检索、加载、校验并自动双后端求解 Ai4Energy 标准组件库（见 examples/ex10_library_load.m）
Lura.library_fetch('3.0.1');
hits = Lura.library_search('冷水机组', 'discipline', 'hvac', 'tier', 'community');
comp = Lura.library_load('06-buildings-hvac/hvac/electric-eir:ElectricEirChiller');
Lura.library_check(comp);
libSol = Lura.library_run(comp, 'verify_steady', 'auto');
```

## 13 层 ESML v3.0.1 语法对照示例与标准库示例

- [`examples/esml_spec/`](./examples/esml_spec/README.md)：完整覆盖 `esml-language` 规范的 13 个层级（`01_D_skeleton.m` 至 `13_X_use_roundtrip.m`），与 Python `pylura`、Julia `Lura.jl`、TypeScript `Lura.ts` 逐层一一对应。
- [`examples/ex01_steady_heat_balance.m`](./examples/ex01_steady_heat_balance.m)：稳态热平衡预检、求解与 XML 导出。
- [`examples/ex02_six_fluid_props.m`](./examples/ex02_six_fluid_props.m)：内置 6 工质单相/两相热物性查询与绘图。
- [`examples/ex03_remote_esml_server.m`](./examples/ex03_remote_esml_server.m)：一行切换 `remote=true` 直连远端 `ESML_SERVER_URL`。
- [`examples/ex10_library_load.m`](./examples/ex10_library_load.m)：标准组件库检索、加载、SHA-256 校验、三态导出与双后端自动求解。

## 静态完整性、跨平台运行库与桥接自动核验

在 Linux / Windows 均可直接运行跨平台核验脚本（按 `sys.platform` 自动选择 `.so` 或 `.dll`，自动检索 `deps/` 与 `~/.cache/esml/`）：

```bash
# 全量 9 项核验（含静态语法、C-ABI 对齐、57 单位、13 层实跑、Python/Julia 双桥实测与品牌/禁词门禁）
python3 tests/verify_luram_static_and_api.py

# 单独验证零依赖 Python C-ABI 桥（GNU Octave 后端）
python3 bridges/esml_bridge.py --self-test

# 单独验证零依赖 Julia C-ABI 桥（MWORKS.Syslab 后端）
julia tests/probe/bridge_test.jl
```

## 开源许可与维护
- 本仓库源代码采用 **Apache-2.0** 协议开源（见 [LICENSE](./LICENSE) 与 [NOTICE](./NOTICE)）。
- 本地预编译求解运行库（`libesml-3.0.1-20270102-linux-x86_64.so` / `esml-3.0.1-20270102-windows-x86_64.dll`）**不包含在 Git 源代码仓库中**，亦不适用 Apache-2.0 协议，随官方 Release 单独分发并遵循社区运行库许可（见 [RUNTIME_LICENSE.md](./RUNTIME_LICENSE.md)）。
- 维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
