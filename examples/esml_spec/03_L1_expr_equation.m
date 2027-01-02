%% Ai4Energy Lura.m · esml-language 对照 · L1-expr-equation
% 主题：非线性代数方程求解、set_tspan 显式时间尺度声明与连续一阶微分方程 der(y) 动态轨迹提取。

addpath(fileparts(fileparts(fileparts(mfilename('fullpath')))));

% 1. 非线性代数方程：x^2 + x = 6（在 x >= 0 域内正解 x = 2）
m1 = Lura('NonlinearEq', 'remote', false);
m1.Var('x', 1.5, 'lb', 0.0);
m1.Equation('x^2 + x = 6.0');
sol1 = m1.solve();
assert(abs(sol1.values.x - 2.0) < 1e-5, '非线性方程求解偏差超出容差');

% 2. 连续一阶微分方程：der(y) = -y / tau（解析解 y(4s) = exp(-2)），校验顶层轨迹 sol2.time / sol2.series.y
m2 = Lura('DecayODE', 'remote', false);
m2.set_tspan(0.0, 4.0, 's');
m2.Param('tau', 2.0, 's');
m2.Var('y', 1.0);
m2.Equation('der(y) = -y / tau');
sol2 = m2.solve();
assert(abs(sol2.values.y - exp(-2.0)) < 1e-2, '一阶微分方程瞬态仿真偏差超出容差');
assert(~isempty(sol2.time) && isfield(sol2.series, 'y'), '瞬态结果应包含顶层 time 与 series.y 轨迹');
fprintf('[03_L1_expr_equation] x = %.4f, y(4s) = %.6f (轨迹点数=%d)\n', ...
    sol1.values.x, sol2.values.y, numel(sol2.time));
