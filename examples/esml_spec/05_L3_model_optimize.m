%% Ai4Energy Lura.m · esml-language 对照 · L3-model
% 主题：完整模型块封装（参数、缩减空间优化决策/状态变量、功率平衡等式与二次经济调度精确 KKT 最优解）。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 构建两机组二次成本经济调度模型（总负荷 100 MW；解析 KKT 最优解：P1* = 65 MW, P2* = 35 MW, obj* = 83.25）
m = Lura('TwoUnitDispatch', 'remote', false);
m.Param('load', 100.0);
m.Var('P1', 50.0, 'lb', 10.0, 'ub', 80.0);
m.Var('P2', 50.0, 'lb', 10.0, 'ub', 80.0);
m.Equation('P1 + P2 = load');
m.Minimize('0.01 * P1^2 + 0.2 * P1 + 0.02 * P2^2 + 0.1 * P2');

% 2. 求解经济调度并严格核验功率平衡与精确 KKT 最优解（杜绝初值附近伪收敛）
sol = m.solve();
assert(isfield(sol, 'ok') && sol.ok, 'L3-model 经济调度求解失败');
assert(abs(sol.values.P1 + sol.values.P2 - 100.0) < 1e-3, '功率平衡偏差超出容差');
assert(abs(sol.values.P1 - 65.0) < 1e-2, 'P1 未收敛至解析 KKT 最优解 65.0 MW');
assert(abs(sol.values.P2 - 35.0) < 1e-2, 'P2 未收敛至解析 KKT 最优解 35.0 MW');
assert(abs(sol.objective - 83.25) < 1e-2, '经济调度目标值未收敛至精确最优 83.25');
fprintf('[05_L3_model_optimize] P1 = %.2f MW, P2 = %.2f MW, cost = %.4f\n', ...
    sol.values.P1, sol.values.P2, sol.objective);
