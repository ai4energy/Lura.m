%% Ai4Energy Lura.m · esml-language 对照 · L7-partition
% 主题：双级串联换热分区顺序耦合计算。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建一级与二级串联换热分区温升耦合模型
m = Lura('TwoStagePartition', 'remote', false);
m.Param('T0', 300.0);
m.Param('dT1', 40.0);
m.Param('dT2', 35.0);
m.Var('T1', 320.0);
m.Var('T2', 360.0);
m.Equations({ ...
    'T1 = T0 + dT1', ...
    'T2 = T1 + dT2' ...
});

% 2. 求解并核验两级出口温度（340.0 K -> 375.0 K）
sol = m.solve();
assert(abs(sol.observables.m_T2 - 375.0) < 1e-6, '二级出口温度偏差超出容差');
fprintf('[09_L7_partition_multi_unit] Stage1 = %.1f K -> Stage2 = %.1f K\n', ...
    sol.observables.m_T1, sol.observables.m_T2);
