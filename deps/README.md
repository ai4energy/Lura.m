# 社区求解运行库放置说明（不包含在 Git 源码仓库中）

依据根目录 [`RUNTIME_LICENSE.md`](../RUNTIME_LICENSE.md) 的法律边界声明，预编译社区求解运行库采用**专有免费许可**，不适用 Apache-2.0 协议，因此**严禁提交到本 Git 源代码仓库中**（仓库根目录 `.gitignore` 已强制忽略 `*.so` / `*.dll` / `*.dylib`）。

## 获取与校验方式

在 MATLAB 中执行以下命令即可自动从官方分发地址下载并执行 SHA-256 完整性校验：

```matlab
% 自动下载至 ~/.cache/esml/（或 ESML_CACHE_DIR）并核验 SHA-256
Lura.install_runtime();
```

- **Linux x86_64 官方文件名**：`libesml-3.0.1-20270102-linux-x86_64.so`
- **Windows x86_64 官方文件名**：`esml-3.0.1-20270102-windows-x86_64.dll`
- **官方分发基地址**：`https://www.ai4energy.cn/esml/v3/runtime/`（备用镜像：GitHub Release `v3.0.1-runtime`）
- **离线指定路径**：可将已校验的运行库放置在本目录 `deps/`（已被 `.gitignore` 忽略）或 `~/.cache/esml/`，或设置环境变量 `ESML_PUBLIC_LIB` 指向其绝对路径。
- **重要边界**：环境变量 `ESML_SERVER_URL` **仅用于远端 `/v1/jobs` 求解**，绝不参与运行库或标准组件库下载。

维护团队：Ai4Energy · 数智能源研究组（西安交通大学 绿色氢电全国重点实验室 / 新能源科学技术与工程学院）
