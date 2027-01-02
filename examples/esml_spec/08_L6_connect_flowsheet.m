%% Ai4Energy Lura.m · esml-language 对照 · L6-connect
% 主题：朗肯蒸汽动力循环 4 状态点串联能量平衡与净出力计算。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建给水泵-锅炉-汽轮机 4 状态点朗肯循环串联平衡模型
m = Lura('RankineConnect', 'remote', false);
m.Param('m_dot', 2.0);
m.Param('h1', 125.7e3);
m.Param('w_pump', 1.125e3);
m.Param('h3', 3106.0e3);
m.Param('dh_iso', 400.0e3);
m.Param('eta_t', 0.85);
m.Var('h2', 127.0e3);
m.Var('h4', 2766.0e3);
m.Var('W_net', 600.0e3);
m.Equations({ ...
    'h2 = h1 + w_pump', ...
    'h4 = h3 - eta_t * dh_iso', ...
    'W_net = m_dot * ((h3 - h4) - w_pump)' ...
});

% 2. 求解并核验朗肯循环净输出功（677.75 kW）
sol = m.solve();
assert(abs(sol.observables.m_W_net - 677.75e3) < 1e2, '朗肯循环净出力偏差超出容差');
fprintf('[08_L6_connect_flowsheet] Rankine W_net = %.2f kW\n', sol.observables.m_W_net / 1e3);
