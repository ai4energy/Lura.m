%% Ai4Energy Lura.m · esml-language 对照 · L2-discrete
% 主题：决策变量上下界（lb/ub）与线性不等式约束优化求解。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 声明带上下界的决策变量、不等式约束与二次最小化目标
m = Lura('BoundsConDemo', 'remote', false);
m.Var('x', 2.0, 'lb', 1.0, 'ub', 5.0);
m.Var('y', 2.0, 'lb', 0.0, 'ub', 5.0);
m.Equation('x + y >= 4.0');
m.Minimize('x^2 + 2.0 * y^2');

% 2. 执行优化求解并核验有效约束边界
sol = m.solve();
assert(isfield(sol, 'ok') && sol.ok, 'L2-discrete 优化求解失败');
assert(abs(sol.observables.m_x + sol.observables.m_y - 4.0) < 1e-3, '不等式约束边界偏差超出容差');
fprintf('[04_L2_discrete_bounds] x = %.4f, y = %.4f, obj = %.4f\n', ...
    sol.observables.m_x, sol.observables.m_y, sol.objective);
