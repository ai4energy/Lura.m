%% Ai4Energy Lura.m · esml-language 对照 · D-skeleton
% 主题：ESML v3.0.1 最小完整文档骨架、ESML-T 生成与规范 XML 双态互转。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建最小稳态加热平衡骨架模型
m = Lura('SkeletonDemo', 'remote', false);
m.Param('T_in', 300.0);
m.Param('dT', 25.0);
m.Var('T_out', 300.0);
m.Equation('T_out = T_in + dT');

% 2. 校验 ESML-T 文档头并执行本地稳态求解
esmlSrc = m.to_esml();
assert(~isempty(strfind(esmlSrc, 'esml SkeletonDemo version "3.0.1"')), 'ESML 文档头版本与预期不符');
sol = m.solve();
assert(isfield(sol, 'ok') && sol.ok, 'D-skeleton 本地求解失败');
assert(abs(sol.observables.m_T_out - 325.0) < 1e-6, 'T_out 数值结果超出容差');

% 3. 导出规范 XML 并核验官方命名空间
xml = m.to_xml();
assert(~isempty(strfind(xml, 'xmlns="https://www.ai4energy.cn/esml/v3"')), 'XML 缺少官方命名空间');
fprintf('[01_D_skeleton] T_out = %.2f K | xmlns OK\n', sol.observables.m_T_out);
