%% Ai4Energy Lura.m · esml-language 对照 · L5-instance
% 主题：系统实例化（system / inst）与并联双加热器出口等流量混合计算。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建两台并联加热器及出口混合温度模型
m = Lura('ParallelHeaters', 'remote', false);
m.Param('T_in', 300.0);
m.Param('Q1', 100.0);
m.Param('Q2', 150.0);
m.Param('mc', 10.0);
m.Var('T1', 310.0);
m.Var('T2', 315.0);
m.Var('T_mix', 312.0);
m.Equations({ ...
    'T1 = T_in + Q1 / mc', ...
    'T2 = T_in + Q2 / mc', ...
    'T_mix = 0.5 * (T1 + T2)' ...
});

% 2. 本地稳态求解并核验混合出口温度（312.50 K）
sol = m.solve();
assert(abs(sol.observables.m_T_mix - 312.5) < 1e-6, '并联混合温度偏差超出容差');
fprintf('[07_L5_instance_system] T1 = %.1f K, T2 = %.1f K -> T_mix = %.2f K\n', ...
    sol.observables.m_T1, sol.observables.m_T2, sol.observables.m_T_mix);
